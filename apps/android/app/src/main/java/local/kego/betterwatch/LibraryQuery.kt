package local.kego.betterwatch

import android.icu.text.Collator
import android.icu.text.RuleBasedCollator
import java.text.Normalizer
import java.util.Locale

private val accents = Regex("\\p{M}+")
private fun String.searchKey() = Normalizer.normalize(this, Normalizer.Form.NFD).replace(accents, "").lowercase(Locale.ROOT)
fun naturalOrder(): Comparator<String> = (Collator.getInstance() as RuleBasedCollator).apply {
    strength = Collator.PRIMARY
    numericCollation = true
}.let { collator -> Comparator { a, b -> collator.compare(a, b) } }

enum class GridDensity(val label: String) {
    LARGE("Large"), CINEMA("Cinema"), COMPACT("Compact");
    fun next() = entries[(ordinal + 1) % entries.size]
}

enum class DurationFilter(val label: String) {
    ANY("Any Length"), SHORT("Under 15m"), MEDIUM("15–60m"), FEATURE("60m+");
    fun matches(duration: Double): Boolean = when (this) {
        ANY -> true
        SHORT -> duration > 0 && duration < 900
        MEDIUM -> duration >= 900 && duration < 3600
        FEATURE -> duration >= 3600
    }
}

enum class ArtistFilter(val label: String) { LEAD("Lead"), FAVORITES("Favorites"), ALL("All Cast") }
enum class ArtistSort(val label: String) { FILMS("Most Films"), FAVORITES("Favorites First"), RECENT("Latest Release"), NAME("A–Z") }

data class FilmQuery(
    val folder: String = "", val subfolder: String = "", val search: String = "", val artist: String = "",
    val categories: Set<String> = emptySet(), val list: SavedList = SavedList.ALL, val sort: Sort = Sort.NAME,
    val studio: String = "", val matchAllCategories: Boolean = false, val duration: DurationFilter = DurationFilter.ANY,
    val onlySubtitled: Boolean = false, val onlySeries: Boolean = false, val sortReversed: Boolean = false, val shuffleSeed: Long = 0L,
    val playlistID: String = ""
) {
    val hasSecondaryFilters get() = studio.isNotEmpty() || duration != DurationFilter.ANY || onlySubtitled || onlySeries

    fun matchesCategories(movie: Movie): Boolean {
        if (categories.isEmpty()) return true
        if (!matchAllCategories) {
            return if (movie.categories.isEmpty()) "__uncategorized" in categories else movie.categories.any { it.lowercase(Locale.ROOT) in categories }
        }
        if (movie.categories.isEmpty()) return categories == setOf("__uncategorized")
        if ("__uncategorized" in categories) return false
        val lower = movie.categories.map { it.lowercase(Locale.ROOT) }.toSet()
        return categories.all { it in lower }
    }

    fun apply(
        movies: List<Movie>, marks: Map<String, Marks>, positions: Map<String, Position> = emptyMap(),
        includeCategories: Boolean = true, includeStudio: Boolean = true, includeArtist: Boolean = true,
        seriesIDs: Set<String>? = null, playlists: Map<String, Playlist> = emptyMap()
    ): List<Movie> {
        val text = search.trim().searchKey()
        val studioKey = studio.lowercase(Locale.ROOT)
        val series = if (onlySeries) (seriesIDs ?: seriesIDs(movies)) else emptySet()
        val playlistSet = if (playlistID.isEmpty()) null else playlists[playlistID]?.items?.toSet() ?: emptySet()
        val filtered = movies.filter { m ->
            val mark = marks[m.id] ?: Marks()
            (playlistSet == null || m.id in playlistSet) &&
            (folder.isEmpty() || m.topFolder == folder) &&
            (subfolder.isEmpty() || m.folder == subfolder || m.folder.startsWith("$subfolder/")) &&
            (!includeArtist || artist.isEmpty() || artist in m.artists) &&
            (!includeStudio || studioKey.isEmpty() || m.studio.lowercase(Locale.ROOT) == studioKey) &&
            duration.matches(m.duration) &&
            (!onlySubtitled || m.english) &&
            (!onlySeries || m.id in series) &&
            (text.isEmpty() || m.title.searchKey().contains(text) || m.relativePath.searchKey().contains(text) ||
                m.studio.searchKey().contains(text) || m.artists.any { it.searchKey().contains(text) } || m.categories.any { it.searchKey().contains(text) }) &&
            (!includeCategories || matchesCategories(m)) &&
            when (list) {
                SavedList.ALL -> true
                SavedList.CONTINUING -> !mark.watched && (positions[m.id]?.resume ?: 0.0) > 0
                SavedList.FAVORITE -> mark.favorite
                SavedList.LATER -> mark.watchLater
                SavedList.WATCHED -> mark.watched
                SavedList.UNWATCHED -> !mark.watched
            }
        }
        if (sort == Sort.SHUFFLE) {
            return filtered.sortedWith(compareBy<Movie> { shuffleKey(shuffleSeed, it.id) }.thenBy { it.id })
        }
        val natural = naturalOrder()
        val titles = compareBy<Movie, String>(natural) { it.title }.thenBy { it.id }
        val rev = sortReversed
        val order: Comparator<Movie> = when (sort) {
            Sort.NAME -> if (rev) compareByDescending<Movie, String>(natural) { it.title }.thenBy { it.id } else titles
            Sort.FOLDER -> (if (rev) compareByDescending<Movie, String>(natural) { it.folder } else compareBy(natural) { it.folder }).then(titles)
            Sort.DURATION -> if (rev) compareBy<Movie> { it.duration <= 0 }.thenBy { it.duration }.then(titles) else compareByDescending<Movie> { it.duration }.then(titles)
            Sort.SIZE -> (if (rev) compareBy<Movie> { it.size } else compareByDescending { it.size }).then(titles)
            Sort.MODIFIED -> (if (rev) compareBy<Movie> { it.modified } else compareByDescending { it.modified }).then(titles)
            Sort.RELEASE_NEW -> if (rev) compareBy<Movie> { it.release.isEmpty() }.thenBy { it.release }.then(titles) else compareBy<Movie> { it.release.isEmpty() }.thenByDescending { it.release }.then(titles)
            Sort.RELEASE_OLD -> if (rev) compareBy<Movie> { it.release.isEmpty() }.thenByDescending { it.release }.then(titles) else compareBy<Movie> { it.release.isEmpty() }.thenBy { it.release }.then(titles)
            Sort.SHUFFLE -> titles
        }
        return filtered.sortedWith(order)
    }
}

fun seriesIDs(movies: List<Movie>): Set<String> {
    val ids = hashSetOf<String>()
    movies.forEach { m ->
        if (m.seriesParts.size > 1) ids.addAll(m.seriesParts)
        if (m.nextPart.isNotEmpty()) { ids += m.id; ids += m.nextPart }
        if (m.prevPart.isNotEmpty()) { ids += m.id; ids += m.prevPart }
    }
    return ids
}

fun relatedMovies(movie: Movie, movies: List<Movie>, limit: Int = 8): List<Movie> {
    val excluded = movie.seriesParts.toSet() + movie.id
    val artists = movie.artists.map { it.lowercase(Locale.ROOT) }.toSet()
    val lead = movie.artists.firstOrNull()?.lowercase(Locale.ROOT)
    val studio = movie.studio.lowercase(Locale.ROOT)
    val cats = movie.categories.map { it.lowercase(Locale.ROOT) }.toSet()
    val scored = ArrayList<Pair<Movie, Double>>()
    for (item in movies) {
        if (item.id in excluded) continue
        var score = 0.0
        if (artists.isNotEmpty() && item.artists.isNotEmpty()) {
            val lower = item.artists.map { it.lowercase(Locale.ROOT) }.toSet()
            val shared = artists.count { it in lower }
            if (shared > 0) {
                score += shared * 4.0
                if (lead != null && item.artists.firstOrNull()?.lowercase(Locale.ROOT) == lead) score += 2.0
            }
        }
        if (studio.isNotEmpty() && item.studio.lowercase(Locale.ROOT) == studio) score += 3.0
        if (cats.isNotEmpty() && item.categories.isNotEmpty()) {
            val shared = item.categories.map { it.lowercase(Locale.ROOT) }.toSet().count { it in cats }
            if (shared > 0) score += shared * 1.5
        }
        if (item.folder == movie.folder) score += 1.0
        if (score >= 3.0) scored += item to score
    }
    val natural = naturalOrder()
    return scored.sortedWith(
        compareByDescending<Pair<Movie, Double>> { it.second }
            .thenByDescending { it.first.release }
            .then(compareBy(natural) { it.first.title })
    ).take(limit).map { it.first }
}

object SpriteSheet {
    const val COLS = 4
    const val ROWS = 4
    const val COUNT = COLS * ROWS
    fun index(seconds: Double, duration: Double): Int {
        if (duration <= 0) return 0
        val fraction = (seconds / duration).coerceIn(0.0, 0.9999)
        return (fraction * COUNT).toInt().coerceIn(0, COUNT - 1)
    }
    fun seconds(duration: Double, index: Int): Double {
        if (duration <= 0) return 0.0
        val maxTime = (duration - 1.0).coerceAtLeast(0.0)
        if (maxTime <= 0.0) return 0.0
        return kotlin.math.floor((duration * (index + 0.5)) / COUNT).coerceIn(0.0, maxTime)
    }
}

fun shuffleKey(seed: Long, id: String): ULong {
    var h = seed.toULong() + 0x9E3779B97F4A7C15UL
    for (byte in id.encodeToByteArray()) h = (h xor (byte.toUByte().toULong())) * 0x100000001B3UL
    h = (h xor (h shr 30)) * 0xBF58476D1CE4E5B9UL
    h = (h xor (h shr 27)) * 0x94D049BB133111EBUL
    return h xor (h shr 31)
}

data class StudioOption(val name: String, val count: Int)
data class ArtistOption(val name: String, val count: Int)

fun studioOptions(movies: List<Movie>): List<StudioOption> {
    val natural = naturalOrder()
    return movies.mapNotNull { it.studio.trim().takeIf(String::isNotEmpty) }
        .groupBy { it.lowercase(Locale.ROOT) }
        .map { (_, names) -> StudioOption(names.first(), names.size) }
        .sortedWith(compareByDescending<StudioOption> { it.count }.then(compareBy(natural) { it.name }))
}

fun artistOptions(movies: List<Movie>): List<ArtistOption> {
    val natural = naturalOrder()
    return movies.flatMap { it.artists.distinct() }
        .groupingBy { it }.eachCount()
        .map { (name, count) -> ArtistOption(name, count) }
        .sortedWith(compareByDescending<ArtistOption> { it.count }.then(compareBy(natural) { it.name }))
}

data class LibraryResults(
    val movies: List<Movie> = emptyList(),
    val categories: List<CategoryOption> = emptyList(),
    val query: FilmQuery? = null,
    val ready: Boolean = false,
    val folderScope: List<Movie> = emptyList(),
    val studios: List<StudioOption> = emptyList(),
    val scopeArtists: List<ArtistOption> = emptyList(),
    val subtitledCount: Int = 0,
    val seriesCount: Int = 0
)

fun pickMovie(movies: List<Movie>, marks: Map<String, Marks>, excluding: String? = null): Movie? {
    val candidates = movies.filter { marks[it.id]?.watched != true }
    val alternatives = candidates.filter { it.id != excluding }
    return alternatives.ifEmpty { candidates }.randomOrNull()
}

data class CategoryOption(val key: String, val name: String, val count: Int)

fun categoryOptions(movies: List<Movie>): List<CategoryOption> = movies
    .flatMap { movie -> movie.categories.ifEmpty { listOf("__uncategorized") }.distinctBy { it.lowercase(Locale.ROOT) } }
    .groupBy { it.lowercase(Locale.ROOT) }
    .map { (key, names) -> CategoryOption(key, if (key == "__uncategorized") "Uncategorized" else names.first(), names.size) }
    .sortedWith(compareBy<CategoryOption> { it.key == "__uncategorized" }.thenByDescending { it.count }.then(compareBy(naturalOrder()) { it.name }))

fun categoryLabel(selected: Set<String>, options: List<CategoryOption>) = when (selected.size) {
    0 -> "All categories"
    1 -> options.firstOrNull { it.key == selected.first() }?.name ?: selected.first()
    else -> "${selected.size} categories"
}

data class FolderOption(val path: String, val name: String, val count: Int, val nested: Boolean)

private fun folderOrder() = compareByDescending<FolderOption> { it.count }.then(compareBy(naturalOrder()) { it.name })

fun folderLeaf(path: String, titles: Map<String, String>) = titles[path] ?: path.substringAfterLast('/')

fun folderDisplay(path: String, root: String, titles: Map<String, String>): String {
    val parts = path.split("/")
    val skip = if (root.isEmpty()) 0 else root.split("/").size
    return (skip until parts.size).joinToString(" / ") { folderLeaf(parts.take(it + 1).joinToString("/"), titles) }
}

fun parentFolder(path: String, root: String) = path.substringBeforeLast('/').let { if (it == root || !path.contains('/')) "" else it }

private class FolderTally(val counts: Map<String, Int>, val nested: Set<String>)

private fun folderTally(parent: String, movies: List<Movie>): FolderTally {
    val prefix = "$parent/"
    val counts = hashMapOf<String, Int>()
    movies.filter { it.folder.startsWith(prefix) }.forEach { movie ->
        val parts = movie.folder.removePrefix(prefix).split("/")
        for (depth in parts.indices) parts.take(depth + 1).joinToString("/").let { counts[it] = (counts[it] ?: 0) + 1 }
    }
    return FolderTally(counts, counts.filter { it.value > 1 && it.key.contains('/') }.keys.map { it.substringBeforeLast('/') }.toSet())
}

fun folderLevel(current: String, root: String, movies: List<Movie>): String {
    var level = current
    while (level.isNotEmpty() && level != root && folderTally(level, movies).counts.none { !it.key.contains('/') && it.value > 1 }) level = parentFolder(level, root)
    return level.ifEmpty { root }
}

fun folderHome(folder: String, root: String, movies: List<Movie>): String {
    var path = folder
    while (path != root && parentFolder(path, root).isNotEmpty() && movies.count { it.folder == path || it.folder.startsWith("$path/") } < 2) path = parentFolder(path, root)
    return path
}

fun childFolders(parent: String, root: String, movies: List<Movie>, titles: Map<String, String> = emptyMap()): List<FolderOption> {
    val tally = folderTally(parent, movies); val prefix = "$parent/"
    return tally.counts.filter { (name, count) -> !name.contains('/') && (parent == root || count > 1) }
        .map { (name, count) -> FolderOption(prefix + name, titles[prefix + name] ?: name, count, name in tally.nested) }.sortedWith(folderOrder())
}

fun matchingFolders(text: String, root: String, movies: List<Movie>, titles: Map<String, String> = emptyMap()): List<FolderOption> {
    val tally = folderTally(root, movies); val prefix = "$root/"; val key = text.trim().searchKey()
    return tally.counts.filter { (path, count) ->
        (count > 1 || !path.contains('/')) && (path.substringAfterLast('/').searchKey().contains(key) || folderLeaf(prefix + path, titles).searchKey().contains(key))
    }.map { (path, count) -> FolderOption(prefix + path, folderDisplay(prefix + path, root, titles), count, path in tally.nested) }.sortedWith(folderOrder())
}

class ArtistIndex(movies: List<Movie> = emptyList()) {
    val counts: Map<String, Int>
    val firstBilled: Map<String, Int>
    val latestRelease: Map<String, String>
    val totalDuration: Map<String, Double>
    val topCategories: Map<String, List<String>>
    val topStudios: Map<String, List<String>>
    private val folders: Set<String>
    private val names: List<String>

    init {
        val c = hashMapOf<String, Int>()
        val fb = hashMapOf<String, Int>()
        val lr = hashMapOf<String, String>()
        val td = hashMapOf<String, Double>()
        val ct = hashMapOf<String, MutableMap<String, Int>>()
        val st = hashMapOf<String, MutableMap<String, Int>>()
        val f = hashSetOf<String>()
        for (movie in movies) {
            movie.artists.firstOrNull()?.let { fb[it] = (fb[it] ?: 0) + 1 }
            for (artist in movie.artists.distinct()) {
                c[artist] = (c[artist] ?: 0) + 1
                if (movie.release.isNotEmpty() && movie.release > (lr[artist] ?: "")) lr[artist] = movie.release
                td[artist] = (td[artist] ?: 0.0) + movie.duration
                if (movie.studio.isNotEmpty()) {
                    val map = st.getOrPut(artist) { hashMapOf() }
                    map[movie.studio] = (map[movie.studio] ?: 0) + 1
                }
                val catMap = ct.getOrPut(artist) { hashMapOf() }
                for (cat in movie.categories.distinct()) catMap[cat] = (catMap[cat] ?: 0) + 1
            }
            movie.folder.split("/").forEach { if (it.isNotEmpty()) f += it }
        }
        val natural = naturalOrder()
        counts = c
        firstBilled = fb
        latestRelease = lr
        totalDuration = td
        topCategories = ct.mapValues { (_, m) -> m.entries.sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.then(compareBy(natural) { it.key })).take(6).map { it.key } }
        topStudios = st.mapValues { (_, m) -> m.entries.sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.then(compareBy(natural) { it.key })).take(3).map { it.key } }
        folders = f
        names = c.keys.sortedWith(compareByDescending<String> { it in f }.thenByDescending { c[it] }.then(natural))
    }

    fun isLead(name: String): Boolean {
        if (name in folders) return true
        val total = counts[name] ?: 0
        if (total <= 0) return false
        return (firstBilled[name] ?: 0).toDouble() / total.toDouble() >= 0.3
    }

    fun visible(search: String): List<String> = search.trim().searchKey().let { key ->
        if (key.isEmpty()) names.filter { (counts[it] ?: 0) > 1 || it in folders } else names.filter { it.searchKey().contains(key) }
    }

    fun visible(search: String, filter: ArtistFilter, sort: ArtistSort, favorites: Map<String, Boolean>): List<String> {
        val key = search.trim().searchKey()
        val base = if (key.isNotEmpty()) {
            names.filter { it.searchKey().contains(key) && (filter != ArtistFilter.FAVORITES || favorites[it] == true) }
        } else {
            when (filter) {
                ArtistFilter.FAVORITES -> names.filter { favorites[it] == true }
                ArtistFilter.LEAD -> names.filter { ((counts[it] ?: 0) > 1 || it in folders) && isLead(it) }
                ArtistFilter.ALL -> names.filter { (counts[it] ?: 0) > 1 || it in folders }
            }
        }
        val natural = naturalOrder()
        return when (sort) {
            ArtistSort.FILMS -> base.sortedWith(compareByDescending<String> { counts[it] ?: 0 }.then(natural))
            ArtistSort.FAVORITES -> base.sortedWith(compareByDescending<String> { favorites[it] == true }.thenByDescending { counts[it] ?: 0 }.then(natural))
            ArtistSort.RECENT -> base.sortedWith(compareBy<String> { (latestRelease[it] ?: "").isEmpty() }.thenByDescending { latestRelease[it] ?: "" }.thenByDescending { counts[it] ?: 0 }.then(natural))
            ArtistSort.NAME -> base.sortedWith(natural)
        }
    }
}
