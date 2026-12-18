package local.kego.betterwatch

import android.app.Application
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.text.format.Formatter
import android.util.LruCache
import androidx.compose.runtime.*
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.random.Random

fun JSONArray.strings(): List<String> = (0 until length()).map { getString(it) }
private fun JSONObject.text(key: String) = if (isNull(key)) "" else optString(key)
data class Movie(val id: String, val title: String, val folder: String, val topFolder: String,
    val duration: Double, val size: Double, val modified: Double, val release: String,
    val height: Int, val description: String, val thumbnail: String,
    val categories: List<String>, val artists: List<String>, val english: Boolean, val relativePath: String = "$folder/$title", val studio: String = "", val nextPart: String = "", val prevPart: String = "", val seriesParts: List<String> = emptyList()) {
    val displayTitle = title.replace(Regex("\\s*\\[HD]\\s*$"), "")
    val minutes get() = if (duration > 0) "${(duration / 60).toInt().coerceAtLeast(1)}m" else ""
    fun byline(excluding: String = "") = listOf(artists.filter { it != excluding }.joinToString(", "), release.take(4)).filter { it.isNotEmpty() }.joinToString(", ")
    val facts get() = listOf(release.take(4), minutes, if (height > 0) "${height}p" else "").filter { it.isNotEmpty() }.joinToString(", ")
    companion object {
        fun parse(j: JSONObject) = Movie(j.getString("id"), j.getString("title"), j.optString("folder"), j.optString("topFolder"),
            j.optDouble("duration", 0.0), j.optDouble("size", 0.0), j.optDouble("modified", 0.0), j.text("releaseDate"), j.optInt("height"), j.text("description"), j.text("thumbnail"),
            j.optJSONArray("categories")?.strings() ?: emptyList(), j.optJSONArray("artists")?.strings() ?: emptyList(), j.optBoolean("hasEnglishSub"), j.optString("relativePath", "${j.optString("folder")}/${j.getString("title")}"), j.text("studio"), j.text("nextPart"), j.text("prevPart"), j.optJSONArray("seriesParts")?.strings() ?: emptyList())
    }
}
data class Playlist(val id: String, val name: String, val items: List<String>) {
    companion object {
        fun parse(id: String, j: JSONObject) = Playlist(id, j.optString("name"), j.optJSONArray("items")?.strings() ?: emptyList())
    }
}
data class Marks(val favorite: Boolean = false, val watchLater: Boolean = false, val watched: Boolean = false) {
    fun get(field: String) = when (field) { "favorite" -> favorite; "watchLater" -> watchLater; else -> watched }
    fun toggled(field: String) = when (field) { "favorite" -> copy(favorite = !favorite); "watchLater" -> copy(watchLater = !watchLater); else -> copy(watched = !watched) }
    companion object { fun parse(j: JSONObject) = Marks(j.optBoolean("favorite"), j.optBoolean("watchLater"), j.optBoolean("watched")) }
}
data class Position(val seconds: Double, val duration: Double) {
    val resume get() = if (seconds.isFinite() && duration.isFinite() && seconds >= 5 && seconds < duration - 10) seconds else 0.0
    val fraction get() = if (resume > 0) (seconds / duration).toFloat() else 0f
    val remaining get() = "${kotlin.math.ceil((duration - seconds).coerceAtLeast(0.0) / 60).toInt()}m left"
}
enum class SavedList(val label: String) { ALL("All Films"), CONTINUING("Continue Watching"), FAVORITE("Favorites"), LATER("Watch Later"), UNWATCHED("Unwatched"), WATCHED("Watched") }
enum class Sort(val label: String) {
    NAME("Name"), FOLDER("Folder"), DURATION("Duration"), SIZE("Size"), MODIFIED("Newest"), RELEASE_NEW("Newest release"), RELEASE_OLD("Oldest release"), SHUFFLE("Shuffle");
    val reversible get() = this != SHUFFLE
}

data class DriveStorage(val free: Long, val total: Long) {
    val used get() = if (total > 0) ((total - free).toFloat() / total).coerceIn(0f, 1f) else 0f
    fun freeLabel(context: Context) = "${Formatter.formatFileSize(context, free)} free"
    fun label(context: Context) = "${Formatter.formatFileSize(context, free)} free of ${Formatter.formatFileSize(context, total)}"
}

data class FolderPreview(val monogram: String, val hue: Float, val muted: Boolean, val solo: Boolean)
enum class FolderSort { COUNT, NAME }

class LibraryModel(application: Application) : AndroidViewModel(application) {
    private val preferences = application.getSharedPreferences("library", 0)
    var server by mutableStateOf(preferences.getString("server", null) ?: "http://100.84.91.81:3300"); private set
    val http = OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).readTimeout(90, TimeUnit.SECONDS).build()
    private val eventsHttp = http.newBuilder().readTimeout(0, TimeUnit.SECONDS).build()
    var movies by mutableStateOf(emptyList<Movie>()); private set
    var marks by mutableStateOf<Map<String, Marks>>(emptyMap()); private set
    var artistMarks by mutableStateOf<Map<String, Boolean>>(emptyMap()); private set
    var playlists by mutableStateOf<Map<String, Playlist>>(emptyMap()); private set
    val positions = mutableStateMapOf<String, Position>()
    var directories by mutableStateOf(emptyList<String>()); private set
    var folderTitles by mutableStateOf(emptyMap<String, String>()); private set
    var artistPhotos by mutableStateOf(emptyMap<String, String>()); private set
    var storage by mutableStateOf<DriveStorage?>(null); private set
    private var artistCache: Triple<List<Movie>, String, ArtistIndex>? = null
    private var allArtistCache: Pair<List<Movie>, ArtistIndex>? = null
    val allArtists: ArtistIndex get() = allArtistCache?.takeIf { it.first === movies }?.second
        ?: ArtistIndex(movies).also { allArtistCache = movies to it }
    val artists: ArtistIndex get() = artistCache?.takeIf { it.first === movies && it.second == folder }?.third
        ?: ArtistIndex(if (folder.isEmpty()) movies else movies.filter { it.topFolder == folder }).also { artistCache = Triple(movies, folder, it) }
    var folderPreviews by mutableStateOf<Map<String, FolderPreview>>(emptyMap()); private set
    var folderSort by mutableStateOf(FolderSort.entries.firstOrNull { it.name == preferences.getString("folderSort", null) } ?: FolderSort.COUNT)
    fun toggleFolderSort() {
        folderSort = if (folderSort == FolderSort.COUNT) FolderSort.NAME else FolderSort.COUNT
        preferences.edit().putString("folderSort", folderSort.name).apply()
    }
    fun listCount(value: SavedList): Int = when (value) {
        SavedList.ALL -> movies.size
        SavedList.CONTINUING -> movies.count { marks[it.id]?.watched != true && (positions[it.id]?.resume ?: 0.0) > 0 }
        SavedList.FAVORITE -> movies.count { marks[it.id]?.favorite == true }
        SavedList.LATER -> movies.count { marks[it.id]?.watchLater == true }
        SavedList.WATCHED -> movies.count { marks[it.id]?.watched == true }
        SavedList.UNWATCHED -> movies.count { marks[it.id]?.watched != true }
    }
    val favoriteArtists: List<String> get() = allArtists.visible("", ArtistFilter.FAVORITES, ArtistSort.FILMS, artistMarks)
    val leadArtistCount: Int get() = allArtists.visible("", ArtistFilter.LEAD, ArtistSort.FILMS, artistMarks).size
    val sortedPlaylists: List<Playlist> get() = playlists.values.sortedWith(compareBy(naturalOrder()) { it.name })
    fun playlistCount(id: String): Int {
        val items = playlists[id]?.items ?: return 0
        val valid = movies.mapTo(hashSetOf()) { it.id }
        return items.count { it in valid }
    }
    var loading by mutableStateOf(false); private set
    var live by mutableStateOf(false); private set
    var syncPaused by mutableStateOf(false); private set
    var error by mutableStateOf<String?>(null)
    var list by mutableStateOf(SavedList.ALL)
    var playlistID by mutableStateOf("")
    var folder by mutableStateOf("")
    var subfolder by mutableStateOf("")
    var search by mutableStateOf("")
    var category by mutableStateOf<Set<String>>(emptySet())
    var matchAllCategories by mutableStateOf(true)
    var studio by mutableStateOf("")
    var duration by mutableStateOf(DurationFilter.ANY)
    var onlySubtitled by mutableStateOf(false)
    var onlySeries by mutableStateOf(false)
    var sort by mutableStateOf(Sort.NAME)
    var sortReversed by mutableStateOf(false)
    var shuffleSeed by mutableLongStateOf(0L)
    var artist by mutableStateOf("")
    var artistSearch by mutableStateOf("")
    var artistFilter by mutableStateOf(ArtistFilter.LEAD)
    var artistSort by mutableStateOf(ArtistSort.FAVORITES)
    var artistsVisible by mutableStateOf(false)
    var lastArtist by mutableStateOf(""); private set
    var selected by mutableStateOf<Movie?>(null)
    var picking by mutableStateOf(false); private set
    var playing by mutableStateOf<Movie?>(null)
    private var densityVersion by mutableIntStateOf(0)
    private var events: Job? = null
    private var eventsCall: Call? = null
    private data class Write(val base: String, val path: String, val rawBody: String?, val completion: CompletableDeferred<Unit>? = null, val method: String = "POST")
    private val writes = Channel<Write>(Channel.UNLIMITED)
    init {
        viewModelScope.launch {
            for (write in writes) {
                try {
                    if (write.method == "DELETE") requestRaw(write.path, null, write.base, "DELETE")
                    else if (write.rawBody != null) requestRaw(write.path, write.rawBody, write.base, write.method)
                }
                catch (e: Exception) { if (e is CancellationException) throw e; syncPaused = true }
                finally { write.completion?.complete(Unit) }
            }
        }
    }
    private fun densityKey() = "density:${folder.ifEmpty { "__all" }}"
    val density: GridDensity get() {
        densityVersion
        val saved = preferences.getString(densityKey(), null)
        return GridDensity.entries.firstOrNull { it.name == saved } ?: GridDensity.CINEMA
    }
    fun setDensity(next: GridDensity) {
        preferences.edit().putString(densityKey(), next.name).apply()
        densityVersion++
    }
    fun shuffleGrid() {
        shuffleSeed = Random.nextLong()
        sort = Sort.SHUFFLE
        sortReversed = false
    }
    fun toggleSortDirection() {
        if (!sort.reversible) return
        when (sort) {
            Sort.RELEASE_NEW -> { sort = Sort.RELEASE_OLD; sortReversed = false }
            Sort.RELEASE_OLD -> { sort = Sort.RELEASE_NEW; sortReversed = false }
            else -> sortReversed = !sortReversed
        }
    }
    fun toggleCategory(key: String) {
        if (key in category) category = category - key
        else {
            if (key == "__uncategorized" && category.isNotEmpty()) matchAllCategories = false
            category = category + key
        }
    }
    fun setInlineArtist(name: String) {
        artist = if (artist == name) "" else name
        if (artist.isNotEmpty()) lastArtist = artist
    }
    fun toggleArtistFavorite(name: String) {
        val next = !(artistMarks[name] == true)
        artistMarks = artistMarks + (name to next)
        writes.trySend(Write(server, "/api/profile/artistMarks/${Uri.encode(name)}", if (next) "true" else "false"))
    }
    fun createPlaylist(name: String, initialMovieId: String? = null) {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return
        val id = "pl-${java.util.UUID.randomUUID().toString().take(8)}"
        val items = if (initialMovieId != null) listOf(initialMovieId) else emptyList()
        val pl = Playlist(id, trimmed, items)
        playlists = playlists + (id to pl)
        writes.trySend(Write(server, "/api/profile/playlists/${Uri.encode(id)}", JSONObject().put("name", trimmed).put("items", JSONArray(items)).toString()))
    }
    fun renamePlaylist(id: String, name: String) {
        val trimmed = name.trim()
        val existing = playlists[id] ?: return
        if (trimmed.isEmpty()) return
        val updated = existing.copy(name = trimmed)
        playlists = playlists + (id to updated)
        writes.trySend(Write(server, "/api/profile/playlists/${Uri.encode(id)}", JSONObject().put("name", trimmed).put("items", JSONArray(updated.items)).toString()))
    }
    fun deletePlaylist(id: String) {
        playlists = playlists - id
        if (playlistID == id) playlistID = ""
        writes.trySend(Write(server, "/api/profile/playlists/${Uri.encode(id)}", null, method = "DELETE"))
    }
    fun toggleMovieInPlaylist(movieId: String, id: String) {
        val existing = playlists[id] ?: return
        val items = if (movieId in existing.items) existing.items - movieId else existing.items + movieId
        val updated = existing.copy(items = items)
        playlists = playlists + (id to updated)
        writes.trySend(Write(server, "/api/profile/playlists/${Uri.encode(id)}", JSONObject().put("name", updated.name).put("items", JSONArray(items)).toString()))
    }
    fun url(path: String) = server.trimEnd('/') + "/" + path.trimStart('/')
    private val spriteCache = LruCache<String, List<ImageBitmap>>(30)
    suspend fun storyboardTiles(movieId: String): List<ImageBitmap> {
        spriteCache.get(movieId)?.let { return it }
        return withContext(Dispatchers.IO) {
            val request = Request.Builder().url(url("/sprites/$movieId.jpg")).build()
            http.newCall(request).execute().use { resp ->
                if (!resp.isSuccessful) return@withContext emptyList()
                val bytes = resp.body?.bytes() ?: return@withContext emptyList()
                val sheet = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return@withContext emptyList()
                val tileW = sheet.width / SpriteSheet.COLS
                val tileH = sheet.height / SpriteSheet.ROWS
                if (tileW <= 0 || tileH <= 0) return@withContext emptyList()
                val tiles = (0 until SpriteSheet.COUNT).map { i ->
                    Bitmap.createBitmap(sheet, (i % SpriteSheet.COLS) * tileW, (i / SpriteSheet.COLS) * tileH, tileW, tileH).asImageBitmap()
                }
                sheet.recycle()
                spriteCache.put(movieId, tiles)
                tiles
            }
        }
    }
    suspend fun request(path: String, body: JSONObject? = null, base: String = server): JSONObject =
        requestRaw(path, body?.toString(), base)
    private suspend fun requestRaw(path: String, rawBody: String?, base: String = server, method: String = "POST"): JSONObject = withContext(Dispatchers.IO) {
        val request = Request.Builder().url(base.trimEnd('/') + "/" + path.trimStart('/')).apply {
            if (method == "DELETE") delete()
            else if (rawBody != null) post(rawBody.toRequestBody("application/json".toMediaType()))
        }.build()
        http.newCall(request).execute().use {
            if (!it.isSuccessful) throw IOException("Server returned ${it.code}")
            JSONObject(it.body?.string() ?: throw IOException("Empty response"))
        }
    }
    fun configure(address: String) {
        val normalized = address.trim().trimEnd('/')
        require(normalized.startsWith("https://") || normalized.startsWith("http://"))
        disconnect(); server = normalized; preferences.edit().putString("server", normalized).apply()
        movies = emptyList(); marks = emptyMap(); artistMarks = emptyMap(); playlists = emptyMap(); playlistID = ""; storage = null; positions.clear(); connect()
    }
    fun connect() {
        if (loading) return
        viewModelScope.launch {
            loading = true; error = null
            try {
                subscribe()
                val drive = async {
                    try { request("/api/storage").let { DriveStorage(it.getLong("free"), it.getLong("total")) } }
                    catch (e: Exception) { if (e is CancellationException) throw e; null }
                }
                val library = request("/api/library")
                val parsed = withContext(Dispatchers.Default) { val data = library.getJSONArray("movies"); (0 until data.length()).map { Movie.parse(data.getJSONObject(it)) } }
                movies = parsed; directories = library.optJSONArray("directories")?.strings() ?: emptyList()
                folderTitles = library.optJSONObject("folderTitles")?.let { titles -> titles.keys().asSequence().associateWith { titles.getString(it) } } ?: emptyMap()
                artistPhotos = library.optJSONObject("artistPhotos")?.let { photos -> photos.keys().asSequence().associateWith { photos.getString(it) } } ?: emptyMap()
                folderPreviews = buildFolderPreviews(parsed, artistPhotos)
                storage = drive.await()
                if (!live) refreshProfile()
            } catch (e: Exception) { if (e is CancellationException) throw e; error = "Couldn’t connect to your library. Check Tailscale and your server." }
            finally { loading = false }
        }
    }
    private fun snapshot(j: JSONObject) {
        val data = j.getJSONObject("marks")
        marks = data.keys().asSequence().associateWith { Marks.parse(data.getJSONObject(it)) }
        val progress = j.getJSONObject("positions")
        val next = progress.keys().asSequence().associateWith { val p = progress.getJSONObject(it); Position(p.getDouble("seconds"), p.getDouble("duration")) }
        positions.keys.retainAll(next.keys); positions.putAll(next)
        j.optJSONObject("artistMarks")?.let { am ->
            artistMarks = am.keys().asSequence().associateWith { am.optBoolean(it) }
        }
        j.optJSONObject("playlists")?.let { pls ->
            playlists = pls.keys().asSequence().mapNotNull { id -> pls.optJSONObject(id)?.let { id to Playlist.parse(id, it) } }.toMap()
            if (playlistID.isNotEmpty() && playlistID !in playlists) playlistID = ""
        }
        syncPaused = false
    }
    suspend fun flush() { val done = CompletableDeferred<Unit>(); writes.send(Write(server, "", null, done)); done.await() }
    suspend fun refreshProfile() { flush(); snapshot(request("/api/profile")) }
    suspend fun prepareForPlayback() { if (!live) refreshProfile() }
    fun position(id: String) = positions[id]?.resume ?: 0.0
    fun open(movie: Movie) { picking = false; selected = movie }
    fun prevPart(movie: Movie) = movie.prevPart.takeIf { it.isNotEmpty() }?.let { id -> movies.firstOrNull { it.id == id } }
    fun nextPart(movie: Movie) = movie.nextPart.takeIf { it.isNotEmpty() }?.let { id -> movies.firstOrNull { it.id == id } }
    fun seriesList(movie: Movie): List<Movie> {
        if (movie.seriesParts.size <= 1) return emptyList()
        val byId = movies.associateBy { it.id }
        return movie.seriesParts.mapNotNull { byId[it] }
    }
    fun related(movie: Movie, limit: Int = 8) = relatedMovies(movie, movies, limit)
    fun pick(movies: List<Movie>) {
        val movie = pickMovie(movies, marks, if (picking) selected?.id else null) ?: return
        picking = true; selected = movie
    }
    fun toggle(movie: Movie, field: String) {
        val next = (marks[movie.id] ?: Marks()).toggled(field)
        marks = marks + (movie.id to next)
        writes.trySend(Write(server, "/api/profile/marks/${movie.id}", JSONObject().put(field, next.get(field)).toString()))
    }
    fun save(id: String, seconds: Double, duration: Double) {
        if (!seconds.isFinite() || !duration.isFinite() || duration <= 0) return
        val position = Position(seconds.coerceIn(0.0, duration), duration); positions[id] = position
        writes.trySend(Write(server, "/api/profile/positions/$id", JSONObject().put("seconds", position.seconds).put("duration", duration).toString()))
    }
    private fun subscribe() {
        if (events?.isActive == true) return
        events = viewModelScope.launch(Dispatchers.IO) {
            while (isActive) {
                try {
                    val call = eventsHttp.newCall(Request.Builder().url(url("/api/profile/events")).build()); eventsCall = call
                    call.execute().use { response ->
                        if (!response.isSuccessful) throw IOException("Events unavailable")
                        val source = response.body!!.source()
                        while (isActive) {
                            val line = source.readUtf8Line() ?: break
                            if (!line.startsWith("data: ")) continue
                            val event = JSONObject(line.drop(6))
                            withContext(Dispatchers.Main) {
                                when (event.optString("type")) {
                                    "snapshot" -> { snapshot(event); live = true }
                                    "marks" -> { marks = marks + (event.getString("id") to Marks.parse(event.getJSONObject("value"))) }
                                    "positions" -> { val p = event.getJSONObject("value"); positions[event.getString("id")] = Position(p.getDouble("seconds"), p.getDouble("duration")) }
                                    "artistMarks" -> { artistMarks = artistMarks + (event.getString("id") to event.optBoolean("value")) }
                                    "playlists" -> {
                                        val id = event.getString("id")
                                        if (event.isNull("value")) {
                                            playlists = playlists - id
                                            if (playlistID == id) playlistID = ""
                                        } else {
                                            playlists = playlists + (id to Playlist.parse(id, event.getJSONObject("value")))
                                        }
                                    }
                                }
                            }
                        }
                    }
                } catch (e: Exception) { if (!isActive) return@launch }
                withContext(Dispatchers.Main) { live = false; syncPaused = true }
                delay(5000)
            }
        }
    }
    fun disconnect() { live = false; eventsCall?.cancel(); eventsCall = null; events?.cancel(); events = null }
    fun choose(value: SavedList) { picking = false; list = value; playlistID = ""; folder = ""; subfolder = ""; artist = ""; studio = ""; category = emptySet(); duration = DurationFilter.ANY; onlySubtitled = false; onlySeries = false; search = ""; sort = Sort.NAME; sortReversed = false; artistsVisible = false }
    fun choosePlaylist(id: String) { picking = false; list = SavedList.ALL; playlistID = id; folder = ""; subfolder = ""; artist = ""; studio = ""; category = emptySet(); duration = DurationFilter.ANY; onlySubtitled = false; onlySeries = false; search = ""; sort = Sort.NAME; sortReversed = false; artistsVisible = false }
    fun chooseArtist(value: String) {
        if (folder.isEmpty()) choose(SavedList.ALL)
        picking = false; artistsVisible = false; subfolder = ""; search = ""; category = emptySet(); studio = ""; artist = value; lastArtist = value
    }
    fun backToArtists() { picking = false; artist = ""; artistsVisible = true }
    val listFiltered get() = folder.isNotEmpty() && list != SavedList.ALL
    val clearLabel: String? get() {
        val filtered = category.isNotEmpty() || subfolder.isNotEmpty() || studio.isNotEmpty() || duration != DurationFilter.ANY || onlySubtitled || onlySeries || listFiltered
        return if (search.isNotEmpty()) (if (filtered) "Clear Filters" else "Clear Search") else if (filtered) "Clear Filters" else null
    }
    val emptyTitle: String get() = when {
        clearLabel != null -> "No matching films"
        playlistID.isNotEmpty() -> "No films in this playlist yet"
        artist.isNotEmpty() && list == SavedList.ALL -> "No films by $artist"
        else -> when (list) {
            SavedList.ALL -> if (folder.isEmpty()) "No films yet" else "No films in $folder"
            SavedList.CONTINUING -> "No films in progress"
            SavedList.FAVORITE -> "No favorites yet"
            SavedList.LATER -> "No films in Watch Later"
            SavedList.UNWATCHED -> "No unwatched films"
            SavedList.WATCHED -> "No watched films yet"
        }
    }
    fun clearFilters() { search = ""; category = emptySet(); subfolder = ""; studio = ""; duration = DurationFilter.ANY; onlySubtitled = false; onlySeries = false; if (listFiltered) list = SavedList.ALL }
    fun chooseCategory(value: String) { selected = null; picking = false; artistsVisible = false; category = setOf(value.lowercase()); search = ""; subfolder = ""; artist = "" }
    fun showFolder(movie: Movie) {
        selected = null; picking = false; artistsVisible = false
        val home = folderHome(movie)
        folder = movie.topFolder; subfolder = if (home == movie.topFolder) "" else home
        artist = ""; search = ""; category = emptySet(); studio = ""
    }
    fun folderHome(movie: Movie) = folderHome(movie.folder, movie.topFolder, movies)
    fun chooseCast(value: String) { selected = null; chooseArtist(value) }
    fun chooseStudio(value: String) { selected = null; picking = false; artistsVisible = false; studio = value; search = ""; category = emptySet(); subfolder = ""; artist = "" }
    fun chooseFolder(value: String) { picking = false; playlistID = ""; folder = value; subfolder = ""; artist = ""; studio = ""; category = emptySet(); duration = DurationFilter.ANY; onlySubtitled = false; onlySeries = false; artistsVisible = false }
    override fun onCleared() { disconnect(); writes.close() }
}

private val folderPalette = floatArrayOf(331f, 212f, 266f, 14f, 349f, 40f, 191f, 292f, 162f, 176f)

fun folderMonogram(name: String): String {
    val words = name.trim().split(Regex("[\\s\\-_]+")).filter { it.isNotEmpty() }
    if (words.size >= 2) return (words[0].take(1) + words[1].take(1)).uppercase()
    val trimmed = name.trim()
    if (trimmed.length >= 2) {
        val secondUpper = trimmed.drop(1).firstOrNull { it.isUpperCase() }
        if (secondUpper != null) return (trimmed[0].toString() + secondUpper).uppercase()
        return trimmed.take(2).uppercase()
    }
    return trimmed.uppercase()
}

private fun buildFolderPreviews(movies: List<Movie>, artistPhotos: Map<String, String>): Map<String, FolderPreview> =
    movies.groupBy { it.topFolder }.mapValues { (folder, items) ->
        val artists = items.flatMap { it.artists }.distinct()
        val key = folder.lowercase()
        val hash = key.fold(0) { acc, c -> (acc * 31 + c.code) and 0x7fffffff }
        val muted = key == "other" || key == "misc" || key == "uncategorized"
        FolderPreview(folderMonogram(folder), folderPalette[hash % folderPalette.size], muted, artists.size == 1)
    }

@Composable
fun rememberLibraryResults(model: LibraryModel): LibraryResults {
    val movies = model.movies; val marks = model.marks; val playlists = model.playlists
    val allSeries = remember(movies) { seriesIDs(movies) }
    val query = FilmQuery(
        model.folder, model.subfolder, model.search, model.artist, model.category, model.list, model.sort,
        model.studio, model.matchAllCategories, model.duration, model.onlySubtitled, model.onlySeries, model.sortReversed, model.shuffleSeed,
        model.playlistID
    )
    val positions = if (model.list == SavedList.CONTINUING) model.positions.toMap() else emptyMap()
    val results by produceState(LibraryResults(), movies, marks, playlists, query, positions) {
        delay(120)
        value = withContext(Dispatchers.Default) {
            val catScope = query.apply(movies, marks, positions, includeCategories = false, seriesIDs = allSeries, playlists = playlists)
            val films = catScope.filter(query::matchesCategories)
            val studioScope = if (query.studio.isEmpty()) films else query.apply(movies, marks, positions, includeStudio = false, seriesIDs = allSeries, playlists = playlists)
            val artistScope = if (query.artist.isEmpty()) films else query.apply(movies, marks, positions, includeArtist = false, seriesIDs = allSeries, playlists = playlists)
            val folders = if (query.subfolder.isEmpty()) films else query.copy(subfolder = "").apply(movies, marks, positions, seriesIDs = allSeries, playlists = playlists)
            val subCount = if (query.onlySubtitled) movies.count { (query.folder.isEmpty() || it.topFolder == query.folder) && it.english } else films.count { it.english }
            val serCount = if (query.onlySeries) movies.count { (query.folder.isEmpty() || it.topFolder == query.folder) && it.id in allSeries } else films.count { it.id in allSeries }
            LibraryResults(films, categoryOptions(catScope), query, folderScope = folders, studios = studioOptions(studioScope), scopeArtists = artistOptions(artistScope), subtitledCount = subCount, seriesCount = serCount)
        }
    }
    return results.copy(ready = results.query == query)
}
