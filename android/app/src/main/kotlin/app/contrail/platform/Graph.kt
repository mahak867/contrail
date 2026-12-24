package app.contrail.platform

import android.content.Context
import android.text.format.DateFormat
import app.contrail.BuildConfig
import app.contrail.core.data.AdsbFiSource
import app.contrail.core.data.AeroDataBoxSource
import app.contrail.core.data.AirportDatabase
import app.contrail.core.feed.FeedAvailability
import app.contrail.core.feed.FeedKey
import app.contrail.core.feed.FeedRules
import app.contrail.core.feed.FeedServer
import app.contrail.core.feed.FeedSource
import app.contrail.core.feed.FeedStore
import app.contrail.core.feed.HttpFeedApi
import app.contrail.core.feed.PendingPost
import app.contrail.core.flight.AlertPolicy
import app.contrail.core.flight.FlightStore
import app.contrail.core.flight.FlightsState
import app.contrail.core.flight.Fmt
import app.contrail.core.flight.Settings
import app.contrail.core.plan.HttpPlanApi
import app.contrail.core.plan.PlanStore
import app.contrail.core.plan.PremiumFeature
import app.contrail.core.store.Clock
import coil.ImageLoader
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.OkHttpClient
import java.time.Duration
import java.time.Instant
import java.util.concurrent.TimeUnit

/**
 * Everything the app is made of, built once per process and wired by hand. A notification or a background check can
 * start the process without a screen, so the feed connects only when someone asks for it ([useFeed]).
 */
class Graph(private val app: Context, val alerts: Alerts) {
    /** The feed and the plan are read and changed on the main thread only. */
    private val main = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val background = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private val files = DiskFiles(app)
    private val secrets = KeystoreSecrets(app)
    private val connectivity = PhoneConnectivity(app)
    private val reminders = Reminders(app)
    private val notes = app.getSharedPreferences("contrail.notes", Context.MODE_PRIVATE)
    private val http = OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).build()

    val billing = PlayBilling(app)

    val plan = PlanStore(
        main, secrets, billing, listOf(BuildConfig.PRODUCT_MONTHLY, BuildConfig.PRODUCT_YEARLY).filter { it.isNotBlank() }, Clock.system, Dispatchers.IO,
    ) { url -> HttpPlanApi(url, FeedKey(secrets, url)::token, http) }

    val flights = FlightStore(
        scope = background, files = files, secrets = secrets, clock = Clock.system, connectivity = connectivity, airports = AirportDatabase.shared,
        source = { key -> AeroDataBoxSource(key, client = http) },
        // adsb.fi is for personal, non-commercial use, which a released app isn't.
        positionSource = if (BuildConfig.DEBUG) AdsbFiSource(http) else null,
        isEarlyWarningsUnlocked = { plan.state.value.unlocked(PremiumFeature.EarlyWarnings) },
        onAlerts = { alerts.show(it) },
    )

    val feed = FeedStore(main, files, secrets, Clock.system, connectivity, Dispatchers.IO) { url, key -> HttpFeedApi(url, key::token, http) }

    val photoLoader: ImageLoader by lazy { FeedPhotos.loader(app, http) }

    /** True while the app is on screen, where a badge says what a notification would. */
    @Volatile var visible = false

    init {
        readClock()
        main.launch {
            whenLoaded().map { server(it.settings) }.distinctUntilChanged().collect { plan.connect(it) }
        }
        background.launch {
            whenLoaded().map { remindersFor(it) }.distinctUntilChanged().collect { reminders.set(it) }
        }
        background.launch {
            whenLoaded().map { RefreshWorker.pace(it, Instant.now()) to it.settings.feedAlerts }.distinctUntilChanged().collect { schedule() }
        }
        main.launch { followConnection() }
    }

    private fun whenLoaded() = flights.state.filter { it.loaded }

    private suspend fun loaded(): FlightsState = flights.state.first { it.loaded }

    private fun server(settings: Settings): String? = FeedServer.clean(settings.serverUrl.ifBlank { BuildConfig.SERVER_URL })

    private fun source(settings: Settings): FeedSource {
        val url = server(settings)
        return when {
            url != null -> FeedSource.Server(url)
            settings.sampleTrips -> FeedSource.Sample
            else -> FeedSource.None
        }
    }

    // The feed

    /** Connects the feed, now and whenever the server or sample mode changes. Asking again does nothing. */
    suspend fun useFeed() = connectingFeed.await()

    private val connectingFeed by lazy {
        main.async {
            feed.connect(source(loaded().settings))
            main.launch { whenLoaded().map { source(it.settings) }.distinctUntilChanged().collect { feed.connect(it) } }
            main.launch {
                whenLoaded().map { FeedRules.routes(it.flights, sampleFeed = source(it.settings) == FeedSource.Sample) }
                    .distinctUntilChanged().flowOn(Dispatchers.Default).collect { feed.setMyRoutes(it) }
            }
            main.launch { followAccount() }
            main.launch { followPending() }
            main.launch { feed.state.map { it.unread.unread }.distinctUntilChanged().collect { if (visible) alerts.knowsActivity(it) } }
            Unit
        }
    }

    /** Another account can bring another plan, for one when this device is linked to it. */
    private suspend fun followAccount() {
        feed.state.filter { it.availability == FeedAvailability.Ready }.map { it.account?.id }.distinctUntilChanged().collect { id ->
            if (id == notes.getString(ACCOUNT, null)) return@collect
            notes.edit().putString(ACCOUNT, id).apply()
            plan.refresh(force = true)
            withContext(Dispatchers.Default) { schedule() }
        }
    }

    /** A post still goes out when the app is closed before it could be sent. */
    private suspend fun followPending() {
        var waiting = false
        feed.state.map { s -> s.availability != FeedAvailability.Sample && s.pending.any { it.state != PendingPost.State.Failed } }.distinctUntilChanged().collect { now ->
            if (now) OutboxWorker.start(app) else if (waiting) OutboxWorker.stop(app)
            waiting = now
        }
    }

    /** True when this device has an account on the server in use. */
    suspend fun hasFeedAccount(): Boolean {
        val url = server(loaded().settings) ?: return false
        return withContext(Dispatchers.IO) { FeedKey(secrets, url).exists }
    }

    /** Sends waiting posts. False when some still wait. */
    suspend fun flushOutbox(): Boolean {
        useFeed()
        return feed.flushOutbox()
    }

    /** Asks the server for news about your posts, a few times a day at most, and says so when there is some. */
    suspend fun checkActivity() {
        val last = notes.getLong(ACTIVITY_AT, 0)
        val now = System.currentTimeMillis()
        if (visible || now - last in 0 until ACTIVITY_GAP.toMillis() || !loaded().settings.feedAlerts || !hasFeedAccount()) return
        useFeed()
        withTimeoutOrNull(20_000) { feed.state.first { it.account != null } } ?: return
        feed.refreshUnread()
        notes.edit().putLong(ACTIVITY_AT, now).apply()
        if (!visible) alerts.showActivity(feed.state.value.unread)
    }

    // Flights

    private fun remindersFor(state: FlightsState) = state.flights.flatMap { AlertPolicy.reminders(it, state.settings, Instant.now()) }

    /** Sets every reminder again, whether or not something changed. */
    suspend fun setReminders() {
        readClock()
        reminders.set(remindersFor(loaded()))
    }

    /** Checks the flights that are due and says what changed. */
    suspend fun checkFlights() {
        val state = loaded()
        // Whether early warnings are included has to be known before one could be sent.
        if (server(state.settings) != null) withTimeoutOrNull(5_000) { plan.state.first { it.answer != null } }
        alerts.show(flights.refreshInBackground())
    }

    /** Sets how often the background check runs: as often as the next flight or the feed needs, or not at all. */
    suspend fun schedule() {
        val state = loaded()
        val feedPace = RefreshWorker.SELDOM.takeIf { state.settings.feedAlerts && hasFeedAccount() }
        RefreshWorker.schedule(app, RefreshWorker.pace(state, Instant.now()) ?: feedPace)
    }

    // Coming and going

    /** The app is on screen again. */
    fun resumed() {
        readClock()
        flights.refreshIfDue()
        plan.refresh()
        main.launch {
            useFeed()
            feed.connectivityChanged()
            feed.refreshUnread()
        }
    }

    /** 12 or 24 hours. Unlike the language, this changes without the app being told. */
    private fun readClock() { Fmt.clock24 = DateFormat.is24HourFormat(app) }

    private suspend fun followConnection() {
        var online = connectivity.isOnline()
        connectivity.changes.collect {
            // Moving from Wi-Fi to mobile data looks like a short break.
            delay(500)
            val now = connectivity.isOnline()
            if (now == online) return@collect
            online = now
            feed.connectivityChanged()
            flights.refreshIfDue()
            if (now) plan.refresh()
        }
    }

    private companion object {
        const val ACCOUNT = "plan_account"
        const val ACTIVITY_AT = "activity_checked_at"
        val ACTIVITY_GAP: Duration = Duration.ofHours(3)
    }
}
