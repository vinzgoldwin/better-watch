package local.kego.betterwatch

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28])
@ConscryptMode(ConscryptMode.Mode.OFF)
class LibraryContractTest {
    @Test fun sharedNativeLibraryContract() {
        val fixture = JSONObject(File("../../../tests/fixtures/native-library-contract.json").readText())
        val movies = fixture.getJSONArray("movies").let { rows -> (0 until rows.length()).map { Movie.parse(rows.getJSONObject(it)) } }
        val marks = fixture.getJSONObject("marks").let { rows -> rows.keys().asSequence().associateWith { Marks.parse(rows.getJSONObject(it)) } }
        val lists = mapOf("continuing" to SavedList.CONTINUING, "favorite" to SavedList.FAVORITE, "watchLater" to SavedList.LATER, "unwatched" to SavedList.UNWATCHED, "watched" to SavedList.WATCHED)
        val sorts = mapOf("folder" to Sort.FOLDER, "duration" to Sort.DURATION, "size" to Sort.SIZE, "modified" to Sort.MODIFIED, "releaseNewest" to Sort.RELEASE_NEW, "releaseOldest" to Sort.RELEASE_OLD)
        val cases = fixture.getJSONArray("cases")
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index); val q = case.getJSONObject("query")
            val query = FilmQuery(q.optString("folder"), q.optString("subfolder"), q.optString("search"), q.optString("artist"),
                q.optJSONArray("categories")?.strings()?.toSet() ?: emptySet(), lists[q.optString("list")] ?: SavedList.ALL, sorts[q.optString("sort")] ?: Sort.NAME)
            val expected = case.getJSONArray("expected").strings()
            val positions = (case.optJSONObject("positions") ?: fixture.getJSONObject("positions")).let { rows -> rows.keys().asSequence().associateWith { val p = rows.getJSONObject(it); Position(p.getDouble("seconds"), p.getDouble("duration")) } }
            val results = query.apply(movies, marks, positions)
            val actual = results.map { it.id }
            case.optJSONArray("expectedPick")?.strings()?.let { allowed ->
                val picked = pickMovie(results, marks, case.optString("pickExcluding"))?.id
                if (if (allowed.isEmpty()) picked != null else picked !in allowed) failures += "${case.getString("name")}: invalid pick $picked"
            }
            if (actual != expected) failures += "${case.getString("name")}: expected $expected, got $actual"
        }
        val folders = fixture.getJSONArray("folderBrowser")
        for (index in 0 until folders.length()) {
            val case = folders.getJSONObject(index)
            val titles = case.optJSONObject("titles")?.let { t -> t.keys().asSequence().associateWith { t.getString(it) } } ?: emptyMap()
            val scope = case.optJSONArray("movies")?.let { rows -> (0 until rows.length()).map { Movie.parse(rows.getJSONObject(it)) } } ?: movies
            if (case.has("current")) folderLevel(case.getString("current"), case.getString("root"), scope).let { if (it != case.getString("expectedLevel")) failures += "${case.getString("name")}: expected level ${case.getString("expectedLevel")}, got $it" }
            val options = if (case.has("search")) matchingFolders(case.getString("search"), case.getString("root"), scope, titles) else childFolders(case.getString("parent"), case.getString("root"), scope, titles)
            val actual = options.map { listOf(it.path, it.count, it.nested) }
            case.optJSONObject("homes")?.let { homes -> homes.keys().forEach { folder -> folderHome(folder, case.getString("root"), scope).let { if (it != homes.getString(folder)) failures += "${case.getString("name")}: expected home ${homes.getString(folder)} for $folder, got $it" } } }
            case.optJSONArray("expectedNames")?.strings()?.let { names -> if (options.map { it.name } != names) failures += "${case.getString("name")}: expected names $names, got ${options.map { it.name }}" }
            val expected = case.getJSONArray("expected").let { rows -> (0 until rows.length()).map { rows.getJSONArray(it).let { r -> listOf(r.getString(0), r.getInt(1), r.getBoolean(2)) } } }
            if (actual != expected) failures += "${case.getString("name")}: expected $expected, got $actual"
        }
        val artists = ArtistIndex(movies)
        val artistCases = fixture.getJSONArray("artistIndex")
        for (index in 0 until artistCases.length()) {
            val case = artistCases.getJSONObject(index)
            val actual = artists.visible(case.getString("search")); val expected = case.getJSONArray("expected").strings()
            if (actual != expected) failures += "artists '${case.getString("search")}': expected $expected, got $actual"
        }
        assertEquals(failures.joinToString("\n"), emptyList<String>(), failures)
    }

    @Test fun cinemaStageFacetsSortingAndLeadArtists() {
        val shortClip = Movie("s", "Clip", "Solo", "Solo", 540.0, 50.0, 10.0, "2024-01-01", 1080, "", "", listOf("Drama", "Action"), listOf("Lead One", "Co Star"), false, "Solo/c.mp4", "StudioA", "m")
        val scene = Movie("m", "Scene", "Studio", "Studio", 2400.0, 100.0, 20.0, "2025-02-01", 1080, "", "", listOf("Drama"), listOf("Lead One", "Co Star"), true, "Studio/m.mp4", "StudioB", "")
        val feature = Movie("f", "Feature", "Studio", "Studio", 7200.0, 300.0, 30.0, "2023-05-01", 1080, "", "", listOf("Drama", "Action"), listOf("Lead Two", "Co Star"), true, "Studio/f.mp4", "StudioB", "")
        val catalog = listOf(shortClip, scene, feature)

        assertEquals(listOf("s", "f"), FilmQuery(categories = setOf("drama", "action"), matchAllCategories = true).apply(catalog, emptyMap()).map { it.id })
        assertEquals(listOf("f", "m"), FilmQuery(studio = "studiob").apply(catalog, emptyMap()).map { it.id })
        assertEquals(listOf("s"), FilmQuery(duration = DurationFilter.SHORT).apply(catalog, emptyMap()).map { it.id })
        assertEquals(listOf("m"), FilmQuery(duration = DurationFilter.MEDIUM).apply(catalog, emptyMap()).map { it.id })
        assertEquals(listOf("f"), FilmQuery(duration = DurationFilter.FEATURE).apply(catalog, emptyMap()).map { it.id })
        assertEquals(listOf("f", "m"), FilmQuery(onlySubtitled = true).apply(catalog, emptyMap()).map { it.id })
        assertEquals(listOf("s", "m"), FilmQuery(onlySeries = true).apply(catalog, emptyMap()).map { it.id })
        assertEquals(listOf("s", "m", "f"), FilmQuery(sort = Sort.DURATION, sortReversed = true).apply(catalog, emptyMap()).map { it.id })
        val s1 = FilmQuery(sort = Sort.SHUFFLE, shuffleSeed = 42L).apply(catalog, emptyMap()).map { it.id }
        val s2 = FilmQuery(sort = Sort.SHUFFLE, shuffleSeed = 42L).apply(catalog, emptyMap()).map { it.id }
        assertEquals(s1, s2)
        assertEquals(setOf("s", "m", "f"), s1.toSet())

        val index = ArtistIndex(catalog)
        assertEquals(true, index.isLead("Lead One"))
        assertEquals(false, index.isLead("Co Star"))
        assertEquals(listOf("Lead One"), index.visible("", ArtistFilter.LEAD, ArtistSort.FILMS, emptyMap()))
        assertEquals(listOf("Co Star", "Lead One"), index.visible("", ArtistFilter.ALL, ArtistSort.FILMS, emptyMap()))
        assertEquals(listOf("Lead Two"), index.visible("", ArtistFilter.FAVORITES, ArtistSort.FAVORITES, mapOf("Lead Two" to true)))
    }

    @Test fun seriesRelatedAndPlaylists() {
        val p1 = Movie("p1", "Saga, Part 1", "F", "F", 1200.0, 100.0, 1.0, "2024-01-01", 1080, "", "", listOf("Drama", "Office"), listOf("Jane Doe"), false, studio = "Alpha", nextPart = "p2", seriesParts = listOf("p1", "p2"))
        val p2 = Movie("p2", "Saga, Part 2", "F", "F", 1200.0, 100.0, 2.0, "2024-01-02", 1080, "", "", listOf("Drama", "Office"), listOf("Jane Doe"), false, studio = "Alpha", prevPart = "p1", seriesParts = listOf("p1", "p2"))
        val rel = Movie("rel", "Another Night", "F", "F", 1200.0, 100.0, 3.0, "2024-02-01", 1080, "", "", listOf("Drama"), listOf("Jane Doe"), false, studio = "Alpha")
        val unr = Movie("unr", "Other", "G", "G", 1200.0, 100.0, 4.0, "2024-01-01", 1080, "", "", listOf("SciFi"), listOf("Someone Else"), false, studio = "Beta")
        val catalog = listOf(p2, p1, rel, unr)

        assertEquals(listOf("rel"), relatedMovies(p1, catalog).map { it.id })
        val playlists = mapOf("pl-1" to Playlist("pl-1", "Weekend", listOf("p2", "unr")))
        assertEquals(listOf("unr", "p2"), FilmQuery(playlistID = "pl-1").apply(catalog, emptyMap(), playlists = playlists).map { it.id })
    }
}
