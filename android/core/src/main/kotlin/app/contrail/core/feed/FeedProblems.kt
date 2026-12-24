package app.contrail.core.feed

import app.contrail.core.feed.FeedProblem.Kind
import app.contrail.core.i18n.tr
import java.time.Instant
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter

/** The server's answers and lost connections, in words that say what the person can do. */
internal object FeedProblems {
    /** Retry-After when a 429 comes without one, and the longest wait taken on the server's word, in seconds. */
    private const val FALLBACK_WAIT = 60
    private const val LONGEST_WAIT = 3600

    val offline get() = FeedProblem(Kind.Offline, tr("You're offline."))
    val unreachable get() = FeedProblem(Kind.Server, tr("Couldn't reach the server."))
    val timedOut get() = FeedProblem(Kind.Server, tr("The server took too long to answer. Check your connection and try again."))
    val unreadable get() = FeedProblem(Kind.Server, tr("The server's answer couldn't be read. Is this a Contrail server?"))
    val noAccount get() = FeedProblem(Kind.SignedOut, tr("Pick a display name first."))
    val noAgreement get() = FeedProblem(Kind.SignedOut, tr("Agree to the feed rules first."))
    val badName get() = refused(tr("That name can't be used. Try another."))
    val badText get() = refused(tr("That text can't be posted."))
    val badPhoto get() = refused(tr("That photo couldn't be read."))
    val photoTooLarge get() = refused(tr("That photo is too large to post."))
    val oddShape get() = refused(tr("That photo is too long and narrow for the feed. Crop it first, then try again."))
    val badBio get() = refused(tr("A bio can be up to 160 characters on 4 lines."))
    val badAirport get() = refused(tr("Enter a three-letter airport code, like MAA."))
    val postGone get() = FeedProblem(Kind.NotFound, tr("That post isn't there any more."))
    val badLinkCode get() = refused(tr("That code didn't work. Check it, or make a new one on your other device."))
    val hiddenList get() = refused(tr("This profile is private. Only people they follow see this list."))
    val notConfigured
        get() = refused(tr("The feed needs a Contrail server. Add its address in Settings."))

    fun rateLimited(seconds: Int) =
        FeedProblem(Kind.RateLimited, tr("Try again in %@ min", ((seconds + 59) / 60).coerceAtLeast(1)), seconds)

    private fun refused(message: String) = FeedProblem(Kind.Refused, message)

    fun of(status: Int, code: String?, retryAfter: String?, now: Instant): FeedProblem = when (code) {
        "no_account", "unauthorized" -> noAccount
        "account_suspended" -> FeedProblem(Kind.Suspended, tr("This feed account is suspended."))
        "bad_name", "name_not_allowed" -> badName
        "text_not_allowed", "bad_text", "empty_post" -> badText
        "links_not_allowed" -> refused(tr("Web addresses can't be posted, to keep spam out."))
        "too_large", "bad_size" -> photoTooLarge
        "not_an_image", "bad_type", "wrong_type", "dimensions_mismatch", "bad_dimensions", "bad_photo" -> badPhoto
        "odd_shape" -> oddShape
        "bad_bio" -> badBio
        "bad_airport" -> badAirport
        "bad_avatar" -> refused(tr("That photo can't be used. Pick another."))
        "profile_not_found", "account_not_found" -> FeedProblem(Kind.NotFound, tr("This profile isn't available."))
        "blocked" -> refused(tr("You can't follow this person."))
        "own_content" -> refused(tr("You can't report your own posts."))
        // Both come as 429, but waiting doesn't help.
        "too_many_follows" -> refused(tr("You follow as many people as the feed allows."))
        "too_many_blocks" -> refused(tr("You've blocked as many people as the feed allows."))
        "social_disabled" -> FeedProblem(Kind.Server, tr("The flight feed isn't turned on."))
        "request_in_progress" -> FeedProblem(Kind.Server, tr("The server is still working on the last try."), retryAfterSeconds = 5)
        else -> when {
            status == 429 -> rateLimited(waitSeconds(retryAfter, now))
            status == 401 -> noAccount
            status == 404 -> postGone
            status == 413 -> photoTooLarge
            status == 408 || status >= 500 -> FeedProblem(Kind.Server, tr("The feed's server is having trouble. Try again in a few minutes."))
            status in 300..399 -> unreadable
            else -> refused(tr("The server answered %@ (%@).", status, code ?: "error"))
        }
    }

    /** Retry-After as seconds or an HTTP date, kept between a second and an hour. */
    fun waitSeconds(header: String?, now: Instant): Int {
        val raw = header?.trim().orEmpty()
        val seconds = raw.toLongOrNull() ?: runCatching {
            ZonedDateTime.parse(raw, DateTimeFormatter.RFC_1123_DATE_TIME).toEpochSecond() - now.epochSecond
        }.getOrNull() ?: return FALLBACK_WAIT
        return seconds.coerceIn(1, LONGEST_WAIT.toLong()).toInt()
    }
}
