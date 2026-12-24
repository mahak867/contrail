package app.contrail

import android.graphics.Bitmap
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelectable
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.performSemanticsAction
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Rule
import org.junit.Test
import org.junit.rules.ExternalResource
import org.junit.rules.RuleChain
import org.junit.runner.RunWith
import java.io.File

/**
 * The real app on an emulator, with sample trips and the sample feed, so it needs no server and no key. Every step
 * leaves a picture in the app's external files, in "shots".
 */
@RunWith(AndroidJUnit4::class)
class SmokeTest {
    private val compose = createAndroidComposeRule<MainActivity>()

    /** The samples have to be on before the activity opens, so they go around it. */
    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(SampleTrips()).around(compose)

    @Test
    fun walkThroughTheApp() {
        waitFor(showing("My flights"))
        waitFor(showing(IN_THE_AIR) and hasClickAction())
        shot("1-home")

        press(showing(IN_THE_AIR) and hasClickAction())
        waitFor(back)
        waitFor(showing(IN_THE_AIR))
        shot("2-flight")

        goBack()
        waitFor(showing("My flights"))
        waitFor(tab("Flights") and isSelected())
        shot("3-home-again")

        press(tab("Feed"))
        waitFor(openPost)
        shot("4-feed")

        press(openPost)
        waitFor(back)
        waitFor(showing("Comments"))
        shot("5-post")

        // As when the system closes the app for room and brings it back.
        compose.activityRule.scenario.recreate()
        waitFor(back)
        waitFor(showing("Comments"))
        shot("6-post-after-recreate")

        goBack()
        waitFor(tab("Feed") and isSelected())
        press(tab("Passport"))
        waitFor(tab("Passport") and isSelected())
        shot("7-passport")
    }

    private val back = hasContentDescription("Back") and hasClickAction()
    /** The comment button on a post card, which opens the post. */
    private val openPost = hasContentDescription("comment", substring = true, ignoreCase = true) and hasClickAction()

    /** On screen as text, or only as what TalkBack says. */
    private fun showing(words: String): SemanticsMatcher = hasText(words, substring = true) or hasContentDescription(words, substring = true)

    private fun tab(name: String): SemanticsMatcher = hasText(name) and isSelectable()

    private fun waitFor(what: SemanticsMatcher) = compose.waitUntil(20_000) { compose.onAllNodes(what).fetchSemanticsNodes().isNotEmpty() }

    /** Presses the thing itself, wherever it lies: a sheet or the tab bar may cover the point a finger would hit. */
    private fun press(what: SemanticsMatcher) {
        waitFor(what)
        compose.onAllNodes(what).onFirst().performSemanticsAction(SemanticsActions.OnClick)
    }

    private fun goBack() {
        compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
    }

    private fun shot(name: String) {
        compose.waitForIdle()
        // Photos and the globe are drawn off the main thread.
        SystemClock.sleep(700)
        val picture = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val folder = File(app.getExternalFilesDir(null), "shots").apply { mkdirs() }
        File(folder, "$name.png").outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private class SampleTrips : ExternalResource() {
        override fun before() {
            // The app then stops everything that loops, such as a turning globe, which the test would wait for.
            shell("settings put global animator_duration_scale 0")
            val flights = app.graph.flights
            flights.updateSettings { it.copy(onboarded = true, sampleTrips = true) }
            runBlocking {
                withTimeout(30_000) { flights.state.first { it.loaded && it.settings.onboarded && it.flights.isNotEmpty() } }
            }
        }

        override fun after() = shell("settings put global animator_duration_scale 1")

        private fun shell(command: String) {
            val answer = InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(command)
            ParcelFileDescriptor.AutoCloseInputStream(answer).use { it.readBytes() }
        }
    }

    private companion object {
        /** The sample trip that is always on its way. */
        const val IN_THE_AIR = "VL 12"
        val app: ContrailApp get() = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as ContrailApp
    }
}
