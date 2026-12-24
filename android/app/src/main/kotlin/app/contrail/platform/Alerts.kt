package app.contrail.platform

import android.Manifest
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import app.contrail.MainActivity
import app.contrail.R
import app.contrail.core.feed.ActivityUnread
import app.contrail.core.flight.Alert
import app.contrail.core.flight.AlertChannel
import app.contrail.core.flight.Reminder
import app.contrail.core.flight.Urgency
import app.contrail.core.i18n.tr
import app.contrail.core.i18n.trCount
import app.contrail.graph
import app.contrail.ui.nav.Screen
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.time.Duration
import java.time.Instant

/** Puts notifications on the phone. What to say, and when, is decided in the core. */
class Alerts(private val context: Context) {
    private val manager = NotificationManagerCompat.from(context)
    private val notes = context.getSharedPreferences("contrail.alerts", Context.MODE_PRIVATE)

    val allowed: Boolean get() = manager.areNotificationsEnabled()

    /** One channel for each kind, so the phone's own settings can turn any of them down. Made again at every start, in the reader's language. */
    fun makeChannels() {
        fun channel(id: String, name: String, about: String, importance: Int) =
            NotificationChannel(id, name, importance).apply { description = about }
        val high = NotificationManager.IMPORTANCE_HIGH
        val normal = NotificationManager.IMPORTANCE_DEFAULT
        manager.createNotificationChannels(
            listOf(
                channel(id(AlertChannel.Gate), tr("Gate changes"), tr("A new gate or terminal for one of your flights."), high),
                channel(id(AlertChannel.Time), tr("Delays"), tr("A flight leaves later or earlier than before."), high),
                channel(id(AlertChannel.Status), tr("Flight status"), tr("Cancelled, diverted, taken off, landed, and where your bags arrive."), high),
                channel(id(AlertChannel.Early), tr("Early warnings"), tr("Contrail's own warning when your plane is running late, before the airline says so."), normal),
                channel(id(AlertChannel.Reminder), tr("Reminders"), tr("Check-in opens and boarding starts."), high),
                channel(FEED, tr("Feed activity"), tr("New likes, comments and followers."), NotificationManager.IMPORTANCE_LOW),
            ),
        )
    }

    fun show(alerts: List<Alert>) {
        for (alert in alerts) show(alert)
    }

    /** News about one subject takes the place of the last news about it; a gate change never hides a delay. */
    fun show(alert: Alert) {
        post(
            tag = alert.flightId, id = alert.channel.ordinal,
            notification = builder(id(alert.channel), alert.title, alert.body, Screen.FlightDetail(alert.flightId))
                .setCategory(if (alert.channel == AlertChannel.Reminder) NotificationCompat.CATEGORY_REMINDER else NotificationCompat.CATEGORY_STATUS)
                .setPublicVersion(lockScreen(id(alert.channel), tr("Flight update")))
                .setGroup(group(alert.flightId))
                .setSilent(alert.urgency == Urgency.Quiet)
                .build(),
        )
        summarize(alert)
    }

    /** Android shows a group as one only with a notification that stands for all of it. */
    private fun summarize(alert: Alert) {
        val shown = context.getSystemService(NotificationManager::class.java).activeNotifications
            .count { it.tag == alert.flightId && it.id != SUMMARY && it.id != alert.channel.ordinal }
        if (shown == 0) return
        post(
            tag = alert.flightId, id = SUMMARY,
            notification = builder(id(alert.channel), tr("Flight updates"), alert.title, Screen.FlightDetail(alert.flightId))
                .setPublicVersion(lockScreen(id(alert.channel), tr("Flight update")))
                .setGroup(group(alert.flightId))
                .setGroupSummary(true)
                .setGroupAlertBehavior(NotificationCompat.GROUP_ALERT_CHILDREN)
                .build(),
        )
    }

    /** Says once that something is new in the feed, and again only when there is more than that. */
    fun showActivity(unread: ActivityUnread) {
        val told = notes.getInt(TOLD, 0)
        knowsActivity(unread.unread)
        if (unread.unread <= told) return
        val text = if (unread.more) tr("More than 99 new") else trCount(unread.unread, "%@ new like, comment or follower", "%@ new likes, comments and followers")
        post(
            tag = FEED, id = 0,
            notification = builder(FEED, tr("New in the feed"), text, Screen.Activity)
                .setCategory(NotificationCompat.CATEGORY_SOCIAL)
                .setPublicVersion(lockScreen(FEED, tr("New in the feed")))
                .build(),
        )
    }

    /** The badge in the app already said so, or it was read. */
    fun knowsActivity(unread: Int) = notes.edit().putInt(TOLD, unread).apply()

    /** What was just opened in the app needs no notification any more. */
    fun seen(screen: Screen?) {
        when (screen) {
            is Screen.FlightDetail -> {
                AlertChannel.entries.forEach { manager.cancel(screen.id, it.ordinal) }
                manager.cancel(screen.id, SUMMARY)
            }
            Screen.Activity -> manager.cancel(FEED, 0)
            else -> Unit
        }
    }

    private fun builder(channel: String, title: String, text: String, open: Screen): NotificationCompat.Builder =
        NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_notification)
            .setColor(ROUTE)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setContentIntent(opening(open))
            .setAutoCancel(true)
            // Shown whole on the lock screen only when the phone is set to show everything there.
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)

    /** No flight, route or time: anyone can read a locked phone. */
    private fun lockScreen(channel: String, title: String): Notification =
        NotificationCompat.Builder(context, channel).setSmallIcon(R.drawable.ic_notification).setColor(ROUTE)
            .setContentTitle(title).setContentText(tr("Unlock your phone to see it.")).build()

    private fun opening(screen: Screen): PendingIntent {
        val intent = Intent(context, MainActivity::class.java)
            .setAction(Intent.ACTION_VIEW)
            // Android tells pending intents apart by their address, not by their extras.
            .setData(Uri.fromParts("contrail", screen.key, null))
            .putExtra(EXTRA_OPEN, screen.key)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    /** On Android 12 and older this permission reads as given for as long as the app's notifications are on. */
    private fun post(tag: String, id: Int, notification: Notification) {
        if (ActivityCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
        manager.notify(tag, id, notification)
    }

    companion object {
        /** The [Screen.key] a tapped notification opens. */
        const val EXTRA_OPEN = "open"
        private const val FEED = "feed"
        private const val TOLD = "activity_told"
        private const val SUMMARY = 100
        /** ContrailColors' magenta on a light ground; the system adjusts it for a dark one. */
        private const val ROUTE = 0xFFC2187A.toInt()

        private fun group(flightId: String) = "flight:$flightId"

        /** Never rename one: people's choices in the phone's settings hang on it. */
        private fun id(channel: AlertChannel): String = when (channel) {
            AlertChannel.Status -> "status"
            AlertChannel.Gate -> "gate"
            AlertChannel.Time -> "time"
            AlertChannel.Early -> "early"
            AlertChannel.Reminder -> "reminder"
        }
    }
}

/**
 * Check-in and boarding reminders, set with the phone's alarm clock but not to the minute: exact alarms need a
 * permission that a reminder like this doesn't justify, and the phone runs these within a few minutes even asleep.
 */
class Reminders(private val context: Context) {
    private val alarms = context.getSystemService(AlarmManager::class.java)
    private val saved = context.getSharedPreferences("contrail.reminders", Context.MODE_PRIVATE)

    /** Makes the phone's alarms match [reminders]: the ones that are gone are taken back, the rest set again. */
    @Synchronized
    fun set(reminders: List<Reminder>) {
        val next = reminders.sortedBy { it.at }.take(MOST)
        val ids = next.mapTo(HashSet()) { it.id }
        val before = saved.getStringSet(IDS, null).orEmpty()
        (before - ids).forEach { id ->
            val old = PendingIntent.getBroadcast(context, 0, intent(id), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE)
            if (old != null) alarms.cancel(old)
        }
        next.forEach { r ->
            val intent = intent(r.id).putExtra(FLIGHT, r.flightId).putExtra(TITLE, r.title).putExtra(BODY, r.body)
                .putExtra(URGENCY, r.urgency.name).putExtra(AT, r.at.toEpochMilli())
            val sending = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, r.at.toEpochMilli(), sending)
        }
        saved.edit().putStringSet(IDS, ids).apply()
    }

    private fun intent(id: String) = Intent(context, ReminderReceiver::class.java).setData(Uri.fromParts("contrail", id, null))

    companion object {
        private const val IDS = "ids"
        private const val FLIGHT = "flight"
        private const val TITLE = "title"
        private const val BODY = "body"
        private const val URGENCY = "urgency"
        private const val AT = "at"
        /** Android allows an app 500 alarms. Later ones are set as these pass. */
        private const val MOST = 100
        private val LATE: Duration = Duration.ofMinutes(60)

        /** Null when the alarm comes so late that the reminder would mislead. */
        fun read(intent: Intent, now: Instant): Alert? {
            val at = Instant.ofEpochMilli(intent.getLongExtra(AT, 0))
            if (Duration.between(at, now) > LATE) return null
            return Alert(
                flightId = intent.getStringExtra(FLIGHT) ?: return null,
                title = intent.getStringExtra(TITLE) ?: return null,
                body = intent.getStringExtra(BODY).orEmpty(),
                channel = AlertChannel.Reminder,
                urgency = Urgency.entries.firstOrNull { it.name == intent.getStringExtra(URGENCY) } ?: Urgency.Normal,
            )
        }
    }
}

class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // Everything it says was put in when it was set, so nothing has to load first.
        val reminder = Reminders.read(intent, Instant.now()) ?: return
        Alerts(context.applicationContext).show(reminder)
    }
}

/** A restart or an update clears alarms, and another time zone changes what they say. */
class RescheduleReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action !in ACTIONS) return
        val result = goAsync()
        CoroutineScope(Dispatchers.Default).launch {
            try {
                withTimeoutOrNull(8_000) { context.graph.setReminders() }
            } finally {
                result.finish()
            }
        }
    }

    private companion object {
        val ACTIONS = setOf(Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED, Intent.ACTION_TIMEZONE_CHANGED)
    }
}
