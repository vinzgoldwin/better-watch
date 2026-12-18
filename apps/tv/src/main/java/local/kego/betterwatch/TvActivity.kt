package local.kego.betterwatch

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.*
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.ui.PlayerView
import coil.compose.AsyncImage
import coil.request.ImageRequest
import kotlinx.coroutines.*

private val TvBackground = Ink
private val TvSurface = Raised
private val TvSecondary = Color(0xFFB6B6BC)

class TvActivity : ComponentActivity() {
    private val model: LibraryModel by viewModels()
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.getInsetsController(window, window.decorView).hide(WindowInsetsCompat.Type.systemBars())
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = Accent, onPrimary = Color.Black, background = TvBackground, surface = TvSurface)) {
                CompositionLocalProvider(LocalContentColor provides Color.White) { TvApp(model) }
            }
        }
    }
    override fun onStart() { super.onStart(); model.connect() }
    override fun onStop() { model.disconnect(); super.onStop() }
}

/** One focus treatment for every remote action, including marks and dialog rows. */
@Composable
internal fun TvAction(label: String, onClick: () -> Unit, modifier: Modifier = Modifier,
    selected: Boolean = false, icon: ImageVector? = null, enabled: Boolean = true, trailing: String? = null) {
    var focused by remember { mutableStateOf(false) }
    Row(modifier.onFocusChanged { focused = it.isFocused }
        .background(if (focused) Color(0xFF3D3232) else Color.Transparent)
        .border(2.dp, if (focused) Accent else Color.Transparent)
        .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
        .semantics { this.selected = selected }
        .padding(horizontal = 12.dp, vertical = 11.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        icon?.let { Icon(it, null, Modifier.size(22.dp), tint = if (focused || selected) Accent else Color.White) }
        Text((if (selected) "✓ " else "") + label, if (trailing != null) Modifier.weight(1f) else Modifier, color = if (!enabled) TvSecondary else if (focused || selected) Accent else Color.White,
            fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        trailing?.let { Text(it, color = TvSecondary, fontSize = 14.sp) }
    }
}

@Composable
internal fun TvApp(model: LibraryModel) {
    var settings by remember { mutableStateOf(false) }
    var focusedMovie by remember { mutableStateOf<String?>(null) }
    val grid = rememberLazyGridState()
    val sidebar = remember { FocusRequester() }
    val results = rememberLibraryResults(model)
    val films = results.movies
    Box(Modifier.fillMaxSize().background(TvBackground).testTag("tv-app")) {
        when {
            model.playing != null -> TvPlayer(model, model.playing!!) { model.playing = null }
            model.selected != null -> TvDetails(model, model.selected!!, if (results.ready) films else emptyList(), { model.selected = null }) { fromStart ->
                val movie = model.selected!!
                if (fromStart) model.save(movie.id, 0.0, movie.duration)
                model.selected = null; model.playing = movie
            }
            else -> TvLibrary(model, films, results, grid, sidebar, focusedMovie, { focusedMovie = it }, { settings = true })
        }
    }
    if (settings) TvServerSettings(model) { settings = false }
    model.error?.let { error ->
        TvDialog("Connection", { model.error = null }) {
            Text(error, fontSize = 18.sp)
            val retry = remember { FocusRequester() }
            TvAction("Reconnect", { model.error = null; model.connect() }, Modifier.focusRequester(retry).testTag("tv-reconnect"))
            TvAction("Server", { model.error = null; settings = true })
            TvAction("Close", { model.error = null })
            LaunchedEffect(Unit) { retry.requestFocus() }
        }
    }
}

@Composable
private fun TvStorageMeter(storage: DriveStorage, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    Column(modifier.fillMaxWidth().semantics(mergeDescendants = true) {}) {
        Text(storage.label(context), color = TvSecondary, fontSize = 12.sp)
        Box(Modifier.padding(top = 7.dp).fillMaxWidth().height(4.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.1f))) {
            Box(Modifier.fillMaxWidth(storage.used).fillMaxHeight().clip(CircleShape).background(Color.White.copy(alpha = 0.45f)))
        }
    }
}

@Composable
private fun TvLibrary(model: LibraryModel, films: List<Movie>, results: LibraryResults, grid: LazyGridState, sidebar: FocusRequester,
    focusedId: String?, rememberFocus: (String) -> Unit, settings: () -> Unit) {
    val ready = results.ready; val categories = results.categories; val folderScope = results.folderScope
    val focusFilm = remember { FocusRequester() }
    val searchFocus = remember { FocusRequester() }
    val pickFocus = remember { FocusRequester() }
    val artistFocus = remember { FocusRequester() }
    val firstArtistFocus = remember { FocusRequester() }
    val artistGrid = rememberLazyGridState()
    val canPick = ready && films.any { model.marks[it.id]?.watched != true }
    var sideFocused by remember { mutableStateOf(false) }
    var panel by remember { mutableStateOf<String?>(null) }
    var focusGeneration by remember { mutableIntStateOf(0) }
    var folderQuery by remember { mutableStateOf("") }
    var tvArtistFilter by remember { mutableStateOf(ArtistFilter.ALL) }
    val sideList = rememberLazyListState()
    val scope = rememberCoroutineScope()
    fun focusSidebar() {
        scope.launch {
            sideList.scrollToItem(0)
            withFrameNanos { }
            sidebar.requestFocus()
        }
    }
    val visibleArtists = model.artists.visible(model.artistSearch, tvArtistFilter, model.artistSort, model.artistMarks)
    val folders = remember(model.movies) { model.movies.map { it.topFolder }.distinct().sorted() }
    val chosen = films.firstOrNull { it.id == focusedId } ?: films.firstOrNull()
    LaunchedEffect(films, focusGeneration) {
        if (model.picking && canPick && !model.artistsVisible) { pickFocus.requestFocus(); return@LaunchedEffect }
        if (model.artistsVisible) {
            val index = visibleArtists.indexOf(model.lastArtist)
            if (index < 0) { searchFocus.requestFocus(); return@LaunchedEffect }
            withFrameNanos { }
            if (artistGrid.layoutInfo.visibleItemsInfo.none { it.index == index }) { artistGrid.scrollToItem(index); withFrameNanos { } }
            artistFocus.requestFocus(); return@LaunchedEffect
        }
        if (films.isEmpty()) { searchFocus.requestFocus(); return@LaunchedEffect }
        val index = films.indexOfFirst { it.id == focusedId }.coerceAtLeast(0)
        withFrameNanos { }
        if (grid.layoutInfo.visibleItemsInfo.none { it.key == films[index].id }) {
            grid.scrollToItem(index)
            withFrameNanos { }
        }
        focusFilm.requestFocus()
    }
    fun backToArtists() { model.backToArtists(); focusGeneration++ }
    BackHandler(!sideFocused) { if (!model.artistsVisible && model.artist.isNotEmpty()) backToArtists() else focusSidebar() }
    Row(Modifier.fillMaxSize().padding(horizontal = 24.dp, vertical = 20.dp)) {
        Column(Modifier.width(164.dp).fillMaxHeight().background(TvSurface)
            .onFocusChanged { sideFocused = it.hasFocus }.padding(8.dp)) {
            Row(Modifier.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Image(painterResource(R.drawable.ic_launcher), null, Modifier.size(32.dp))
                Text("Better Watch", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            }
            LazyColumn(Modifier.weight(1f), state = sideList, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            items(SavedList.entries) { list ->
                TvAction(list.label, { model.choose(list); focusGeneration++ }, Modifier.fillMaxWidth()
                    .then(if (list == SavedList.ALL) Modifier.focusRequester(sidebar) else Modifier)
                    .focusProperties { right = if (films.isEmpty() || model.artistsVisible) searchFocus else focusFilm }
                    .testTag("tv-nav-${list.name}"), selected = model.list == list && model.playlistID.isEmpty() && model.folder.isEmpty() && !model.artistsVisible)
            }
            item { TvAction("Artists", { model.artistsVisible = true; focusGeneration++ }, Modifier.fillMaxWidth(), selected = model.artistsVisible) }
            val playlists = model.sortedPlaylists
            if (playlists.isNotEmpty()) {
                item { Text("Playlists", Modifier.padding(start = 12.dp, top = 20.dp, bottom = 6.dp), color = TvSecondary, fontSize = 14.sp) }
                items(playlists, key = { "pl:${it.id}" }) { playlist ->
                    TvAction(playlist.name, { model.choosePlaylist(playlist.id); focusGeneration++ }, Modifier.fillMaxWidth(), selected = model.playlistID == playlist.id && !model.artistsVisible, trailing = model.playlistCount(playlist.id).takeIf { it > 0 }?.toString())
                }
            }
            item { Text("Folders", Modifier.padding(start = 12.dp, top = 20.dp, bottom = 6.dp), color = TvSecondary, fontSize = 14.sp) }
            items(folders, key = { "folder:$it" }) { folder ->
                TvAction(folder.ifBlank { "Library root" }, { model.chooseFolder(folder); focusGeneration++ }, Modifier.fillMaxWidth(), selected = model.folder == folder && folder.isNotEmpty())
            }
            }
            model.storage?.let { TvStorageMeter(it, Modifier.padding(horizontal = 12.dp).padding(top = 12.dp)) }
            TvAction("Server", settings, Modifier.padding(top = 8.dp).fillMaxWidth().testTag("tv-server"))
        }
        Column(Modifier.weight(1f).fillMaxHeight().padding(start = 26.dp)) {
            Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (model.artistsVisible) (if (model.folder.isEmpty()) "Artists" else "Artists in ${model.folder}") else if (model.playlistID.isNotEmpty()) (model.playlists[model.playlistID]?.name ?: "Playlist") else if (model.artist.isEmpty()) model.folder.ifEmpty { model.list.label } else if (model.folder.isEmpty()) model.artist else "${model.artist} in ${model.folder}",
                    Modifier.weight(1f), fontSize = 28.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(if (model.artistsVisible) "${visibleArtists.size} artists" else "${films.size} films", color = TvSecondary, fontSize = 14.sp)
                if (!model.artistsVisible && model.artist.isNotEmpty()) {
                    val fav = model.artistMarks[model.artist] == true
                    TvAction(if (fav) "Favorited" else "Favorite", { model.toggleArtistFavorite(model.artist) }, Modifier.padding(start = 12.dp), selected = fav, icon = Icons.Outlined.FavoriteBorder)
                }
                if (!model.artistsVisible) TvAction("Pick for me", { model.pick(films) }, Modifier.padding(start = 16.dp).focusRequester(pickFocus).testTag("tv-pick"), icon = Icons.Outlined.Shuffle, enabled = canPick)
            }
            Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (!model.artistsVisible && model.artist.isNotEmpty()) TvAction("Artists", ::backToArtists, Modifier.testTag("tv-back-to-artists"), icon = Icons.Outlined.ArrowBack)
                TvAction((if (model.artistsVisible) model.artistSearch else model.search).ifBlank { if (model.artistsVisible) "Search artists" else "Search films" }, { panel = "search" },
                    Modifier.weight(1f).focusRequester(searchFocus).then(if (model.artistsVisible && visibleArtists.isNotEmpty()) Modifier.focusProperties { down = firstArtistFocus } else Modifier).testTag("tv-search"), icon = Icons.Outlined.Search)
                if (model.artistsVisible) {
                    TvAction(tvArtistFilter.label, { panel = "artistFilter" })
                    TvAction(model.artistSort.label, { panel = "artistSort" })
                } else {
                    TvAction(categoryLabel(model.category, categories), { panel = "categories" }, Modifier.testTag("tv-categories"))
                    TvAction(model.sort.label, { panel = "sort" }, Modifier.testTag("tv-sort"))
                    val extra = (if (model.duration != DurationFilter.ANY) 1 else 0) + (if (model.onlySubtitled) 1 else 0) + (if (model.onlySeries) 1 else 0) + (if (model.studio.isNotEmpty()) 1 else 0)
                    TvAction(if (extra > 0) "Filters ($extra)" else "Filters", { panel = "filters" }, Modifier.testTag("tv-filters"), selected = extra > 0)
                    if (model.folder.isNotEmpty()) TvAction(if (model.subfolder.isEmpty()) "Subfolders" else folderLeaf(model.subfolder, model.folderTitles), { panel = "folders" }, Modifier.widthIn(max = 260.dp).testTag("tv-subfolders"))
                    if (model.artist.isNotEmpty()) TvAction("Clear ${model.artist}", { model.artist = ""; focusGeneration++ }, Modifier.testTag("tv-clear-artist"), icon = Icons.Outlined.Close)
                }
            }
            if (model.artistsVisible) {
                LazyVerticalGrid(GridCells.Fixed(6), state = artistGrid, modifier = Modifier.weight(1f).testTag("tv-artists"),
                    contentPadding = PaddingValues(5.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                    itemsIndexed(visibleArtists, key = { _, name -> name }) { index, name ->
                        var focused by remember { mutableStateOf(false) }
                        val films = model.artists.counts[name] ?: 0
                        val fav = model.artistMarks[name] == true
                        Column(Modifier
                            .then(if (index == 0) Modifier.focusRequester(firstArtistFocus) else Modifier)
                            .then(if (name == model.lastArtist) Modifier.focusRequester(artistFocus) else Modifier)
                            .onPreviewKeyEvent { if (index % 6 == 0 && it.key == Key.DirectionLeft && it.type == KeyEventType.KeyDown) { focusSidebar(); true } else false }
                            .onFocusChanged { focused = it.isFocused }
                            .border(2.dp, if (focused) Accent else Color.Transparent)
                            .clickable(role = Role.Button) { model.chooseArtist(name); focusGeneration++ }
                            .padding(4.dp).testTag("tv-artist-$index")) {
                            ArtistPortrait(model, name, Modifier.fillMaxWidth().aspectRatio(1f))
                            Text((if (fav) "♥ " else "") + name, Modifier.padding(top = 8.dp), color = if (focused) Accent else Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(if (films == 1) "1 film" else "$films films", Modifier.padding(top = 2.dp), color = TvSecondary, fontSize = 12.sp)
                        }
                    }
                }
            } else if (films.isEmpty()) {
                Text(if (model.loading) "Connecting…" else model.emptyTitle, Modifier.weight(1f).padding(top = 24.dp), color = TvSecondary, fontSize = 18.sp)
            } else {
                LazyVerticalGrid(GridCells.Fixed(4), state = grid, modifier = Modifier.weight(1f).testTag("tv-grid"),
                    contentPadding = PaddingValues(5.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
                    itemsIndexed(films, key = { _, movie -> movie.id }) { index, movie ->
                        var focused by remember { mutableStateOf(false) }
                        Column(Modifier.then(if (movie.id == chosen?.id) Modifier.focusRequester(focusFilm) else Modifier)
                            .onPreviewKeyEvent {
                                if (index % 4 == 0 && it.key == Key.DirectionLeft && it.type == KeyEventType.KeyDown) { focusSidebar(); true } else false
                            }
                            .onFocusChanged { focused = it.isFocused; if (it.isFocused) rememberFocus(movie.id) }
                            .border(2.dp, if (focused) Accent else Color.Transparent)
                            .clickable(role = Role.Button) { rememberFocus(movie.id); model.open(movie) }
                            .padding(4.dp).testTag("tv-movie-${movie.id}")) {
                            val progress = if (model.list == SavedList.CONTINUING) model.positions[movie.id] else null
                            Box {
                                TvCover(model, movie, Modifier.fillMaxWidth().aspectRatio(16f / 9))
                                if (progress != null) FilmProgress(progress, Modifier.align(Alignment.BottomCenter))
                            }
                            Text(movie.displayTitle, Modifier.padding(top = 8.dp), color = if (focused) Accent else Color.White,
                                fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(progress?.remaining ?: movie.byline().ifEmpty { movie.facts }, Modifier.padding(top = 3.dp), color = TvSecondary, fontSize = 12.sp, maxLines = 1)
                        }
                    }
                }
                chosen?.let { movie ->
                    HorizontalDivider(Modifier.padding(top = 12.dp, bottom = 10.dp), color = Color(0xFF414145))
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(movie.displayTitle, Modifier.weight(1f), fontSize = 20.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(movie.facts, fontSize = 14.sp, color = TvSecondary)
                    }
                    Text(movie.description.ifBlank { (movie.artists + movie.categories).joinToString(", ") }, Modifier.padding(top = 6.dp), fontSize = 14.sp, color = TvSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("OK  Details     Back  ${if (model.artist.isEmpty()) "Collections" else "Artists"}", Modifier.padding(top = 10.dp), fontSize = 12.sp, color = TvSecondary)
                }
            }
        }
    }
    when (panel) {
        "search" -> TvInput(if (model.artistsVisible) "Search artists" else "Search films", if (model.artistsVisible) model.artistSearch else model.search, "Search", { panel = null }) { if (model.artistsVisible) model.artistSearch = it else model.search = it; panel = null; focusGeneration++ }
        "sort" -> TvChoices("Sort", Sort.entries.filter { films.any { m -> m.release.isNotEmpty() } || it !in listOf(Sort.RELEASE_NEW, Sort.RELEASE_OLD) || it == model.sort }.map { it.name to it.label } + (if (model.sort.reversible) listOf("__reverse" to "Reverse order") else emptyList()), setOf(model.sort.name), { panel = null }) {
            if (it == "__reverse") { model.toggleSortDirection(); panel = null; focusGeneration++ }
            else {
                val chosenSort = Sort.valueOf(it)
                if (chosenSort == Sort.SHUFFLE) model.shuffleGrid() else { model.sort = chosenSort; model.sortReversed = false }
                panel = null; focusGeneration++
            }
        }
        "categories" -> TvChoices("Categories", listOf("" to "All categories") + categories.map { it.key to it.name }, model.category.ifEmpty { setOf("") }, { panel = null }, counts = categories.associate { it.key to it.count }) {
            if (it.isEmpty()) model.category = emptySet() else model.toggleCategory(it)
        }
        "filters" -> TvChoices(
            "Filters",
            listOf("__cc" to "English Subtitles (CC)", "__series" to "Part of a Series", "__matchAll" to "Match All Categories") +
                DurationFilter.entries.map { "dur:${it.name}" to it.label } +
                (if (results.studios.size > 1 || model.studio.isNotEmpty()) listOf("__studio" to (if (model.studio.isEmpty()) "Studio" else "Studio: ${model.studio}")) else emptyList()),
            buildSet {
                if (model.onlySubtitled) add("__cc")
                if (model.onlySeries) add("__series")
                if (model.matchAllCategories) add("__matchAll")
                add("dur:${model.duration.name}")
                if (model.studio.isNotEmpty()) add("__studio")
            },
            { panel = null },
            counts = mapOf("__cc" to results.subtitledCount, "__series" to results.seriesCount)
        ) { value ->
            when {
                value == "__cc" -> model.onlySubtitled = !model.onlySubtitled
                value == "__series" -> model.onlySeries = !model.onlySeries
                value == "__matchAll" -> model.matchAllCategories = !model.matchAllCategories
                value == "__studio" -> panel = "studios"
                value.startsWith("dur:") -> model.duration = DurationFilter.valueOf(value.removePrefix("dur:"))
            }
        }
        "studios" -> TvChoices("Studio", listOf("" to "All studios") + results.studios.map { it.name to it.name }, setOf(model.studio), { panel = "filters" }, counts = results.studios.associate { it.name to it.count }) {
            model.studio = it; panel = null; focusGeneration++
        }
        "artistFilter" -> TvChoices("Show Artists", ArtistFilter.entries.map { it.name to it.label }, setOf(tvArtistFilter.name), { panel = null }) {
            tvArtistFilter = ArtistFilter.valueOf(it); panel = null; focusGeneration++
        }
        "artistSort" -> TvChoices("Sort Artists", ArtistSort.entries.map { it.name to it.label }, setOf(model.artistSort.name), { panel = null }) {
            model.artistSort = ArtistSort.valueOf(it); panel = null; focusGeneration++
        }
        "folders" -> key(model.subfolder) {
            val current = model.subfolder
            val level = remember(folderScope, model.folder, current) { folderLevel(current, model.folder, folderScope) }
            val options = remember(folderScope, level, model.folder, model.folderTitles) { childFolders(level, model.folder, folderScope, model.folderTitles) }
            val up = (if (level != model.folder) listOf("__here" to "Show all in ${folderLeaf(level, model.folderTitles)}", "__up" to "Back to ${folderLeaf(parentFolder(level, model.folder).ifEmpty { model.folder }, model.folderTitles)}") else emptyList()) +
                listOf("" to "All subfolders")
            TvChoices("Subfolders", listOf("__find" to "Find a folder") + up + options.map { it.path to it.name }, setOf(if (current.isNotEmpty() && current == level) "__here" else current), { panel = null },
                counts = options.associate { it.path to it.count } + ("__here" to folderScope.count { it.folder == level || it.folder.startsWith("$level/") }), initial = if (current.isNotEmpty() && current == level) "__here" else current.takeIf { path -> options.any { it.path == path } } ?: options.firstOrNull()?.path) { value ->
                val option = options.firstOrNull { it.path == value }
                when (value) {
                    "__find" -> panel = "folderSearch"
                    "__here" -> { model.subfolder = level; panel = null; focusGeneration++ }
                    "" -> { model.subfolder = ""; panel = null; focusGeneration++ }
                    "__up" -> model.subfolder = parentFolder(level, model.folder)
                    else -> { model.subfolder = value; if (option?.nested != true) { panel = null; focusGeneration++ } }
                }
            }
        }
        "folderSearch" -> TvInput("Find a folder", folderQuery, "Search", { panel = "folders" }) { folderQuery = it; panel = "folderResults" }
        "folderResults" -> {
            val matches = remember(folderScope, model.folder, folderQuery, model.folderTitles) { matchingFolders(folderQuery, model.folder, folderScope, model.folderTitles) }
            TvChoices("Folders matching \"$folderQuery\"", matches.map { it.path to it.name }.ifEmpty { listOf("__find" to "Search again") }, setOf(model.subfolder), { panel = "folders" }, notice = if (matches.isEmpty()) "No matching folders" else null, counts = matches.associate { it.path to it.count }) { value ->
                if (value == "__find") panel = "folderSearch"
                else { model.subfolder = value; if (matches.firstOrNull { it.path == value }?.nested == true) panel = "folders" else { panel = null; focusGeneration++ } }
            }
        }
    }
}

@Composable
private fun TvCover(model: LibraryModel, movie: Movie, modifier: Modifier) {
    Box(modifier.background(TvSurface), contentAlignment = Alignment.Center) {
        Icon(Icons.Outlined.Movie, null, Modifier.size(36.dp), tint = TvSecondary)
        if (movie.thumbnail.isNotBlank()) AsyncImage(ImageRequest.Builder(LocalContext.current).data(model.url(movie.thumbnail)).crossfade(false).build(),
            null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    }
}

@Composable
private fun TvDetails(model: LibraryModel, movie: Movie, candidates: List<Movie>, close: () -> Unit, play: (Boolean) -> Unit) {
    val resume = remember { FocusRequester() }
    val seconds = model.position(movie.id)
    var inspectedIndex by remember(movie.id) { mutableStateOf<Int?>(null) }
    var playlistsOpen by remember { mutableStateOf(false) }
    val tiles by produceState(emptyList<androidx.compose.ui.graphics.ImageBitmap>(), movie.id) {
        value = runCatching { model.storyboardTiles(movie.id) }.getOrDefault(emptyList())
    }
    val seriesParts = remember(movie.id, model.movies) { model.seriesList(movie) }
    val relatedMovies = remember(movie.id, model.movies) { model.related(movie) }
    BackHandler(onBack = close)
    LaunchedEffect(movie.id) { resume.requestFocus() }
    Row(Modifier.fillMaxSize().padding(36.dp), horizontalArrangement = Arrangement.spacedBy(32.dp)) {
        Column(Modifier.weight(0.9f).verticalScroll(rememberScrollState())) {
            Box(Modifier.fillMaxWidth().aspectRatio(16f / 9).background(TvSurface)) {
                val inspected = inspectedIndex?.let { tiles.getOrNull(it) }
                if (inspected != null) Image(inspected, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                else TvCover(model, movie, Modifier.fillMaxSize())
            }
            if (tiles.isNotEmpty()) {
                LazyRow(Modifier.padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    itemsIndexed(tiles) { index, tile ->
                        var focused by remember { mutableStateOf(false) }
                        Column(Modifier.onFocusChanged { focused = it.isFocused; if (it.isFocused) inspectedIndex = index }
                            .border(2.dp, if (focused) Accent else Color.Transparent)
                            .clickable { inspectedIndex = if (inspectedIndex == index) null else index }
                            .padding(2.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                            Image(tile, null, Modifier.size(112.dp, 63.dp), contentScale = ContentScale.Crop)
                            Text(timestamp(SpriteSheet.seconds(movie.duration, index)), color = if (focused) Accent else TvSecondary, fontSize = 11.sp)
                        }
                    }
                }
            }
            Spacer(Modifier.height(14.dp))
            TvAction(if (seconds > 0) "Resume ${timestamp(seconds)}" else "Play", { play(false) },
                Modifier.fillMaxWidth().focusRequester(resume).onFocusChanged { if (it.isFocused) inspectedIndex = null }.testTag("tv-play"), icon = Icons.Outlined.PlayArrow)
            if (model.picking) {
                TvAction("Pick again", { model.pick(candidates) }, Modifier.fillMaxWidth().testTag("tv-pick-again"), icon = Icons.Outlined.Shuffle, enabled = candidates.any { model.marks[it.id]?.watched != true })
            }
            if (seconds > 0) TvAction("Play from start", { play(true) }, Modifier.fillMaxWidth().testTag("tv-play-start"))
            listOf("favorite" to "Favorite", "watchLater" to "Watch Later", "watched" to "Watched").forEach { (field, label) ->
                TvAction(label, { model.toggle(movie, field) }, Modifier.fillMaxWidth().testTag("tv-mark-$field"), selected = (model.marks[movie.id] ?: Marks()).get(field))
            }
            if (model.sortedPlaylists.isNotEmpty()) {
                val inCount = model.sortedPlaylists.count { movie.id in it.items }
                TvAction(if (inCount > 0) "Playlists ($inCount)" else "Playlists", { playlistsOpen = true }, Modifier.fillMaxWidth(), icon = Icons.Outlined.QueueMusic)
            }
        }
        Column(Modifier.weight(1.1f).fillMaxHeight().verticalScroll(rememberScrollState())) {
            Text(movie.displayTitle, fontSize = 30.sp, fontWeight = FontWeight.Bold, maxLines = 3, overflow = TextOverflow.Ellipsis)
            Text(movie.facts, Modifier.padding(vertical = 12.dp), color = TvSecondary, fontSize = 17.sp)
            movie.folder.removePrefix(model.folder).trimStart('/').takeIf { it.isNotEmpty() }?.let { location ->
                TvAction(folderDisplay(model.folderHome(movie), model.folder, model.folderTitles), { model.showFolder(movie) }, Modifier.testTag("tv-film-folder"), icon = Icons.Outlined.Folder)
            }
            model.prevPart(movie)?.let { prev -> TvAction("Previous: ${prev.displayTitle}", { model.open(prev) }, icon = Icons.Outlined.SkipPrevious) }
            model.nextPart(movie)?.let { next -> TvAction("Next part: ${next.displayTitle}", { model.open(next) }, Modifier.testTag("tv-film-next-part"), icon = Icons.Outlined.SkipNext) }
            if (movie.studio.isNotEmpty()) TvAction(movie.studio, { model.chooseStudio(movie.studio) }, Modifier.testTag("tv-film-studio"), icon = Icons.Outlined.Movie)
            if (movie.artists.isNotEmpty()) LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(vertical = 4.dp)) {
                itemsIndexed(movie.artists) { index, name -> TvAction(name, { model.chooseCast(name) }, Modifier.testTag("tv-cast-$index"), icon = Icons.Outlined.Person) }
            }
            if (movie.categories.isNotEmpty()) LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(vertical = 4.dp)) {
                itemsIndexed(movie.categories) { index, name -> TvAction(name, { model.chooseCategory(name) }, Modifier.testTag("tv-category-$index")) }
            }
            if (movie.description.isNotBlank()) TvScrollableText(movie.description, Modifier.fillMaxWidth().heightIn(max = 180.dp).padding(top = 10.dp).testTag("tv-detail-description"))
            if (seriesParts.size > 1) {
                val idx = seriesParts.indexOfFirst { it.id == movie.id }.coerceAtLeast(0) + 1
                Text("Series, Part $idx of ${seriesParts.size}", Modifier.padding(top = 14.dp, bottom = 6.dp), color = TvSecondary, fontSize = 14.sp)
                LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    itemsIndexed(seriesParts, key = { _, p -> p.id }) { i, part ->
                        TvAction("${i + 1}. ${part.displayTitle}", { if (part.id != movie.id) model.open(part) }, selected = part.id == movie.id || model.marks[part.id]?.watched == true, trailing = part.minutes.takeIf { it.isNotEmpty() })
                    }
                }
            }
            if (relatedMovies.isNotEmpty()) {
                Text("More Like This", Modifier.padding(top = 14.dp, bottom = 6.dp), color = TvSecondary, fontSize = 14.sp)
                LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    items(relatedMovies, key = { it.id }) { related ->
                        var focused by remember { mutableStateOf(false) }
                        Column(Modifier.width(180.dp).onFocusChanged { focused = it.isFocused }
                            .border(2.dp, if (focused) Accent else Color.Transparent)
                            .clickable { model.open(related) }.padding(4.dp)) {
                            TvCover(model, related, Modifier.fillMaxWidth().aspectRatio(16f / 9))
                            Text(related.displayTitle, Modifier.padding(top = 6.dp), color = if (focused) Accent else Color.White, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
            Text("Back  Library", Modifier.padding(top = 14.dp), color = TvSecondary, fontSize = 14.sp)
        }
    }
    if (playlistsOpen) {
        val pls = model.sortedPlaylists
        TvChoices("Playlists", pls.map { it.id to it.name }, pls.filter { movie.id in it.items }.mapTo(hashSetOf()) { it.id }, { playlistsOpen = false }, counts = pls.associate { it.id to model.playlistCount(it.id) }) { id ->
            model.toggleMovieInPlaylist(movie.id, id)
        }
    }
}

@Composable
internal fun TvScrollableText(text: String, modifier: Modifier = Modifier) {
    val scroll = rememberScrollState(); val scope = rememberCoroutineScope()
    var focused by remember { mutableStateOf(false) }
    Box(modifier.onFocusChanged { focused = it.isFocused }
        .border(2.dp, if (focused) Accent else Color.Transparent)
        .onKeyEvent { event ->
            if (event.type == KeyEventType.KeyDown && event.key in listOf(Key.DirectionDown, Key.DirectionUp)) {
                val down = event.key == Key.DirectionDown
                if ((down && scroll.canScrollForward) || (!down && scroll.canScrollBackward)) {
                    scope.launch { scroll.scrollTo((scroll.value + if (down) 90 else -90).coerceIn(0, scroll.maxValue)) }; true
                } else false
            } else false
        }.focusable().padding(10.dp).verticalScroll(scroll)) {
        Text(text, fontSize = 18.sp, lineHeight = 28.sp)
    }
}

@Composable
private fun TvDialog(title: String, close: () -> Unit, alignEnd: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        CompositionLocalProvider(LocalContentColor provides Color.White) {
            Box(if (alignEnd) Modifier.fillMaxSize() else Modifier, contentAlignment = Alignment.CenterEnd) {
                Column(Modifier.width(if (alignEnd) 370.dp else 540.dp).fillMaxHeight(if (alignEnd) 1f else 0.88f).background(TvSurface).padding(26.dp).testTag("tv-dialog"), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(title, fontSize = 24.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    content()
                }
            }
        }
    }
}

@Composable
private fun TvChoices(title: String, choices: List<Pair<String, String>>, selected: Set<String>, close: () -> Unit, notice: String? = null,
    counts: Map<String, Int> = emptyMap(), initial: String? = null, choose: (String) -> Unit) {
    val start = choices.indexOfFirst { it.first == initial }.coerceAtLeast(0)
    val list = rememberLazyListState(initialFirstVisibleItemIndex = (start - 3).coerceAtLeast(0))
    val first = remember { FocusRequester() }
    var focusedFirst by remember { mutableStateOf(false) }
    TvDialog(title, close) {
        notice?.let { Text(it, fontSize = 14.sp, color = TvSecondary) }
        LazyColumn(Modifier.weight(1f), state = list) {
            items(choices.size) { i ->
                val (value, label) = choices[i]
                TvAction(label, { choose(value) }, Modifier.fillMaxWidth().then(if (i == start) Modifier.focusRequester(first) else Modifier).testTag("tv-choice-$value"), selected = value in selected, trailing = counts[value]?.toString())
                if (i == start && !focusedFirst) LaunchedEffect(Unit) { first.requestFocus(); focusedFirst = true }
            }
        }
        TvAction("Done", close, Modifier.testTag("tv-choices-done"))
    }
}

@Composable
private fun TvInput(title: String, initial: String, action: String, close: () -> Unit, submit: (String) -> Unit) {
    var text by remember { mutableStateOf(initial) }
    val field = remember { FocusRequester() }
    val confirm = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    val send = { keyboard?.hide(); submit(text) }
    TvDialog(title, close) {
        OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth().focusRequester(field).onPreviewKeyEvent {
            if (it.key == Key.DirectionDown && it.type == KeyEventType.KeyDown) { keyboard?.hide(); confirm.requestFocus(); true } else false
        }.testTag("tv-input"), singleLine = true, keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { send() }))
        TvAction(action, send, Modifier.fillMaxWidth().focusRequester(confirm).testTag("tv-input-submit"))
        TvAction("Clear", { text = ""; field.requestFocus() }, Modifier.fillMaxWidth())
        TvAction("Cancel", close, Modifier.fillMaxWidth())
        LaunchedEffect(Unit) { field.requestFocus() }
    }
}

@Composable
private fun TvServerSettings(model: LibraryModel, close: () -> Unit) {
    var invalid by remember { mutableStateOf(false) }
    TvInput(if (invalid) "Enter a valid http:// or https:// address" else "Server address", model.server, "Connect", close) { address ->
        val uri = android.net.Uri.parse(address.trim())
        if (uri.scheme !in listOf("http", "https") || uri.host.isNullOrEmpty()) invalid = true
        else { model.configure(address); close() }
    }
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
private fun TvPlayer(model: LibraryModel, movie: Movie, close: () -> Unit) {
    val context = LocalContext.current; val scope = rememberCoroutineScope()
    val session = remember(movie.id) { PlaybackSession(context, movie, model, scope) }
    var controls by remember { mutableStateOf(true) }
    var panel by remember { mutableStateOf<String?>(null) }
    var interaction by remember { mutableIntStateOf(0) }
    var seekNotice by remember { mutableStateOf<String?>(null) }
    val spriteTiles by produceState(emptyList<androidx.compose.ui.graphics.ImageBitmap>(), movie.id) {
        value = runCatching { model.storyboardTiles(movie.id) }.getOrDefault(emptyList())
    }
    val surface = remember { FocusRequester() }; val play = remember { FocusRequester() }; val nextFocus = remember { FocusRequester() }
    val lifecycle = LocalLifecycleOwner.current
    DisposableEffect(session, lifecycle) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) session.pause() }
        lifecycle.lifecycle.addObserver(observer)
        onDispose { lifecycle.lifecycle.removeObserver(observer); session.close() }
    }
    val preparing = session.loading || (!session.videoReady && session.error == null)
    val next = model.nextPart(movie)?.takeIf { session.completed && session.error == null }
    val show = controls || session.error != null || next != null
    LaunchedEffect(session.paused) { controls = true; interaction++ }
    LaunchedEffect(interaction, panel, session.error) {
        if (panel == null && session.error == null) { delay(3000); controls = false }
    }
    LaunchedEffect(show) { if (show) play.requestFocus() else surface.requestFocus() }
    LaunchedEffect(next) { if (next != null) nextFocus.requestFocus() }
    LaunchedEffect(seekNotice) { if (seekNotice != null) { delay(1000); seekNotice = null } }
    BackHandler { if (show && session.error == null && !preparing) { controls = false } else close() }
    fun skip(seconds: Double) {
        session.seek(session.position + seconds)
        val absVal = kotlin.math.abs(seconds).toInt()
        seekNotice = (if (seconds > 0) "+$absVal" else "−$absVal") + " seconds"
    }
    Box(Modifier.fillMaxSize().background(Color.Black).focusRequester(surface).focusProperties { canFocus = !show }
        .onPreviewKeyEvent { event ->
            if (panel != null) return@onPreviewKeyEvent false
            if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
            // Quick seeking does not reveal controls or extend their hide timer.
            when (event.key) {
                Key.MediaPlayPause -> { if (event.nativeKeyEvent.repeatCount == 0) session.toggle(); controls = true; interaction++; true }
                Key.MediaPlay -> { session.resume(); controls = true; interaction++; true }
                Key.MediaPause -> { session.pause(); controls = true; interaction++; true }
                Key.MediaRewind -> { skip(-5.0); true }
                Key.MediaFastForward -> { skip(5.0); true }
                Key.DirectionLeft, Key.DirectionRight -> if (!show) { skip(if (event.key == Key.DirectionLeft) -5.0 else 5.0); true } else { interaction++; false }
                Key.DirectionCenter, Key.Enter, Key.NumPadEnter, Key.DirectionUp, Key.DirectionDown -> if (!show) { controls = true; interaction++; true } else { interaction++; false }
                else -> false
            }
        }.focusable().testTag("tv-player")) {
        AndroidView(factory = { PlayerView(it).apply { player = session.player; useController = false; isFocusable = false; descendantFocusability = android.view.ViewGroup.FOCUS_BLOCK_DESCENDANTS } },
            update = { it.keepScreenOn = !session.paused; it.subtitleView?.setBottomPaddingFraction(if (show) 0.25f else 0.08f) }, modifier = Modifier.fillMaxSize())
        if (preparing) Text("Preparing playback…", Modifier.align(Alignment.Center).testTag("tv-player-loading"), fontSize = 20.sp)
        if (show) {
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(Color.Black.copy(alpha = 0.9f)).padding(horizontal = 36.dp, vertical = 20.dp)) {
                Text(movie.displayTitle, fontSize = 22.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                session.error?.let { Text(it, Modifier.testTag("tv-player-error").padding(vertical = 8.dp), color = Accent, fontSize = 16.sp) }
                TvTimeline(session.position, session.media?.duration ?: movie.duration, session.loopA, session.loopB, spriteTiles) { delta -> session.seek(session.position + delta); interaction++ }
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TvAction(if (session.paused) "Play" else "Pause", { session.toggle(); interaction++ }, Modifier.focusRequester(play).testTag("tv-player-toggle"), icon = if (session.paused) Icons.Outlined.PlayArrow else Icons.Outlined.Pause)
                    TvAction("30s", { skip(-30.0); interaction++ }, icon = Icons.Outlined.Replay30)
                    TvAction("5s", { skip(-5.0); interaction++ }, Modifier.testTag("tv-seek-back"), icon = Icons.Outlined.Replay5)
                    TvAction("5s", { skip(5.0); interaction++ }, Modifier.testTag("tv-seek-forward"), icon = Icons.Outlined.Forward5)
                    TvAction("30s", { skip(30.0); interaction++ }, icon = Icons.Outlined.Forward30)
                    next?.let { TvAction("Next part", { model.playing = it }, Modifier.focusRequester(nextFocus).testTag("tv-player-next-part"), icon = Icons.Outlined.SkipNext) }
                    Spacer(Modifier.weight(1f))
                    TvAction(if (session.loopA == null) "A-B" else if (session.loopB == null) "A…" else "A-B", { session.cycleLoop(); interaction++ }, selected = session.loopB != null)
                    TvAction("Info", { panel = "description" }, Modifier.testTag("tv-info"), icon = Icons.Outlined.Info)
                    TvAction("Audio / CC", { panel = "tracks" }, Modifier.testTag("tv-tracks"), icon = Icons.Outlined.ClosedCaption)
                    if (session.error != null) TvAction("Library", close)
                }
            }
        }
        seekNotice?.let { Text(it, Modifier.align(Alignment.Center).background(Color.Black.copy(alpha = 0.8f)).padding(20.dp), fontSize = 24.sp) }
    }
    if (panel == "description") TvDescription(movie) { panel = null; interaction++; controls = true }
    if (panel == "tracks") {
        val media = session.media
        val choices = (media?.audioTracks?.map { "audio:${it.id}" to "Audio: ${it.title}" } ?: emptyList()) +
            listOf("sub:off" to "Subtitles off") + (media?.subtitles?.map { "sub:${it.id}" to "Subtitles: ${it.title}" } ?: emptyList())
        TvChoices("Audio and subtitles", choices, setOf("audio:${media?.audio}", "sub:${session.subtitle}"), { panel = null; interaction++ }, notice = media?.notice) {
            if (it.startsWith("audio:")) session.selectAudio(it.removePrefix("audio:").toInt()) else session.selectSubtitle(it.removePrefix("sub:"))
            panel = null; interaction++
        }
    }
}

@Composable
internal fun TvTimeline(position: Double, duration: Double, loopA: Double? = null, loopB: Double? = null, spriteTiles: List<androidx.compose.ui.graphics.ImageBitmap> = emptyList(), seek: (Double) -> Unit) {
    var focused by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(vertical = 8.dp).onFocusChanged { focused = it.isFocused }
        .border(2.dp, if (focused) Accent else Color.Transparent)
        .onKeyEvent { event ->
            if (event.type == KeyEventType.KeyDown && event.key in listOf(Key.DirectionLeft, Key.DirectionRight)) {
                seek(if (event.key == Key.DirectionLeft) -5.0 else 5.0); true
            } else false
        }.focusable().semantics { contentDescription = "Playback position"; progressBarRangeInfo = ProgressBarRangeInfo(position.toFloat().coerceIn(0f, duration.toFloat().coerceAtLeast(1f)), 0f..duration.toFloat().coerceAtLeast(1f)) }
        .testTag("tv-timeline").padding(8.dp)) {
        if (focused && duration > 0 && spriteTiles.isNotEmpty()) {
            val tile = spriteTiles[SpriteSheet.index(position, duration)]
            val frac = (position / duration).toFloat().coerceIn(0f, 1f)
            BoxWithConstraints(Modifier.fillMaxWidth().padding(bottom = 10.dp)) {
                val cardW = 192.dp
                val x = ((maxWidth - cardW) * frac).coerceAtLeast(0.dp)
                Column(Modifier.offset(x = x).width(cardW).background(Color.Black.copy(alpha = 0.9f))
                    .border(1.dp, Accent.copy(alpha = 0.7f)).padding(4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Image(tile, null, Modifier.fillMaxWidth().aspectRatio(16f / 9), contentScale = ContentScale.Crop)
                    Text(timestamp(position), Modifier.padding(top = 3.dp), fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(8.dp), contentAlignment = Alignment.CenterStart) {
            LinearProgressIndicator(progress = { (position / duration.coerceAtLeast(1.0)).toFloat().coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth().height(4.dp), color = Accent, trackColor = Color(0xFF65616E))
            if (loopA != null && duration > 0) {
                BoxWithConstraints(Modifier.fillMaxWidth().height(8.dp)) {
                    val ax = maxWidth * (loopA / duration).toFloat().coerceIn(0f, 1f)
                    if (loopB != null) {
                        val bx = maxWidth * (loopB / duration).toFloat().coerceIn(0f, 1f)
                        Box(Modifier.offset(x = ax, y = 2.dp).width((bx - ax).coerceAtLeast(4.dp)).height(4.dp).background(Color.White.copy(alpha = 0.85f)))
                    }
                    Box(Modifier.offset(x = (ax - 3.dp).coerceAtLeast(0.dp)).size(6.dp, 8.dp).background(Accent))
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(timestamp(position), fontSize = 14.sp, modifier = Modifier.testTag("tv-playback-time"))
            Text(timestamp(duration), color = TvSecondary, fontSize = 14.sp)
        }
    }
}

@Composable
internal fun TvDescription(movie: Movie, close: () -> Unit) {
    val done = remember { FocusRequester() }
    TvDialog(movie.displayTitle, close, alignEnd = true) {
        Text(movie.facts, fontSize = 16.sp, color = TvSecondary)
        TvScrollableText(movie.description.ifBlank { "No description available." }, Modifier.weight(1f).fillMaxWidth().testTag("tv-description"))
        TvAction("Close description", close, Modifier.focusRequester(done).testTag("tv-description-close"))
        LaunchedEffect(Unit) { done.requestFocus() }
    }
}
