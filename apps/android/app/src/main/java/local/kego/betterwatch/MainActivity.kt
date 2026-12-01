package local.kego.betterwatch

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.*
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.common.MediaItem
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import coil.compose.AsyncImage
import coil.request.ImageRequest
import kotlinx.coroutines.*
import org.json.JSONObject

val Coral = Color(0xFFFFA397)
private val palette = darkColorScheme(primary = Coral, onPrimary = Color.Black, background = Color(0xFF0C0C0C), surface = Color(0xFF151515), surfaceVariant = Color(0xFF202020))

class MainActivity : ComponentActivity() {
    private val model: LibraryModel by viewModels()
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState); enableEdgeToEdge()
        setContent { MaterialTheme(colorScheme = palette) { BetterWatch(model) } }
    }
    override fun onStart() { super.onStart(); model.connect() }
    override fun onStop() { model.disconnect(); super.onStop() }
}

@Composable
fun BetterWatch(model: LibraryModel) {
    val results = rememberLibraryResults(model)
    var settings by remember { mutableStateOf(false) }
    val drawer = rememberDrawerState(DrawerValue.Closed)
    val scope = rememberCoroutineScope()
    Surface(Modifier.fillMaxSize()) {
        BoxWithConstraints(Modifier.safeDrawingPadding()) {
            val wide = maxWidth >= 900.dp
            val side: @Composable () -> Unit = { Sidebar(model, { settings = true }) { scope.launch { drawer.close() } } }
            if (wide) Row { Box(Modifier.width(220.dp).fillMaxHeight()) { side() }; VerticalDivider(); Library(model, results, Modifier.weight(1f)) {} }
            else ModalNavigationDrawer(drawerState = drawer, drawerContent = { ModalDrawerSheet(Modifier.width(280.dp)) { side() } }) {
                Library(model, results, Modifier.fillMaxSize()) { scope.launch { drawer.open() } }
            }
        }
    }
    model.selected?.let { movie -> key(movie.id) { QuickLook(model, movie, if (results.ready) results.movies else emptyList(), { model.selected = null }) { model.selected = null; model.playing = movie } } }
    model.playing?.let { movie -> NativePlayer(model, movie) { model.playing = null } }
    if (settings) ServerSettings(model) { settings = false }
    model.error?.let { message -> AlertDialog(onDismissRequest = { model.error = null }, title = { Text("Better Watch") }, text = { Text(message) }, confirmButton = { TextButton(onClick = { model.error = null; model.connect() }) { Text("Reconnect") } }, dismissButton = { TextButton(onClick = { model.error = null }) { Text("OK") } }) }
}

@Composable
private fun Sidebar(model: LibraryModel, settings: () -> Unit, close: () -> Unit) {
    val folders = remember(model.movies) { model.movies.groupingBy { it.topFolder }.eachCount().toSortedMap() }
    LazyColumn(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface).padding(12.dp)) {
        item { Text("Better Watch", Modifier.padding(horizontal = 8.dp, vertical = 20.dp), fontSize = 20.sp, fontWeight = FontWeight.Bold) }
        items(SavedList.entries) { list ->
            val icon = when (list) { SavedList.ALL -> Icons.Outlined.GridView; SavedList.CONTINUING -> Icons.Outlined.PlayCircleOutline; SavedList.FAVORITE -> Icons.Outlined.FavoriteBorder; SavedList.LATER -> Icons.Outlined.Schedule; SavedList.UNWATCHED -> Icons.Outlined.RadioButtonUnchecked; SavedList.WATCHED -> Icons.Outlined.CheckCircle }
            TextButton(onClick = { model.choose(list); close() }, modifier = Modifier.fillMaxWidth().testTag("nav-${list.name}"), colors = ButtonDefaults.textButtonColors(contentColor = if (model.list == list && model.folder.isEmpty() && !model.artistsVisible) Coral else Color.White)) {
                Icon(icon, null, Modifier.size(19.dp)); Spacer(Modifier.width(12.dp)); Text(list.label, Modifier.weight(1f))
            }
        }
        item { TextButton(onClick = { model.artistsVisible = true; close() }, colors = ButtonDefaults.textButtonColors(contentColor = if (model.artistsVisible) Coral else Color.White)) { Icon(Icons.Outlined.People, null, Modifier.size(19.dp)); Spacer(Modifier.width(12.dp)); Text("Artists") } }
        item { HorizontalDivider(Modifier.padding(vertical = 14.dp)); Text("Folders", Modifier.padding(8.dp), color = Color.Gray, fontSize = 12.sp) }
        items(folders.entries.toList(), key = { it.key }) { entry ->
            TextButton(onClick = { model.chooseFolder(entry.key); close() }, modifier = Modifier.fillMaxWidth()) { Icon(Icons.Outlined.Folder, null, Modifier.size(19.dp)); Spacer(Modifier.width(12.dp)); Text(entry.key, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis); Text("${entry.value}", fontSize = 12.sp, color = Color.Gray) }
        }
        item { HorizontalDivider(Modifier.padding(vertical = 14.dp)); TextButton(onClick = { model.connect(); close() }) { Text("Reconnect") }; TextButton(onClick = settings) { Text("Server") } }
    }
}

@Composable
private fun Library(model: LibraryModel, results: LibraryResults, modifier: Modifier, menu: () -> Unit) {
    val movies = model.movies; val marks = model.marks; val search = model.search; val folder = model.folder; val subfolder = model.subfolder; val artist = model.artist; val categories = model.category; val list = model.list; val sort = model.sort
    val filtered = results.movies
    val availableCategories = results.categories
    var categoryMenu by remember { mutableStateOf(false) }; var sortMenu by remember { mutableStateOf(false) }; var folderPicker by remember { mutableStateOf(false) }
    Column(modifier) {
        Row(Modifier.fillMaxWidth().height(56.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = menu) { Icon(Icons.Outlined.Menu, "Library menu") }
            Text(if (model.artistsVisible) (if (folder.isEmpty()) "Artists" else "Artists in $folder") else if (artist.isEmpty()) folder.ifEmpty { list.label } else if (folder.isEmpty()) artist else "$artist in $folder", Modifier.weight(1f), fontSize = 20.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (!model.artistsVisible && model.artistPhotos.containsKey(artist)) ArtistPortrait(model, artist, Modifier.padding(end = 10.dp).size(36.dp).clip(CircleShape))
            if (!model.artistsVisible && artist.isNotEmpty()) IconButton(onClick = { model.artist = "" }, modifier = Modifier.testTag("clear-artist")) { Icon(Icons.Outlined.Close, "Clear $artist") }
            Text(if (model.artistsVisible) "${model.artists.visible(model.artistSearch).size} artists" else "${filtered.size} films", Modifier.padding(end = 12.dp), color = Color.Gray, fontSize = 12.sp)
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            OutlinedTextField(if (model.artistsVisible) model.artistSearch else model.search, { if (model.artistsVisible) model.artistSearch = it else model.search = it }, Modifier.weight(1f).testTag("film-search"), singleLine = true, placeholder = { Text(if (model.artistsVisible) "Search artists" else "Search films, cast, categories", maxLines = 1) }, leadingIcon = { Icon(Icons.Outlined.Search, null) })
            if (!model.artistsVisible) TextButton(onClick = { model.pick(filtered) }, enabled = results.ready && filtered.any { marks[it.id]?.watched != true }, modifier = Modifier.testTag("pick-film")) {
                Icon(Icons.Outlined.Shuffle, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("Pick for me", fontSize = 12.sp)
            }
        }
        if (model.artistsVisible) {
            LazyVerticalGrid(GridCells.Adaptive(108.dp), Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
                items(model.artists.visible(model.artistSearch), key = { it }) { name ->
                    val films = model.artists.counts[name] ?: 0
                    Column(Modifier.clickable { model.chooseArtist(name) }.testTag("artist-$name")) {
                        ArtistPortrait(model, name, Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(8.dp)))
                        Text(name, Modifier.padding(top = 6.dp), fontSize = 14.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(if (films == 1) "1 film" else "$films films", color = Color.Gray, fontSize = 12.sp)
                    }
                }
            }
        } else {
            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { categoryMenu = true }, modifier = Modifier.widthIn(max = 180.dp).testTag("category-picker")) { Text(categoryLabel(categories, availableCategories), fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                if (categoryMenu) CategoryPicker(model, availableCategories) { categoryMenu = false }
                if (folder.isNotEmpty()) TextButton(onClick = { folderPicker = true }, modifier = Modifier.widthIn(max = 180.dp).testTag("subfolder-picker")) {
                    Icon(Icons.Outlined.Folder, "Subfolders", Modifier.size(18.dp)); Spacer(Modifier.width(6.dp))
                    Text(if (subfolder.isEmpty()) "All Subfolders" else folderLeaf(subfolder, model.folderTitles), fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (folderPicker) FolderPicker(model, results.folderScope) { folderPicker = false }
                Spacer(Modifier.weight(1f))
                Box {
                    TextButton(onClick = { sortMenu = true }) { Text(sort.label, fontSize = 12.sp); Icon(Icons.Outlined.SwapVert, null, Modifier.size(18.dp)) }
                    DropdownMenu(sortMenu, { sortMenu = false }) { Sort.entries.filter { filtered.any { m -> m.release.isNotEmpty() } || it !in listOf(Sort.RELEASE_NEW, Sort.RELEASE_OLD) || it == sort }.forEach { value -> DropdownMenuItem(text = { Text(value.label) }, onClick = { model.sort = value; sortMenu = false }) } }
                }
            }
            HorizontalDivider()
            if (model.loading && movies.isEmpty()) Text("Connecting to your library…", Modifier.padding(20.dp), color = Color.Gray)
            else if (filtered.isEmpty()) Text(if (list == SavedList.CONTINUING) "No films to continue" else "No films found", Modifier.padding(20.dp), color = Color.Gray)
            else BoxWithConstraints(Modifier.fillMaxSize()) {
                val columns = maxOf(2, ((maxWidth - 40.dp) / 240.dp).toInt())
                key(folder, subfolder, list, search, sort, categories, artist) {
                    LazyVerticalGrid(GridCells.Fixed(columns), contentPadding = PaddingValues(20.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalArrangement = Arrangement.spacedBy(24.dp), modifier = Modifier.testTag("film-grid")) {
                        items(filtered, key = { it.id }) { movie -> FilmTile(model, movie, marks[movie.id] ?: Marks()) }
                    }
                }
            }
        }
    }
}

@Composable
private fun CategoryPicker(model: LibraryModel, options: List<CategoryOption>, close: () -> Unit) {
    var search by remember { mutableStateOf("") }
    Dialog(onDismissRequest = close) {
        Surface(Modifier.fillMaxWidth().fillMaxHeight(0.8f), color = MaterialTheme.colorScheme.surface, shape = MaterialTheme.shapes.medium) {
            Column(Modifier.padding(16.dp)) {
                OutlinedTextField(search, { search = it }, Modifier.fillMaxWidth().testTag("category-search"), singleLine = true, placeholder = { Text("Find a category") }, leadingIcon = { Icon(Icons.Outlined.Search, null) })
                LazyColumn(Modifier.weight(1f)) {
                    items(options.filter { search.isBlank() || it.name.contains(search.trim(), true) }, key = { it.key }) { option ->
                        val on = option.key in model.category
                        Row(Modifier.fillMaxWidth().clickable { model.category = if (on) model.category - option.key else model.category + option.key }.padding(vertical = 12.dp, horizontal = 4.dp).testTag("category-${option.key}"), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Outlined.Check, null, Modifier.size(18.dp).alpha(if (on) 1f else 0f), tint = Coral); Spacer(Modifier.width(10.dp))
                            Text(option.name, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text("${option.count}", color = Color.Gray, fontSize = 12.sp)
                        }
                    }
                }
                Row(Modifier.fillMaxWidth()) {
                    TextButton(onClick = { model.category = emptySet() }, enabled = model.category.isNotEmpty()) { Text("Clear") }
                    Spacer(Modifier.weight(1f))
                    TextButton(onClick = close) { Text("Done") }
                }
            }
        }
    }
}

@Composable
private fun FolderPicker(model: LibraryModel, scope: List<Movie>, close: () -> Unit) {
    var search by remember { mutableStateOf("") }
    val root = model.folder; val current = model.subfolder
    val level = remember(scope, root, current) { folderLevel(current, root, scope) }
    val options = remember(scope, root, level, search, model.folderTitles) {
        if (search.isBlank()) childFolders(level, root, scope, model.folderTitles) else matchingFolders(search, root, scope, model.folderTitles)
    }
    Dialog(onDismissRequest = close) {
        Surface(Modifier.fillMaxWidth().fillMaxHeight(0.8f), color = MaterialTheme.colorScheme.surface, shape = MaterialTheme.shapes.medium) {
            Column(Modifier.padding(16.dp)) {
                OutlinedTextField(search, { search = it }, Modifier.fillMaxWidth().testTag("folder-search"), singleLine = true, placeholder = { Text("Find a folder") }, leadingIcon = { Icon(Icons.Outlined.Search, null) })
                if (search.isBlank() && level != root) {
                    TextButton(onClick = { model.subfolder = parentFolder(level, root) }, modifier = Modifier.testTag("subfolder-up")) {
                        Icon(Icons.Outlined.ArrowBack, "Up"); Spacer(Modifier.width(8.dp)); Text(parentFolder(level, root).let { if (it.isEmpty()) root else folderDisplay(it, root, model.folderTitles) }, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Row(Modifier.fillMaxWidth().clickable { model.subfolder = level; close() }.padding(vertical = 12.dp, horizontal = 4.dp).testTag("subfolder-show-all"), verticalAlignment = Alignment.CenterVertically) {
                        Text("Show all in ${folderLeaf(level, model.folderTitles)}", Modifier.weight(1f), color = if (level == current) Coral else Color.Unspecified, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text("${scope.count { it.folder == level || it.folder.startsWith("$level/") }}", color = Color.Gray, fontSize = 12.sp)
                        Spacer(Modifier.width(18.dp))
                    }
                }
                LazyColumn(Modifier.weight(1f)) {
                    items(options, key = { it.path }) { option ->
                        Row(Modifier.fillMaxWidth().clickable { model.subfolder = option.path; search = ""; if (!option.nested) close() }.padding(vertical = 12.dp, horizontal = 4.dp).testTag("folder-${option.name}"), verticalAlignment = Alignment.CenterVertically) {
                            Text(option.name, Modifier.weight(1f), color = if (option.path == current) Coral else Color.Unspecified, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text("${option.count}", color = Color.Gray, fontSize = 12.sp)
                            Icon(Icons.Outlined.ChevronRight, null, Modifier.size(18.dp).alpha(if (option.nested) 1f else 0f), tint = Color.Gray)
                        }
                    }
                }
                if (options.isEmpty()) Text(if (search.isBlank()) "No subfolders" else "No matching folders", Modifier.padding(8.dp), color = Color.Gray)
                Row(Modifier.fillMaxWidth()) {
                    TextButton(onClick = { model.subfolder = ""; close() }, enabled = current.isNotEmpty(), modifier = Modifier.testTag("all-subfolders")) { Text("All Subfolders") }
                    Spacer(Modifier.weight(1f))
                    TextButton(onClick = close) { Text("Done") }
                }
            }
        }
    }
}

@Composable
internal fun ArtistPortrait(model: LibraryModel, name: String, modifier: Modifier = Modifier) {
    Box(modifier.background(Color(0xFF242424)), contentAlignment = Alignment.Center) {
        Text(name.split(" ").filter { it.isNotEmpty() }.take(2).joinToString("") { it.take(1) }, color = Color.Gray, fontSize = 26.sp, fontWeight = FontWeight.SemiBold)
        model.artistPhotos[name]?.let { AsyncImage(ImageRequest.Builder(LocalContext.current).data(model.url(it)).crossfade(false).build(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
    }
}

@Composable
private fun Cover(model: LibraryModel, movie: Movie, modifier: Modifier = Modifier) {
    AsyncImage(ImageRequest.Builder(LocalContext.current).data(model.url(movie.thumbnail) + "?quality=cover&width=480").size(480, 270).build(), null, modifier.aspectRatio(16f / 9).background(Color(0xFF242424)), contentScale = ContentScale.Crop)
}

@Composable
private fun FilmTile(model: LibraryModel, movie: Movie, marks: Marks) {
    val progress = if (model.list == SavedList.CONTINUING) model.positions[movie.id] else null
    Column(Modifier.clickable { model.open(movie) }.testTag("movie-${movie.id}")) {
        Box {
            Cover(model, movie, Modifier.fillMaxWidth())
            if (progress != null) FilmProgress(progress, Modifier.align(Alignment.BottomCenter))
            if (movie.english) Text("English Sub", Modifier.align(Alignment.TopStart).padding(5.dp).background(Color.Black.copy(alpha = 0.85f)).padding(4.dp), fontSize = 10.sp)
            Text("${(movie.duration / 60).toInt().coerceAtLeast(1)}m", Modifier.align(Alignment.BottomEnd).padding(5.dp).background(Color.Black.copy(alpha = 0.85f)).padding(4.dp), fontSize = 10.sp)
        }
        Text(movie.displayTitle, Modifier.padding(top = 7.dp).height(38.dp), fontSize = 13.sp, lineHeight = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            if (marks.favorite) Icon(Icons.Outlined.Favorite, "Favorite", Modifier.size(13.dp), tint = Coral)
            if (marks.watched) Icon(Icons.Outlined.CheckCircle, "Watched", Modifier.size(13.dp), tint = Coral)
            Text(progress?.remaining ?: movie.byline(model.folder, model.folderTitles), fontSize = 11.sp, color = Color.Gray, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
private fun QuickLook(model: LibraryModel, movie: Movie, candidates: List<Movie>, close: () -> Unit, play: () -> Unit) {
    val context = LocalContext.current; var moment by remember { mutableIntStateOf(0) }; var previewRequest by remember { mutableIntStateOf(0) }; var previewError by remember { mutableStateOf(false) }; var previewReady by remember { mutableStateOf(false) }
    val preview = remember(movie.id) { ExoPlayer.Builder(context).build().apply { volume = 0.4f } }
    val lifecycle = LocalLifecycleOwner.current
    DisposableEffect(preview, lifecycle) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) preview.pause() }
        lifecycle.lifecycle.addObserver(observer)
        onDispose { lifecycle.lifecycle.removeObserver(observer); preview.release() }
    }
    LaunchedEffect(movie.id, moment, previewRequest) {
        preview.pause(); previewReady = false; previewError = false
        try {
            val response = model.request("/api/preview", JSONObject().put("id", movie.id).put("moment", moment)); ensureActive()
            withContext(Dispatchers.Main.immediate) { preview.setMediaItem(MediaItem.fromUri(model.url(response.getString("preview")))); preview.prepare(); preview.play(); previewReady = true }
        }
        catch (e: Exception) { if (e is CancellationException) throw e; previewError = true }
    }
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.widthIn(max = 700.dp).fillMaxWidth().fillMaxHeight(0.94f), color = MaterialTheme.colorScheme.surface) {
            Column {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) { IconButton(onClick = close) { Icon(Icons.Outlined.Close, "Close") } }
                Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    Box(Modifier.fillMaxWidth().aspectRatio(16f / 9)) {
                        if (previewReady) AndroidView(factory = { PlayerView(it).apply { player = preview; useController = false } }, modifier = Modifier.fillMaxSize())
                        else Cover(model, movie, Modifier.fillMaxWidth())
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf(0.12, 0.5, 0.78).forEachIndexed { index, fraction ->
                            Column(Modifier.weight(1f).clickable { moment = index; previewRequest++ }.testTag("preview-moment-$index"), horizontalAlignment = Alignment.CenterHorizontally) {
                                HorizontalDivider(color = if (moment == index) Coral else Color.Gray, thickness = 2.dp)
                                Text(timestamp((movie.duration * fraction).coerceIn(0.0, (movie.duration - 6).coerceAtLeast(0.0))), Modifier.padding(vertical = 12.dp), color = if (moment == index) Coral else Color.Gray)
                            }
                        }
                    }
                    if (previewError) Text("Preview unavailable. You can still play the film.", color = Color.Gray, fontSize = 12.sp)
                    Text(movie.displayTitle, fontSize = 23.sp, fontWeight = FontWeight.Bold)
                    Text(movie.facts, color = Color.Gray, fontSize = 13.sp)
                    movie.folder.removePrefix(model.folder).trimStart('/').takeIf { it.isNotEmpty() }?.let { location ->
                        Row(Modifier.clickable { model.showFolder(movie) }.padding(vertical = 10.dp).testTag("film-folder"), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Outlined.Folder, null, Modifier.size(16.dp), tint = Color.Gray); Spacer(Modifier.width(6.dp))
                            Text(folderDisplay(model.folderHome(movie), model.folder, model.folderTitles), color = Color.LightGray, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    if (movie.artists.isNotEmpty()) FlowRow(verticalArrangement = Arrangement.Center) {
                        movie.artists.forEachIndexed { index, name ->
                            Text(name, Modifier.clickable { model.chooseCast(name) }.padding(vertical = 10.dp).testTag("cast-$index"), color = Coral, fontSize = 14.sp)
                            if (index < movie.artists.lastIndex) Text(", ", Modifier.padding(vertical = 10.dp), color = Color.Gray, fontSize = 14.sp)
                        }
                    }
                    if (movie.categories.isNotEmpty()) FlowRow {
                        movie.categories.forEachIndexed { index, name ->
                            Text(name, Modifier.clickable { model.chooseCategory(name) }.padding(vertical = 10.dp).testTag("category-$index"), color = Color.LightGray, fontSize = 13.sp)
                            if (index < movie.categories.lastIndex) Text(", ", Modifier.padding(vertical = 10.dp), color = Color.Gray, fontSize = 13.sp)
                        }
                    }
                    Button(onClick = { preview.pause(); play() }, modifier = Modifier.fillMaxWidth().testTag("play-film"), shape = MaterialTheme.shapes.small) { Icon(Icons.Outlined.PlayArrow, null); Text(if (model.position(movie.id) > 0) "Resume ${timestamp(model.position(movie.id))}" else "Play") }
                    if (model.picking) {
                        TextButton(onClick = { model.pick(candidates) }, enabled = candidates.any { model.marks[it.id]?.watched != true }, modifier = Modifier.testTag("pick-again")) { Icon(Icons.Outlined.Shuffle, null); Text("Pick again") }
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        listOf(Triple("favorite", "Favorite", Icons.Outlined.FavoriteBorder), Triple("watchLater", "Watch Later", Icons.Outlined.Schedule), Triple("watched", "Watched", Icons.Outlined.CheckCircle)).forEach { (field, label, icon) ->
                            val on = (model.marks[movie.id] ?: Marks()).get(field)
                            Column(Modifier.clickable { model.toggle(movie, field) }.padding(vertical = 8.dp).testTag("mark-$field").semantics { stateDescription = if (on) "On" else "Off" }, horizontalAlignment = Alignment.CenterHorizontally) { Icon(icon, label, tint = if (on) Coral else Color.Gray); Text(label, fontSize = 11.sp, color = if (on) Coral else Color.Gray) }
                        }
                    }
                    if (movie.description.isNotEmpty() && movie.description != "null") Text(movie.description, fontSize = 14.sp)
                }
            }
        }
    }
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
private fun NativePlayer(model: LibraryModel, movie: Movie, close: () -> Unit) {
    val context = LocalContext.current; val scope = rememberCoroutineScope()
    val session = remember(movie.id) { PlaybackSession(context, movie, model, scope) }
    var controls by remember { mutableStateOf(true) }; var reveal by remember { mutableIntStateOf(0) }; var tracks by remember { mutableStateOf(false) }
    var scrub by remember { mutableStateOf<Float?>(null) }
    var description by remember { mutableStateOf(false) }
    val lifecycle = LocalLifecycleOwner.current
    DisposableEffect(session, lifecycle) { val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) session.pause() }; lifecycle.lifecycle.addObserver(observer); onDispose { lifecycle.lifecycle.removeObserver(observer); session.close() } }
    val keyboardFocus = remember { FocusRequester() }
    LaunchedEffect(session.paused) { controls = true; reveal++ }
    LaunchedEffect(reveal, description, tracks, scrub != null, session.error) {
        if (!description && !tracks && scrub == null && session.error == null) { delay(3000); controls = false }
    }
    val show = controls || session.error != null
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        CompositionLocalProvider(LocalContentColor provides Color.White) {
            LaunchedEffect(Unit) { keyboardFocus.requestFocus() }
            Box(Modifier.fillMaxSize().background(Color.Black).safeDrawingPadding().focusRequester(keyboardFocus)
                .onPreviewKeyEvent { event ->
                    if (description || tracks || event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                    when (event.key) {
                        Key.DirectionLeft, Key.MediaRewind -> { session.seek(session.position - 5); true }
                        Key.DirectionRight, Key.MediaFastForward -> { session.seek(session.position + 5); true }
                        Key.Spacebar, Key.MediaPlayPause -> { if (event.nativeKeyEvent.repeatCount == 0) session.toggle(); controls = true; reveal++; true }
                        Key.MediaPlay -> { session.resume(); controls = true; reveal++; true }
                        Key.MediaPause -> { session.pause(); controls = true; reveal++; true }
                        Key.Escape -> { close(); true }
                        else -> false
                    }
                }.focusable().testTag("player-surface")) {
                AndroidView(factory = { PlayerView(it).apply { player = session.player; useController = false } }, update = { it.keepScreenOn = !session.paused; it.subtitleView?.setBottomPaddingFraction(if (show) 0.22f else 0.08f) }, modifier = Modifier.fillMaxSize())
                // Receive physical touches above PlayerView, which otherwise consumes them.
                // Controls are drawn later so their buttons and slider keep their own gestures.
                Box(Modifier.matchParentSize().testTag("player-gestures").pointerInput(session) {
                    detectTapGestures(
                        onTap = { controls = !controls; reveal++ },
                        onDoubleTap = { point ->
                            session.seek(session.position + if (point.x < size.width / 2f) -5 else 5)
                        }
                    )
                }.semantics { onClick(label = "Show playback controls") { controls = true; reveal++; true } })
                if (session.loading) Text("Preparing playback…", Modifier.align(Alignment.Center).testTag("player-loading"))
                if (show) {
                    Column(Modifier.fillMaxSize()) {
                        Row(Modifier.fillMaxWidth().background(Color.Black.copy(alpha = 0.8f)), verticalAlignment = Alignment.CenterVertically) {
                            IconButton(onClick = close) { Icon(Icons.Outlined.ArrowBack, "Back to library") }; Text(movie.displayTitle, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(end = 16.dp))
                            IconButton(onClick = { description = true; controls = true; reveal++ }) { Icon(Icons.Outlined.Info, "Movie Description") }
                        }
                        Spacer(Modifier.weight(1f))
                        session.error?.let { Text(it, Modifier.padding(20.dp).testTag("player-error")) }
                        Spacer(Modifier.weight(1f))
                        Column(Modifier.background(Color.Black.copy(alpha = 0.8f)).padding(horizontal = 16.dp)) {
                            Slider(value = scrub ?: session.position.toFloat(), onValueChange = { scrub = it; reveal++ }, onValueChangeFinished = { scrub?.let { session.seek(it.toDouble()) }; scrub = null }, valueRange = 0f..maxOf(1f, session.media?.duration?.toFloat() ?: 1f), modifier = Modifier.testTag("playback-position"))
                            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                IconButton(onClick = { session.toggle(); reveal++ }, modifier = Modifier.testTag("player-toggle")) { Icon(if (session.paused) Icons.Outlined.PlayArrow else Icons.Outlined.Pause, if (session.paused) "Play" else "Pause") }
                                IconButton(onClick = { session.seek(session.position - 5); reveal++ }) { Icon(Icons.Outlined.Replay5, "Back 5 seconds") }
                                IconButton(onClick = { session.seek(session.position + 5); reveal++ }) { Icon(Icons.Outlined.Forward5, "Forward 5 seconds") }
                                Text("${timestamp(session.position)} / ${timestamp(session.media?.duration ?: 0.0)}", fontSize = 11.sp, modifier = Modifier.weight(1f).testTag("playback-time"))
                                Box {
                                    IconButton(onClick = { tracks = true; controls = true; reveal++ }) { Icon(Icons.Outlined.ClosedCaption, "Audio and subtitles") }
                                    DropdownMenu(tracks, { tracks = false }) {
                                        session.media?.audioTracks?.forEach { track -> DropdownMenuItem(text = { Text((if (session.media?.audio == track.id) "✓ " else "") + track.title) }, onClick = { session.selectAudio(track.id); tracks = false }) }
                                        HorizontalDivider(); DropdownMenuItem(text = { Text("Subtitles off") }, onClick = { session.selectSubtitle("off"); tracks = false })
                                        session.media?.subtitles?.forEach { track -> DropdownMenuItem(text = { Text((if (session.subtitle == track.id) "✓ " else "") + track.title) }, onClick = { session.selectSubtitle(track.id); tracks = false }) }
                                        session.media?.notice?.let { Text(it, Modifier.padding(12.dp), fontSize = 12.sp) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    if (description) Dialog(onDismissRequest = { description = false }) {
        Surface(Modifier.widthIn(max = 420.dp).fillMaxWidth().heightIn(max = 480.dp), color = MaterialTheme.colorScheme.surface) {
            Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Row(verticalAlignment = Alignment.Top) {
                    Text(movie.displayTitle, Modifier.weight(1f), fontSize = 22.sp, fontWeight = FontWeight.Bold)
                    IconButton(onClick = { description = false }) { Icon(Icons.Outlined.Close, "Close description") }
                }
                SelectionContainer(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState())) {
                    Text(movie.description.ifBlank { "No description available." }, fontSize = 15.sp, lineHeight = 23.sp, modifier = Modifier.testTag("movie-description-text"))
                }
            }
        }
    }
}

@Composable
private fun ServerSettings(model: LibraryModel, close: () -> Unit) {
    var address by remember { mutableStateOf(model.server) }; var invalid by remember { mutableStateOf(false) }
    AlertDialog(onDismissRequest = close, title = { Text("Server") }, text = { OutlinedTextField(address, { address = it; invalid = false }, label = { Text("Server address") }, isError = invalid, singleLine = true) }, confirmButton = { TextButton(onClick = {
        val uri = android.net.Uri.parse(address.trim())
        if (uri.scheme !in listOf("http", "https") || uri.host.isNullOrEmpty()) invalid = true else { model.configure(address); close() }
    }) { Text("Connect") } }, dismissButton = { TextButton(onClick = close) { Text("Cancel") } })
}

@Composable
internal fun FilmProgress(position: Position, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().height(3.dp).background(Color.Gray)) {
        Box(Modifier.fillMaxWidth(position.fraction).fillMaxHeight().background(Coral))
    }
}
