package local.kego.betterwatch

import android.app.Application
import android.content.Context
import android.text.format.Formatter
import androidx.compose.runtime.*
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

fun JSONArray.strings(): List<String> = (0 until length()).map { getString(it) }
private fun JSONObject.text(key: String) = if (isNull(key)) "" else optString(key)
data class Movie(val id: String, val title: String, val folder: String, val topFolder: String,
    val duration: Double, val size: Double, val modified: Double, val release: String,
    val height: Int, val description: String, val thumbnail: String,
    val categories: List<String>, val artists: List<String>, val english: Boolean, val relativePath: String = "$folder/$title", val studio: String = "", val nextPart: String = "") {
    val displayTitle = title.replace(Regex("\\s*\\[HD]\\s*$"), "")
    fun byline(excluding: String = "") = listOf(artists.filter { it != excluding }.joinToString(", "), release.take(4)).filter { it.isNotEmpty() }.joinToString(", ")
    val facts get() = listOf(release.take(4), if (duration > 0) "${(duration / 60).toInt().coerceAtLeast(1)}m" else "", if (height > 0) "${height}p" else "").filter { it.isNotEmpty() }.joinToString(", ")
    companion object {
        fun parse(j: JSONObject) = Movie(j.getString("id"), j.getString("title"), j.optString("folder"), j.optString("topFolder"),
            j.optDouble("duration", 0.0), j.optDouble("size", 0.0), j.optDouble("modified", 0.0), j.text("releaseDate"), j.optInt("height"), j.text("description"), j.text("thumbnail"),
            j.optJSONArray("categories")?.strings() ?: emptyList(), j.optJSONArray("artists")?.strings() ?: emptyList(), j.optBoolean("hasEnglishSub"), j.optString("relativePath", "${j.optString("folder")}/${j.getString("title")}"), j.text("studio"), j.text("nextPart"))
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
enum class Sort(val label: String) { NAME("Name"), FOLDER("Folder"), DURATION("Duration"), SIZE("Size"), MODIFIED("Newest"), RELEASE_NEW("Newest release"), RELEASE_OLD("Oldest release") }

data class DriveStorage(val free: Long, val total: Long) {
    val used get() = if (total > 0) ((total - free).toFloat() / total).coerceIn(0f, 1f) else 0f
    fun label(context: Context) = "${Formatter.formatFileSize(context, free)} free of ${Formatter.formatFileSize(context, total)}"
}

class LibraryModel(application: Application) : AndroidViewModel(application) {
    private val preferences = application.getSharedPreferences("library", 0)
    var server by mutableStateOf(preferences.getString("server", null) ?: "http://100.84.91.81:3300"); private set
    val http = OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).readTimeout(90, TimeUnit.SECONDS).build()
    private val eventsHttp = http.newBuilder().readTimeout(0, TimeUnit.SECONDS).build()
    var movies by mutableStateOf(emptyList<Movie>()); private set
    var marks by mutableStateOf<Map<String, Marks>>(emptyMap()); private set
    // Only Continue Watching and open details read this state, keeping other grids idle.
    val positions = mutableStateMapOf<String, Position>()
    var directories by mutableStateOf(emptyList<String>()); private set
    var folderTitles by mutableStateOf(emptyMap<String, String>()); private set
    var artistPhotos by mutableStateOf(emptyMap<String, String>()); private set
    var storage by mutableStateOf<DriveStorage?>(null); private set
    private var artistCache: Triple<List<Movie>, String, ArtistIndex>? = null
    val artists: ArtistIndex get() = artistCache?.takeIf { it.first === movies && it.second == folder }?.third
        ?: ArtistIndex(if (folder.isEmpty()) movies else movies.filter { it.topFolder == folder }).also { artistCache = Triple(movies, folder, it) }
    var loading by mutableStateOf(false); private set
    var live by mutableStateOf(false); private set
    var syncPaused by mutableStateOf(false); private set
    var error by mutableStateOf<String?>(null)
    var list by mutableStateOf(SavedList.ALL)
    var folder by mutableStateOf("")
    var subfolder by mutableStateOf("")
    var search by mutableStateOf("")
    var category by mutableStateOf<Set<String>>(emptySet())
    var sort by mutableStateOf(Sort.NAME)
    var artist by mutableStateOf("")
    var artistSearch by mutableStateOf("")
    var artistsVisible by mutableStateOf(false)
    var lastArtist by mutableStateOf(""); private set
    var selected by mutableStateOf<Movie?>(null)
    var picking by mutableStateOf(false); private set
    var playing by mutableStateOf<Movie?>(null)
    private var events: Job? = null
    private var eventsCall: Call? = null
    private data class Write(val base: String, val path: String, val body: JSONObject?, val completion: CompletableDeferred<Unit>? = null)
    private val writes = Channel<Write>(Channel.UNLIMITED)
    init {
        viewModelScope.launch {
            for (write in writes) {
                try { if (write.body != null) request(write.path, write.body, write.base) }
                catch (e: Exception) { if (e is CancellationException) throw e; syncPaused = true }
                finally { write.completion?.complete(Unit) }
            }
        }
    }
    fun url(path: String) = server.trimEnd('/') + "/" + path.trimStart('/')
    suspend fun request(path: String, body: JSONObject? = null, base: String = server): JSONObject = withContext(Dispatchers.IO) {
        val request = Request.Builder().url(base.trimEnd('/') + "/" + path.trimStart('/')).apply {
            if (body != null) post(body.toString().toRequestBody("application/json".toMediaType()))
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
        movies = emptyList(); marks = emptyMap(); storage = null; positions.clear(); connect()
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
        syncPaused = false
    }
    suspend fun flush() { val done = CompletableDeferred<Unit>(); writes.send(Write(server, "", null, done)); done.await() }
    suspend fun refreshProfile() { flush(); snapshot(request("/api/profile")) }
    suspend fun prepareForPlayback() { if (!live) refreshProfile() }
    fun position(id: String) = positions[id]?.resume ?: 0.0
    fun open(movie: Movie) { picking = false; selected = movie }
    fun nextPart(movie: Movie) = movie.nextPart.takeIf { it.isNotEmpty() }?.let { id -> movies.firstOrNull { it.id == id } }
    fun pick(movies: List<Movie>) {
        val movie = pickMovie(movies, marks, if (picking) selected?.id else null) ?: return
        picking = true; selected = movie
    }
    fun toggle(movie: Movie, field: String) {
        val next = (marks[movie.id] ?: Marks()).toggled(field)
        marks = marks + (movie.id to next)
        writes.trySend(Write(server, "/api/profile/marks/${movie.id}", JSONObject().put(field, next.get(field))))
    }
    fun save(id: String, seconds: Double, duration: Double) {
        if (!seconds.isFinite() || !duration.isFinite() || duration <= 0) return
        val position = Position(seconds.coerceIn(0.0, duration), duration); positions[id] = position
        writes.trySend(Write(server, "/api/profile/positions/$id", JSONObject().put("seconds", position.seconds).put("duration", duration)))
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
    fun choose(value: SavedList) { picking = false; list = value; folder = ""; subfolder = ""; artist = ""; category = emptySet(); search = ""; sort = Sort.NAME; artistsVisible = false }
    fun chooseArtist(value: String) {
        if (folder.isEmpty()) choose(SavedList.ALL)
        picking = false; artistsVisible = false; subfolder = ""; search = ""; category = emptySet(); artist = value; lastArtist = value
    }
    fun backToArtists() { picking = false; artist = ""; artistsVisible = true }
    val listFiltered get() = folder.isNotEmpty() && list != SavedList.ALL
    val clearLabel: String? get() {
        val filtered = category.isNotEmpty() || subfolder.isNotEmpty() || listFiltered
        return if (search.isNotEmpty()) (if (filtered) "Clear Filters" else "Clear Search") else if (filtered) "Clear Filters" else null
    }
    val emptyTitle: String get() = when {
        clearLabel != null -> "No matching films"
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
    fun clearFilters() { search = ""; category = emptySet(); subfolder = ""; if (listFiltered) list = SavedList.ALL }
    fun chooseCategory(value: String) { selected = null; picking = false; artistsVisible = false; category = setOf(value.lowercase()); search = ""; subfolder = ""; artist = "" }
    fun showFolder(movie: Movie) {
        selected = null; picking = false; artistsVisible = false
        val home = folderHome(movie)
        folder = movie.topFolder; subfolder = if (home == movie.topFolder) "" else home
        artist = ""; search = ""; category = emptySet()
    }
    fun folderHome(movie: Movie) = folderHome(movie.folder, movie.topFolder, movies)
    fun chooseCast(value: String) { selected = null; chooseArtist(value) }
    fun chooseStudio(value: String) { selected = null; picking = false; artistsVisible = false; search = value; category = emptySet(); subfolder = ""; artist = "" }
    fun chooseFolder(value: String) { picking = false; folder = value; subfolder = ""; artist = ""; category = emptySet(); artistsVisible = false }
    override fun onCleared() { disconnect(); writes.close() }
}

// Phone and TV use the same filtering rules; large libraries stay off the UI thread.
@Composable
fun rememberLibraryResults(model: LibraryModel): LibraryResults {
    val movies = model.movies; val marks = model.marks
    val query = FilmQuery(model.folder, model.subfolder, model.search, model.artist, model.category, model.list, model.sort)
    val positions = if (model.list == SavedList.CONTINUING) model.positions.toMap() else emptyMap()
    val results by produceState(LibraryResults(), movies, marks, query, positions) {
        delay(120)
        value = withContext(Dispatchers.Default) {
            val scope = query.copy(categories = emptySet()).apply(movies, marks, positions)
            val films = scope.filter(query::matchesCategories)
            LibraryResults(films, categoryOptions(scope), query, folderScope = if (query.subfolder.isEmpty()) films else query.copy(subfolder = "").apply(movies, marks, positions))
        }
    }
    return results.copy(ready = results.query == query)
}
