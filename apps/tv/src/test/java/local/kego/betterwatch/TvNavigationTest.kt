package local.kego.betterwatch

import android.content.Context
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.*
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode
import org.robolectric.annotation.GraphicsMode

/** Native Compose + real fixture HTTP integration on Asahi, not a video-decoder test. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], qualifiers = "w960dp-h540dp-land-television-mdpi-notouch")
@GraphicsMode(GraphicsMode.Mode.LEGACY)
@ConscryptMode(ConscryptMode.Mode.OFF)
@OptIn(ExperimentalTestApi::class)
class TvNavigationTest {
    @get:Rule val compose = createEmptyComposeRule()
    private lateinit var activity: ActivityScenario<TvActivity>
    @Before fun launch() {
        val fixture = OkHttpClient().newCall(Request.Builder().url("http://127.0.0.1:3399/api/library").build()).execute().use { JSONObject(it.body!!.string()) }.getJSONArray("movies")
        require(fixture.length() == 36 && fixture.getJSONObject(0).getString("id") == "compatible" &&
            fixture.getJSONObject(0).getString("description") == "A generated test film.") { "Start scripts/mobile-fixture.js before local TV tests" }
        // Each test starts before the optional Resume / Play from start rows appear.
        for (id in listOf("compatible", "direct")) {
            OkHttpClient().newCall(Request.Builder().url("http://127.0.0.1:3399/api/profile/positions/$id")
                .post("{\"seconds\":0,\"duration\":90}".toRequestBody("application/json".toMediaType())).build()).execute().use { require(it.isSuccessful) }
        }
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("library", 0).edit()
            .putString("server", "http://127.0.0.1:3399").commit()
        activity = ActivityScenario.launch(TvActivity::class.java)
        await("tv-movie-compatible")
    }
    @After fun close() { if (::activity.isInitialized) activity.close() }
    private fun await(tag: String) {
        compose.waitUntil(20_000) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }
    }
    private fun key(key: Key) {
        val target = if (compose.onAllNodesWithTag("tv-dialog").fetchSemanticsNodes().isNotEmpty()) compose.onNodeWithTag("tv-dialog") else compose.onRoot()
        target.performKeyInput { pressKey(key) }; compose.waitForIdle()
    }
    private fun back() { activity.onActivity { it.onBackPressedDispatcher.onBackPressed() }; compose.waitForIdle() }
    private fun profile(): JSONObject = OkHttpClient().newCall(Request.Builder().url("http://127.0.0.1:3399/api/profile").build()).execute().use { JSONObject(it.body!!.string()) }

    private fun post(path: String, body: String) {
        OkHttpClient().newCall(Request.Builder().url("http://127.0.0.1:3399/api/profile/$path")
            .post(body.toRequestBody("application/json".toMediaType())).build()).execute().use { require(it.isSuccessful) }
    }

    @Test fun continueReceivesRemoteProgressAndCompletionWithoutReconnecting() {
        post("marks/direct", """{"watched":false}""")
        post("positions/direct", """{"seconds":30,"duration":90}""")
        back(); key(Key.DirectionDown); key(Key.DirectionCenter)
        compose.waitUntil(5000) { compose.onAllNodesWithText("1 films").fetchSemanticsNodes().isNotEmpty() }
        await("tv-movie-direct")
        compose.onNodeWithTag("tv-movie-direct").assertIsFocused()
        compose.onNodeWithText("1m left").assertExists()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-play").assertTextContains("Resume 0:30")
        back()
        post("positions/direct", """{"seconds":0,"duration":90}""")
        compose.waitUntil(5000) { compose.onAllNodesWithText("No films in progress").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("tv-pick").assertIsNotEnabled()
        compose.onNodeWithTag("tv-search").assertIsFocused()
    }

    @Test fun backFromAnArtistsFilmsReturnsToArtistsWithThatArtistFocused() {
        back(); repeat(SavedList.entries.size) { key(Key.DirectionDown) }; key(Key.DirectionCenter)
        await("tv-artist-1")
        key(Key.DirectionDown); key(Key.DirectionRight)
        compose.onNodeWithTag("tv-artist-1").assertIsFocused()
        key(Key.DirectionCenter)
        await("tv-back-to-artists")
        compose.waitUntil(5000) { compose.onAllNodesWithText("18 films").fetchSemanticsNodes().isNotEmpty() }
        back()
        await("tv-artist-1")
        compose.onNodeWithTag("tv-artist-1").assertIsFocused()
        compose.onAllNodesWithTag("tv-back-to-artists").assertCountEquals(0)
        compose.onNodeWithText("2 artists").assertExists()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-back-to-artists").performClick(); compose.waitForIdle()
        compose.onNodeWithTag("tv-artist-1").assertIsFocused()
        back()
        compose.onNodeWithTag("tv-nav-ALL").assertIsFocused()
    }

    @Test fun pickRespectsSearchAndBackRestoresItsRemoteFocus() {
        post("marks/direct", """{"watched":false}""")
        key(Key.DirectionUp); key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-input").performTextReplacement("Direct film")
        key(Key.DirectionDown); key(Key.DirectionCenter)
        compose.waitUntil(5000) { compose.onAllNodesWithTag("tv-movie-compatible").fetchSemanticsNodes().isEmpty() }
        await("tv-movie-direct")
        compose.onNodeWithTag("tv-search").assertTextContains("Direct film")
        compose.waitUntil(5000) { compose.onAllNodesWithText("1 films").fetchSemanticsNodes().isNotEmpty() }
        key(Key.DirectionUp); key(Key.DirectionUp)
        compose.onNodeWithTag("tv-pick").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-detail-description").assertExists()
        compose.onNodeWithText("Direct film").assertExists()
        key(Key.DirectionDown)
        compose.onNodeWithTag("tv-pick-again").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithText("Direct film").assertExists()
        back()
        compose.onNodeWithTag("tv-pick").assertIsFocused()
    }

    @Test fun remoteOpensDetailsAndRestoresTheSelectedFilm() {
        compose.onNodeWithTag("tv-movie-compatible").assertIsFocused()
        key(Key.DirectionRight)
        compose.onNodeWithTag("tv-movie-direct").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-play").assertIsFocused()
        compose.onNodeWithTag("tv-detail-description").assertExists()
        key(Key.DirectionDown)
        compose.onNodeWithTag("tv-mark-favorite").assertIsFocused()
        val before = profile().getJSONObject("marks").optJSONObject("direct")?.optBoolean("favorite") ?: false
        key(Key.DirectionCenter)
        compose.waitUntil(10_000) { profile().getJSONObject("marks").optJSONObject("direct")?.optBoolean("favorite") == !before }
        back()
        await("tv-movie-direct")
        compose.onNodeWithTag("tv-movie-direct").assertIsFocused()
        key(Key.DirectionDown)
        compose.onNodeWithTag("tv-movie-film-05").assertIsFocused()
        repeat(5) { key(Key.DirectionDown) }
        compose.onNode(isFocused()).assertIsDisplayed()
        back()
        compose.onNodeWithTag("tv-nav-ALL").assertIsFocused()
    }

    @Test fun nextPartIsReachableFromDetailsAndFocusedWhenAFilmEnds() {
        key(Key.DirectionRight); key(Key.DirectionRight)
        compose.onNodeWithTag("tv-movie-film-02").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-film-next-part").assertTextContains("Next part: Film 03")
        compose.onNodeWithTag("tv-play").assertIsFocused()
        key(Key.DirectionCenter)
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Pause").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("tv-player-next-part").assertDoesNotExist()
        repeat(17) { key(Key.MediaFastForward) }
        compose.waitUntil(15_000) { compose.onAllNodesWithTag("tv-player-next-part").fetchSemanticsNodes().isNotEmpty() }
        compose.mainClock.advanceTimeBy(3200)
        compose.onNodeWithTag("tv-player-next-part").assertIsFocused()
        key(Key.DirectionCenter)
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Film 03").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("tv-player-next-part").assertDoesNotExist()
    }

    @Test fun pausedControlsHideAndRemoteSeekingKeepsFocusOnTheVideo() {
        key(Key.DirectionCenter); key(Key.DirectionCenter)
        await("tv-player-toggle")
        compose.waitUntil(10_000) { compose.onAllNodesWithText("1:30").fetchSemanticsNodes().isNotEmpty() }
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Pause").fetchSemanticsNodes().isNotEmpty() }
        key(Key.MediaPause)
        compose.onNodeWithTag("tv-player-toggle").assertTextContains("Play")
        compose.mainClock.advanceTimeBy(3200)
        compose.onNodeWithTag("tv-player-toggle").assertDoesNotExist()
        compose.onNodeWithTag("tv-player").assertIsFocused()
        key(Key.DirectionRight); key(Key.DirectionLeft)
        compose.onNodeWithTag("tv-player-toggle").assertDoesNotExist()
        compose.onNodeWithTag("tv-player").assertIsFocused()
        key(Key.MediaPause)
        compose.onNodeWithTag("tv-player-toggle").assertExists().assertIsFocused()
    }

    @Test fun searchEmptyResultsAndSortAreReachableWithoutTouch() {
        key(Key.DirectionUp)
        compose.onNodeWithTag("tv-search").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-input").assertIsFocused().performTextReplacement("No such movie")
        key(Key.DirectionDown)
        compose.onNodeWithTag("tv-input-submit").assertIsFocused()
        key(Key.DirectionCenter)
        compose.waitUntil(5000) { compose.onAllNodesWithText("No matching films").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("tv-search").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-input").performTextReplacement("Direct")
        key(Key.DirectionDown); key(Key.DirectionCenter)
        await("tv-movie-direct")
        compose.onNodeWithTag("tv-movie-direct").assertIsFocused()
        key(Key.DirectionUp); key(Key.DirectionRight); key(Key.DirectionRight)
        compose.onNodeWithTag("tv-sort").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-choice-NAME").assertIsFocused()
        key(Key.DirectionDown); key(Key.DirectionCenter)
        await("tv-movie-direct")
        compose.onNodeWithTag("tv-sort").assertTextContains("Folder")
    }

    @Test fun categoriesHaveAnInitialRemoteFocusAndCanClose() {
        key(Key.DirectionUp); key(Key.DirectionRight)
        compose.onNodeWithTag("tv-categories").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-choice-").assertIsFocused()
        key(Key.DirectionDown); key(Key.DirectionCenter)
        compose.onNodeWithText("✓ Adventure", substring = true).assertExists()
        key(Key.DirectionDown); key(Key.DirectionDown)
        compose.onNodeWithTag("tv-choices-done").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-dialog").assertDoesNotExist()
    }

    @Test fun sidebarRemainsReachableAfterScrollingItsRows() {
        back()
        repeat(6) { key(Key.DirectionDown) }
        key(Key.DirectionRight)
        back()
        compose.onNodeWithTag("tv-nav-ALL").assertIsFocused()
        // A second Back must exit rather than trapping the remote in a focus loop.
        back()
        activity.onActivity { Assert.assertTrue("Back from collections must finish the activity", it.isFinishing) }
    }

    @Test fun playerDescriptionAndTrackButtonsAreReachableByRemote() {
        key(Key.DirectionCenter)
        key(Key.DirectionCenter)
        await("tv-player-toggle")
        compose.onNodeWithTag("tv-player-toggle").assertIsFocused()
        key(Key.DirectionLeft)
        compose.onNodeWithTag("tv-player-toggle").assertIsFocused()
        repeat(6) { key(Key.DirectionRight) }
        compose.onNodeWithTag("tv-info").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNode(hasText("A generated test film.") and hasAnyAncestor(hasTestTag("tv-description"))).assertIsDisplayed()
        compose.onNodeWithTag("tv-description-close").assertIsFocused()
        key(Key.DirectionCenter)
        compose.onNodeWithTag("tv-dialog").assertDoesNotExist()
        compose.onNodeWithTag("tv-info").assertIsFocused()
        key(Key.DirectionRight); key(Key.DirectionCenter)
        await("tv-choice-audio:1")
        compose.onNodeWithTag("tv-choice-sub:off").assertExists()
        // This verifies metadata and focus, not decoding: Robolectric does not play video.
    }
}
