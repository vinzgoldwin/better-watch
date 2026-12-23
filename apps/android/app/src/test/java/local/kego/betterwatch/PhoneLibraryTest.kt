package local.kego.betterwatch

import android.content.Context
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.input.key.Key
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.junit.*
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.*

/** Phone regression for the filtering source now shared with TV. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], qualifiers = "w411dp-h891dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.LEGACY)
@ConscryptMode(ConscryptMode.Mode.OFF)
@OptIn(ExperimentalTestApi::class)
class PhoneLibraryTest {
    @get:Rule val compose = createEmptyComposeRule()
    @Test fun sharedFilteringKeepsThePhoneSearchWorking() {
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("library", 0).edit()
            .putString("server", "http://127.0.0.1:3399").commit()
        ActivityScenario.launch(MainActivity::class.java).use {
            compose.waitUntil(20_000) { compose.onAllNodesWithTag("movie-compatible").fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }
            compose.onNodeWithTag("film-search").performTextInput("Direct film")
            compose.waitUntil(5000) { compose.onAllNodesWithTag("movie-compatible").fetchSemanticsNodes().isEmpty() }
            compose.onNodeWithTag("movie-direct").assertIsDisplayed()
            compose.onNodeWithTag("pick-film").performClick()
            compose.onNode(hasText("Direct film") and hasAnyAncestor(isDialog())).assertExists()
            compose.onNodeWithTag("pick-again").performClick()
            compose.onNode(hasText("Direct film") and hasAnyAncestor(isDialog())).assertExists()
            compose.onNodeWithContentDescription("Close").performClick()
            compose.onNodeWithTag("film-search").performTextReplacement("No matching film")
            compose.waitUntil(5000) { compose.onAllNodesWithText("No matching films").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithTag("pick-film").assertIsNotEnabled()
        }
    }

    @Test fun nextPartOpensFromDetailsAndWhenAFilmEnds() {
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("library", 0).edit()
            .putString("server", "http://127.0.0.1:3399").commit()
        ActivityScenario.launch(MainActivity::class.java).use {
            compose.waitUntil(20_000) { compose.onAllNodesWithTag("movie-compatible").fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }
            compose.onNodeWithTag("film-search").performTextInput("Film 0")
            compose.waitUntil(5000) { compose.onAllNodesWithTag("movie-compatible").fetchSemanticsNodes().isEmpty() }
            compose.onNodeWithTag("movie-film-02").performClick()
            compose.onNodeWithTag("film-next-part").assertTextEquals("Film 03").performClick()
            compose.onNodeWithTag("film-title").assertTextEquals("Film 03")
            compose.onNodeWithTag("film-next-part").assertTextEquals("Film 04")
            compose.onNodeWithTag("play-film").performClick()
            compose.waitUntil(10_000) { compose.onAllNodesWithContentDescription("Pause").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithTag("player-next-part").assertDoesNotExist()
            compose.onNodeWithTag("playback-position").performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.SetProgress) { it(88f) }
            compose.waitUntil(15_000) { compose.onAllNodesWithTag("player-next-part").fetchSemanticsNodes().isNotEmpty() }
            compose.onNode(hasText("Film 04") and hasAnyAncestor(isDialog())).assertExists()
            compose.onNodeWithTag("player-next-part").performClick()
            compose.waitUntil(10_000) { compose.onAllNodesWithTag("player-next-part").fetchSemanticsNodes().isEmpty() }
            compose.waitUntil(10_000) { compose.onAllNodesWithContentDescription("Pause").fetchSemanticsNodes().isNotEmpty() }
            compose.onNode(hasText("Film 04") and hasAnyAncestor(isDialog())).assertExists()
            compose.onNode(hasText("Film 03") and hasAnyAncestor(isDialog())).assertDoesNotExist()
        }
    }

    @Test fun resumeStartsAtThePreviousKeyframe() {
        fun savePosition(seconds: Double) = okhttp3.OkHttpClient().newCall(okhttp3.Request.Builder().url("http://127.0.0.1:3399/api/profile/positions/direct")
            .post("{\"seconds\":$seconds,\"duration\":90}".toRequestBody("application/json".toMediaType())).build()).execute().close()
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("library", 0).edit()
            .putString("server", "http://127.0.0.1:3399").commit()
        savePosition(30.0)
        try {
            ActivityScenario.launch(MainActivity::class.java).use {
                compose.waitUntil(20_000) { compose.onAllNodesWithTag("movie-direct").fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }
                compose.onNodeWithTag("movie-direct").performClick()
                compose.onNodeWithTag("play-film").performClick()
                compose.waitUntil(10_000) { compose.onAllNodesWithContentDescription("Pause").fetchSemanticsNodes().isNotEmpty() }
                fun position() = compose.onNodeWithTag("playback-position").fetchSemanticsNode().config[androidx.compose.ui.semantics.SemanticsProperties.ProgressBarRangeInfo].current
                compose.waitUntil(10_000) { position() > 0f }
                Assert.assertTrue("resumed at ${position()}", position() in 24.9f..27f)
            }
        } finally { savePosition(0.0) }
    }

    @Test fun pausedControlsHideAndQuickSeekingKeepsThemHidden() {
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("library", 0).edit()
            .putString("server", "http://127.0.0.1:3399").commit()
        ActivityScenario.launch(MainActivity::class.java).use {
            compose.waitUntil(20_000) { compose.onAllNodesWithTag("movie-direct").fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }
            compose.onNodeWithTag("movie-direct").performClick()
            compose.onNodeWithTag("play-film").performClick()
            compose.waitUntil(10_000) { compose.onAllNodesWithTag("player-surface").fetchSemanticsNodes().isNotEmpty() }
            compose.waitUntil(10_000) { compose.onAllNodesWithText("\u22121:", substring = true).fetchSemanticsNodes().isNotEmpty() }
            compose.waitUntil(10_000) { compose.onAllNodesWithContentDescription("Pause").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithTag("player-surface").performKeyInput { pressKey(Key.MediaPause) }
            compose.onNodeWithContentDescription("Play").assertExists()
            compose.mainClock.advanceTimeBy(3200)
            compose.onNodeWithTag("player-toggle").assertDoesNotExist()
            compose.onNodeWithTag("player-surface").performKeyInput { pressKey(Key.DirectionRight); pressKey(Key.DirectionLeft) }
            compose.onNodeWithTag("player-toggle").assertDoesNotExist()
            compose.onNodeWithTag("player-gestures").performTouchInput { doubleClick(centerRight) }
            compose.onNodeWithTag("player-toggle").assertDoesNotExist()
            compose.onNodeWithTag("player-gestures").performTouchInput { click(center) }
            compose.mainClock.advanceTimeBy(500)
            compose.onNodeWithTag("player-toggle").assertExists()
            compose.onNodeWithContentDescription("Movie Description").performClick()
            compose.mainClock.advanceTimeBy(3200)
            compose.onNodeWithTag("movie-description-text").assertExists()
        }
    }
}
