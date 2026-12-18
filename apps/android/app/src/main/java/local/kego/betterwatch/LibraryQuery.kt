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

// Mirrors the FilmQuery contract shared by Mac and iPad.
data class FilmQuery(
    val folder: String = "", val subfolder: String = "", val search: String = "", val artist: String = "",
    val categories: Set<String> = emptySet(), val list: SavedList = SavedList.ALL, val sort: Sort = Sort.NAME
) {
    fun matchesCategories(movie: Movie) = categories.isEmpty() ||
        if (movie.categories.isEmpty()) "__uncategorized" in categories else movie.categories.any { it.lowercase(Locale.ROOT) in categories }

    fun apply(movies: List<Movie>, marks: Map<String, Marks>, positions: Map<String, Position> = emptyMap()): List<Movie> {
        val text = search.trim().searchKey()
        val natural = naturalOrder()
        val titles = compareBy<Movie, String>(natural) { it.title }.thenBy { it.id }
        val order = when (sort) {
            Sort.NAME -> titles
            Sort.FOLDER -> compareBy<Movie, String>(natural) { it.folder }.then(titles)
            Sort.DURATION -> compareByDescending<Movie> { it.duration }.then(titles)
            Sort.SIZE -> compareByDescending<Movie> { it.size }.then(titles)
            Sort.MODIFIED -> compareByDescending<Movie> { it.modified }.then(titles)
            Sort.RELEASE_NEW -> compareBy<Movie> { it.release.isEmpty() }.thenByDescending { it.release }.then(titles)
            Sort.RELEASE_OLD -> compareBy<Movie> { it.release.isEmpty() }.thenBy { it.release }.then(titles)
        }
        return movies.filter { m ->
            val mark = marks[m.id] ?: Marks()
            (folder.isEmpty() || m.topFolder == folder) && (subfolder.isEmpty() || m.folder == subfolder || m.folder.startsWith("$subfolder/")) &&
            (artist.isEmpty() || artist in m.artists) && (text.isEmpty() || m.title.searchKey().contains(text) || m.relativePath.searchKey().contains(text) ||
                m.studio.searchKey().contains(text) || m.artists.any { it.searchKey().contains(text) } || m.categories.any { it.searchKey().contains(text) }) &&
            matchesCategories(m) &&
            when (list) { SavedList.ALL -> true; SavedList.CONTINUING -> !mark.watched && (positions[m.id]?.resume ?: 0.0) > 0; SavedList.FAVORITE -> mark.favorite; SavedList.LATER -> mark.watchLater; SavedList.WATCHED -> mark.watched; SavedList.UNWATCHED -> !mark.watched }
        }.sortedWith(order)
    }
}

data class LibraryResults(val movies: List<Movie> = emptyList(), val categories: List<CategoryOption> = emptyList(), val query: FilmQuery? = null, val ready: Boolean = false, val folderScope: List<Movie> = emptyList())

// Input is the current filtered view. Reroll repeats only when it is the sole match.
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
    val counts: Map<String, Int> = movies.flatMap { it.artists.distinct() }.groupingBy { it }.eachCount()
    private val folders = movies.flatMap { it.folder.split("/") }.toSet()
    private val names = counts.keys.sortedWith(compareByDescending<String> { it in folders }.thenByDescending { counts[it] }.then(naturalOrder()))
    fun visible(search: String): List<String> = search.trim().searchKey().let { key ->
        if (key.isEmpty()) names.filter { (counts[it] ?: 0) > 1 || it in folders } else names.filter { it.searchKey().contains(key) }
    }
}
