package app.contrail.platform

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import app.contrail.core.flight.FlightsState
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.graph
import java.time.Duration
import java.time.Instant
import java.util.concurrent.TimeUnit

private val online = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

/** Keeps flights current while the app is closed. The phone decides the exact moment, and waits longer on a low battery. */
class RefreshWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val graph = applicationContext.graph
        graph.checkFlights()
        graph.checkActivity()
        // The flight may be closer now, or over. Last, because without anything left to check this ends the worker itself.
        graph.schedule()
        return Result.success()
    }

    companion object {
        private const val NAME = "refresh"
        /** The shortest a phone allows. */
        private val OFTEN: Duration = Duration.ofMinutes(15)
        private val HOURLY: Duration = Duration.ofHours(1)
        val SELDOM: Duration = Duration.ofHours(6)

        /** How often your flights need a look, or null when nothing would come of it. The steps match how often the store looks a flight up. */
        fun pace(state: FlightsState, now: Instant): Duration? {
            if (!state.source.hasKey || !state.settings.alertsOn) return null
            return state.flights.mapNotNull { pace(it, now) }.minOrNull()
        }

        private fun pace(flight: Flight, now: Instant): Duration? {
            val leaves = flight.departure.best
            val over = maxOf(flight.arrival.best, flight.arrival.scheduled) + HOURLY
            return when {
                flight.isSample || flight.phase == FlightPhase.Cancelled || now > over -> null
                now >= leaves - Duration.ofHours(4) -> OFTEN
                now >= leaves - Duration.ofHours(30) -> HOURLY
                else -> SELDOM
            }
        }

        fun schedule(context: Context, every: Duration?) {
            val work = WorkManager.getInstance(context)
            if (every == null) {
                work.cancelUniqueWork(NAME)
                return
            }
            val request = PeriodicWorkRequestBuilder<RefreshWorker>(every.toMinutes(), TimeUnit.MINUTES).setConstraints(online).build()
            work.enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.UPDATE, request)
        }
    }
}

/** Sends posts written offline, or left waiting when the app was closed. */
class OutboxWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result = when {
        applicationContext.graph.flushOutbox() -> Result.success()
        runAttemptCount < MOST_TRIES -> Result.retry()
        // It stays in the feed, marked as waiting, and goes the next time the app opens.
        else -> Result.failure()
    }

    companion object {
        private const val NAME = "outbox"
        private const val MOST_TRIES = 8

        /** Given a minute's head start, the app itself has usually sent it by then. */
        fun start(context: Context) {
            val request = OneTimeWorkRequestBuilder<OutboxWorker>().setConstraints(online)
                .setInitialDelay(1, TimeUnit.MINUTES).setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 1, TimeUnit.MINUTES).build()
            WorkManager.getInstance(context).enqueueUniqueWork(NAME, ExistingWorkPolicy.KEEP, request)
        }

        fun stop(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(NAME)
        }
    }
}
