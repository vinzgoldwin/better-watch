package local.kego.betterwatch

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.*
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import coil.compose.AsyncImage
import coil.imageLoader
import coil.request.ImageRequest
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.collectLatest
import org.json.JSONObject

val Accent = Color(0xFFF0BE6A)
val Ink = Color(0xFF0D0D0F)
val SidebarInk = Color(0xFF141416)
val Raised = Color(0xFF18181B)
val Secondary = Color(0xFF9A9AA2)
private val Plate = Color(0xC7080810)
private val palette = darkColorScheme(primary = Accent, onPrimary = Color.Black, background = Ink, surface = Ink, onSurface = Color.White,
    surfaceVariant = Raised, onSurfaceVariant = Secondary, surfaceContainer = Raised, surfaceContainerHigh = Raised, surfaceContainerHighest = Raised, surfaceContainerLow = SidebarInk)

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
    Surface(Modifier.fillMaxSize(), color = Ink) {
        BoxWithConstraints(Modifier.safeDrawingPadding()) {
            val wide = maxWidth >= 900.dp
            val side: @Composable () -> Unit = { Sidebar(model, { settings = true }) { scope.launch { drawer.close() } } }
            if (wide) Row { Box(Modifier.width(224.dp).fillMaxHeight()) { side() }; Library(model, results, Modifier.weight(1f), null) }
            else ModalNavigationDrawer(drawerState = drawer, drawerContent = { ModalDrawerSheet(Modifier.width(280.dp), drawerContainerColor = SidebarInk, drawerShape = RoundedCornerShape(0.dp)) { side() } }) {
                Library(model, results, Modifier.fillMaxSize()) { scope.launch { drawer.open() } }
            }
        }
    }
    model.selected?.let { movie -> key(movie.id) { QuickLook(model, movie, if (results.ready) results.movies else emptyList(), { model.selected = null }) { model.selected = null; model.playing = movie } } }
    model.playing?.let { movie -> NativePlayer(model, movie) { model.playing = null } }
    if (settings) ServerSettings(model) { settings = false }
    model.error?.let { message ->
        AlertDialog(onDismissRequest = { model.error = null }, containerColor = Raised, title = { Text(message.substringBefore(". ")) }, text = { message.substringAfter(". ", "").takeIf { it.isNotEmpty() }?.let { Text(it, color = Secondary) } },
            confirmButton = { TextButton(onClick = { model.error = null; model.connect() }) { Text("Reconnect") } }, dismissButton = { TextButton(onClick = { model.error = null }) { Text("OK", color = Color.White) } })
    }
}

private fun SavedList.icon(selected: Boolean): ImageVector = when (this) {
    SavedList.ALL -> if (selected) Icons.Filled.GridView else Icons.Outlined.GridView
    SavedList.CONTINUING -> if (selected) Icons.Filled.PlayCircle else Icons.Outlined.PlayCircleOutline
    SavedList.FAVORITE -> if (selected) Icons.Filled.Favorite else Icons.Outlined.FavoriteBorder
    SavedList.LATER -> if (selected) Icons.Filled.Schedule else Icons.Outlined.Schedule
    SavedList.UNWATCHED -> if (selected) Icons.Filled.Circle else Icons.Outlined.Circle
    SavedList.WATCHED -> if (selected) Icons.Filled.CheckCircle else Icons.Outlined.CheckCircle
}

@Composable
private fun Sidebar(model: LibraryModel, settings: () -> Unit, close: () -> Unit) {
    val folders = remember(model.movies) { model.movies.groupingBy { it.topFolder }.eachCount().toSortedMap() }
    val running = model.movies.isNotEmpty()
    var tools by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().background(SidebarInk)) {
        LazyColumn(Modifier.weight(1f).alpha(if (running) 1f else 0.6f), contentPadding = PaddingValues(start = 10.dp, end = 10.dp, top = 14.dp, bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            items(SavedList.entries) { list ->
                val selected = model.list == list && model.folder.isEmpty() && model.artist.isEmpty() && !model.artistsVisible
                SidebarRow(list.label, list.icon(selected), selected, Modifier.testTag("nav-${list.name}")) { model.choose(list); close() }
            }
            item {
                val selected = model.artistsVisible || model.artist.isNotEmpty()
                SidebarRow("Artists", if (selected) Icons.Filled.People else Icons.Outlined.People, selected) { model.artistsVisible = true; close() }
            }
            if (folders.isNotEmpty()) item { Text("Folders", Modifier.padding(start = 10.dp, top = 18.dp, bottom = 6.dp), color = Secondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold) }
            items(folders.entries.toList(), key = { it.key }) { entry ->
                val selected = model.folder == entry.key && model.artist.isEmpty() && !model.artistsVisible
                SidebarRow(entry.key, if (selected) Icons.Filled.Folder else Icons.Outlined.Folder, selected, count = entry.value) { model.chooseFolder(entry.key); close() }
            }
        }
        model.storage?.takeIf { running }?.let { StorageMeter(it, Modifier.padding(horizontal = 20.dp).padding(top = 12.dp)) }
        if (model.syncPaused && running) Row(Modifier.padding(horizontal = 20.dp).padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.Sync, null, Modifier.size(14.dp), tint = Secondary); Spacer(Modifier.width(6.dp)); Text("Sync paused", color = Secondary, fontSize = 12.sp)
        }
        Box(Modifier.padding(horizontal = 10.dp, vertical = 12.dp)) {
            Row(Modifier.clip(RoundedCornerShape(7.dp)).clickable { tools = true }.padding(horizontal = 10.dp).height(40.dp).testTag("tools"), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.Settings, null, Modifier.size(17.dp), tint = Secondary); Spacer(Modifier.width(6.dp))
                Text("Tools", color = Secondary, fontSize = 14.sp); Icon(Icons.Outlined.KeyboardArrowDown, null, Modifier.size(16.dp), tint = Secondary)
            }
            DropdownMenu(tools, { tools = false }, containerColor = Raised) {
                DropdownMenuItem(text = { Text("Reconnect") }, onClick = { tools = false; model.connect(); close() })
                DropdownMenuItem(text = { Text("Server") }, onClick = { tools = false; settings() })
            }
        }
    }
}

@Composable
private fun StorageMeter(storage: DriveStorage, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    Column(modifier.fillMaxWidth().semantics(mergeDescendants = true) {}) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.Storage, null, Modifier.size(14.dp), tint = Secondary); Spacer(Modifier.width(6.dp))
            Text(storage.label(context), color = Secondary, fontSize = 12.sp, maxLines = 1, style = TextStyle(fontFeatureSettings = "tnum"))
        }
        Box(Modifier.padding(top = 7.dp).fillMaxWidth().height(4.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.1f))) {
            Box(Modifier.fillMaxWidth(storage.used).fillMaxHeight().clip(CircleShape).background(Color.White.copy(alpha = 0.45f)))
        }
    }
}

@Composable
private fun SidebarRow(title: String, icon: ImageVector, selected: Boolean, modifier: Modifier = Modifier, count: Int? = null, onClick: () -> Unit) {
    Row(modifier.fillMaxWidth().height(42.dp).clip(RoundedCornerShape(7.dp)).background(if (selected) Accent.copy(alpha = 0.15f) else Color.Transparent)
        .clickable(onClick = onClick).semantics { this.selected = selected }.padding(horizontal = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, Modifier.size(19.dp), tint = if (selected) Accent else Secondary); Spacer(Modifier.width(12.dp))
        Text(title, Modifier.weight(1f), color = if (selected) Accent else Color.White, fontSize = 14.sp, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal, maxLines = 1, overflow = TextOverflow.Ellipsis)
        count?.let { Text("$it", color = Secondary, fontSize = 12.sp, style = TextStyle(fontFeatureSettings = "tnum")) }
    }
}

@Composable
private fun Library(model: LibraryModel, results: LibraryResults, modifier: Modifier, menu: (() -> Unit)?) {
    val folder = model.folder; val artist = model.artist
    val filtered = results.movies
    var categoryMenu by remember { mutableStateOf(false) }; var sortMenu by remember { mutableStateOf(false) }; var folderPicker by remember { mutableStateOf(false) }
    val artistGrid = rememberLazyGridState()
    val viewingArtist = !model.artistsVisible && artist.isNotEmpty()
    val artists = model.artists.visible(model.artistSearch)
    BackHandler(viewingArtist) { model.backToArtists() }
    LaunchedEffect(model.artistsVisible) {
        val index = artists.indexOf(model.lastArtist)
        if (model.artistsVisible && index >= 0 && artistGrid.layoutInfo.visibleItemsInfo.none { it.index == index }) artistGrid.scrollToItem(index)
    }
    val title = if (model.artistsVisible) (if (folder.isEmpty()) "Artists" else "Artists in $folder") else artist.ifEmpty { folder.ifEmpty { model.list.label } }
    val count = if (model.artistsVisible) artists.size.takeIf { it > 0 }?.let { "$it ${if (it == 1) "artist" else "artists"}" }
        else filtered.size.takeIf { it > 0 && results.ready }?.let { "$it ${if (it == 1) "film" else "films"}" }
    Column(modifier.background(Ink)) {
        Row(Modifier.fillMaxWidth().height(56.dp).padding(start = 6.dp, end = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (viewingArtist) IconButton(onClick = { model.backToArtists() }, modifier = Modifier.testTag("back-to-artists")) { Icon(Icons.Outlined.ChevronLeft, "Back to Artists") }
            else if (menu != null) IconButton(onClick = menu) { Icon(Icons.Outlined.Menu, "Library menu") }
            else Spacer(Modifier.width(10.dp))
            if (viewingArtist) ArtistPortrait(model, artist, Modifier.padding(end = 10.dp).size(34.dp).clip(CircleShape), 13.sp)
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                Text(title, Modifier.weight(1f, fill = false), fontSize = 22.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                count?.let { Text(it, Modifier.padding(start = 10.dp, end = 6.dp), color = Secondary, fontSize = 13.sp, maxLines = 1, style = TextStyle(fontFeatureSettings = "tnum")) }
            }
            if (!model.artistsVisible) {
                val enabled = results.ready && filtered.any { model.marks[it.id]?.watched != true }
                QuietButton({ model.pick(filtered) }, Modifier.testTag("pick-film"), enabled = enabled) {
                    Icon(Icons.Outlined.Shuffle, null, Modifier.size(17.dp)); Spacer(Modifier.width(6.dp)); Text("Pick for Me", fontSize = 13.sp)
                }
            }
        }
        SearchField(if (model.artistsVisible) model.artistSearch else model.search, { if (model.artistsVisible) model.artistSearch = it else model.search = it },
            when { model.artistsVisible -> "Search artists"; viewingArtist -> "Search films by $artist"; else -> "Search films, artists, categories" },
            Modifier.padding(horizontal = 16.dp).fillMaxWidth().testTag("film-search"))
        if (model.artistsVisible) {
            if (model.artistsVisible && folder.isNotEmpty()) Row(Modifier.padding(horizontal = 12.dp, vertical = 8.dp)) {
                FilterChip(folder, active = true, clear = true, icon = Icons.Filled.Folder) { model.folder = ""; model.subfolder = "" }
            }
            if (artists.isEmpty()) EmptyState(if (model.artistSearch.isEmpty()) "No artists yet" else "No matching artists", if (model.artistSearch.isEmpty()) Icons.Outlined.People else Icons.Outlined.Search, if (model.artistSearch.isEmpty()) null else "Clear Search") { model.artistSearch = "" }
            else LazyVerticalGrid(GridCells.Adaptive(104.dp), Modifier.fillMaxSize(), state = artistGrid, contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
                items(artists, key = { it }) { name ->
                    val films = model.artists.counts[name] ?: 0
                    Column(Modifier.clip(RoundedCornerShape(8.dp)).clickable { model.chooseArtist(name) }.testTag("artist-$name")) {
                        ArtistPortrait(model, name, Modifier.fillMaxWidth().aspectRatio(1f).clip(CircleShape).border(1.dp, Color.White.copy(alpha = 0.06f), CircleShape))
                        Text(name, Modifier.padding(top = 8.dp), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(if (films == 1) "1 film" else "$films films", color = Secondary, fontSize = 12.sp, style = TextStyle(fontFeatureSettings = "tnum"))
                    }
                }
            }
        } else {
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                if (folder.isNotEmpty()) {
                    val leaf = if (model.subfolder.isEmpty()) "" else folderLeaf(model.subfolder, model.folderTitles)
                    FilterChip(leaf.ifEmpty { "All Subfolders" }, Modifier.testTag("subfolder-picker"), active = leaf.isNotEmpty(), menu = true) { folderPicker = true }
                }
                val categories = if (model.category.isEmpty()) "" else categoryLabel(model.category, results.categories)
                FilterChip(categories.ifEmpty { "All Categories" }, Modifier.testTag("category-picker"), active = categories.isNotEmpty(), menu = true) { categoryMenu = true }
                Box {
                    FilterChip(model.sort.label, Modifier.testTag("sort-picker"), menu = true, icon = Icons.Outlined.SwapVert) { sortMenu = true }
                    DropdownMenu(sortMenu, { sortMenu = false }, containerColor = Raised) {
                        Sort.entries.filter { filtered.any { m -> m.release.isNotEmpty() } || it !in listOf(Sort.RELEASE_NEW, Sort.RELEASE_OLD) || it == model.sort }.forEach { value ->
                            val on = model.sort == value
                            DropdownMenuItem(text = { Text(value.label, color = if (on) Accent else Color.White) }, leadingIcon = { Icon(Icons.Outlined.Check, null, Modifier.alpha(if (on) 1f else 0f), tint = Accent) }, onClick = { model.sort = value; sortMenu = false })
                        }
                    }
                }
                if (model.listFiltered) FilterChip(model.list.label, active = true, clear = true, icon = model.list.icon(true)) { model.list = SavedList.ALL }
                if (viewingArtist && folder.isNotEmpty()) FilterChip(folder, active = true, clear = true, icon = Icons.Filled.Folder) { model.folder = ""; model.subfolder = "" }
            }
            if (categoryMenu) CategoryPicker(model, results.categories) { categoryMenu = false }
            if (folderPicker) FolderPicker(model, results.folderScope) { folderPicker = false }
            BoxWithConstraints(Modifier.fillMaxSize()) {
                val columns = maxOf(2, ((maxWidth - 32.dp) / 240.dp).toInt())
                if ((model.loading && model.movies.isEmpty()) || (!results.ready && filtered.isEmpty())) PlaceholderGrid(columns)
                else if (filtered.isEmpty()) EmptyState(model.emptyTitle, emptyIcon(model), model.clearLabel) { model.clearFilters() }
                else key(folder, model.subfolder, model.list, model.sort, model.category, artist) { FilmGrid(model, filtered, columns) }
            }
        }
    }
}

private fun emptyIcon(model: LibraryModel): ImageVector = when {
    model.clearLabel != null -> if (model.search.isNotEmpty() && model.clearLabel == "Clear Search") Icons.Outlined.Search else Icons.Outlined.FilterList
    model.artist.isNotEmpty() && model.list == SavedList.ALL -> Icons.Outlined.People
    model.list == SavedList.ALL -> if (model.folder.isEmpty()) Icons.Outlined.Movie else Icons.Outlined.Folder
    else -> model.list.icon(false)
}

@Composable
private fun FilmGrid(model: LibraryModel, films: List<Movie>, columns: Int) {
    val state = rememberLazyGridState()
    val context = LocalContext.current
    LaunchedEffect(state, films, columns) {
        snapshotFlow { state.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: -1 }.collectLatest { last ->
            if (last < 0) return@collectLatest
            delay(150)
            films.subList((last + 1).coerceAtMost(films.size), (last + 1 + minOf(16, columns * 2)).coerceAtMost(films.size)).forEach { movie ->
                context.imageLoader.enqueue(coverRequest(context, model, movie))
            }
        }
    }
    LazyVerticalGrid(GridCells.Fixed(columns), state = state, contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 24.dp),
        horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(18.dp), modifier = Modifier.testTag("film-grid")) {
        items(films, key = { it.id }) { movie -> FilmTile(model, movie, model.marks[movie.id] ?: Marks()) }
    }
}

@Composable
private fun PlaceholderGrid(columns: Int) {
    LazyVerticalGrid(GridCells.Fixed(columns), contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 6.dp), horizontalArrangement = Arrangement.spacedBy(14.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp), userScrollEnabled = false, modifier = Modifier.clearAndSetSemantics { }) {
        items(columns * 6) {
            Column {
                Box(Modifier.fillMaxWidth().aspectRatio(16f / 9).clip(RoundedCornerShape(8.dp)).background(Color.White.copy(alpha = 0.06f)))
                Box(Modifier.padding(top = 10.dp).size(120.dp, 10.dp).clip(RoundedCornerShape(3.dp)).background(Color.White.copy(alpha = 0.06f)))
                Box(Modifier.padding(top = 8.dp).size(84.dp, 8.dp).clip(RoundedCornerShape(3.dp)).background(Color.White.copy(alpha = 0.04f)))
            }
        }
    }
}

@Composable
private fun EmptyState(title: String, icon: ImageVector, action: String?, onAction: () -> Unit) {
    Column(Modifier.fillMaxSize().padding(bottom = 60.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Icon(icon, null, Modifier.size(40.dp), tint = Secondary)
        Text(title, Modifier.padding(top = 12.dp, start = 24.dp, end = 24.dp), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (action != null) FilterChip(action, Modifier.padding(top = 14.dp).testTag("clear-filters")) { onAction() }
    }
}

@Composable
private fun QuietButton(onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true, content: @Composable RowScope.() -> Unit) {
    Row(modifier.clip(RoundedCornerShape(7.dp)).clickable(enabled = enabled, onClick = onClick, role = Role.Button).semantics { if (!enabled) disabled() }
        .alpha(if (enabled) 1f else 0.4f).heightIn(min = 40.dp).padding(horizontal = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        CompositionLocalProvider(LocalContentColor provides Color.White) { content() }
    }
}

@Composable
private fun FilterChip(title: String, modifier: Modifier = Modifier, active: Boolean = false, menu: Boolean = false, clear: Boolean = false, icon: ImageVector? = null, onClick: () -> Unit) {
    val color = if (active) Accent else Color.White
    Row(modifier.height(34.dp).clip(RoundedCornerShape(7.dp)).background(if (active) Accent.copy(alpha = 0.15f) else if (menu) Color.Transparent else Color.White.copy(alpha = 0.08f))
        .clickable(onClick = onClick, role = Role.Button).padding(horizontal = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        icon?.let { Icon(it, null, Modifier.size(15.dp), tint = color); Spacer(Modifier.width(6.dp)) }
        Text(title, Modifier.widthIn(max = 200.dp), color = color, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (clear) { Spacer(Modifier.width(6.dp)); Icon(Icons.Outlined.Close, "Clear $title", Modifier.size(12.dp), tint = color) }
        if (menu) { Spacer(Modifier.width(4.dp)); Icon(Icons.Outlined.KeyboardArrowDown, null, Modifier.size(16.dp), tint = if (active) Accent else Secondary) }
    }
}

@Composable
private fun SearchField(value: String, onChange: (String) -> Unit, prompt: String, modifier: Modifier = Modifier) {
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    val shape = RoundedCornerShape(8.dp)
    BasicTextField(value, onChange, modifier, singleLine = true, interactionSource = interaction, cursorBrush = SolidColor(Accent),
        textStyle = TextStyle(color = Color.White, fontSize = 15.sp, lineHeight = 20.sp),
        decorationBox = { field ->
            Row(Modifier.height(42.dp).clip(shape).background(Color.White.copy(alpha = 0.07f)).then(if (focused) Modifier.border(1.5.dp, Accent, shape) else Modifier).padding(start = 12.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.Search, null, Modifier.size(18.dp), tint = Secondary); Spacer(Modifier.width(8.dp))
                Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty()) Text(prompt, color = Color.White.copy(alpha = 0.6f), fontSize = 15.sp, lineHeight = 20.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    field()
                }
                if (value.isNotEmpty()) IconButton(onClick = { onChange("") }, Modifier.size(42.dp)) { Icon(Icons.Filled.Cancel, "Clear search", Modifier.size(18.dp), tint = Secondary) }
                else Spacer(Modifier.width(12.dp))
            }
        })
}

@Composable
private fun PickerDialog(close: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = close) {
        Surface(Modifier.fillMaxWidth().fillMaxHeight(0.8f), color = Raised, contentColor = Color.White, shape = RoundedCornerShape(12.dp)) { Column(Modifier.padding(16.dp), content = content) }
    }
}

@Composable
private fun PickerRow(title: String, count: Int, selected: Boolean, modifier: Modifier = Modifier, multiple: Boolean = false, nested: Boolean = false, check: Boolean = true, onClick: () -> Unit) {
    Row(modifier.fillMaxWidth().heightIn(min = 44.dp).clip(RoundedCornerShape(7.dp)).clickable(onClick = onClick).semantics { this.selected = selected }.padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (check) {
            Icon(if (multiple) (if (selected) Icons.Filled.CheckBox else Icons.Outlined.CheckBoxOutlineBlank) else Icons.Outlined.Check, null,
                Modifier.size(18.dp).alpha(if (multiple || selected) 1f else 0f), tint = if (selected) Accent else Secondary)
            Spacer(Modifier.width(10.dp))
        }
        Text(title, Modifier.weight(1f), color = if (selected) Accent else Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text("$count", color = Secondary, fontSize = 12.sp, style = TextStyle(fontFeatureSettings = "tnum"))
        Icon(Icons.Outlined.ChevronRight, null, Modifier.size(18.dp).alpha(if (nested) 1f else 0f), tint = Secondary)
    }
}

@Composable
private fun CategoryPicker(model: LibraryModel, options: List<CategoryOption>, close: () -> Unit) {
    var search by remember { mutableStateOf("") }
    PickerDialog(close) {
        SearchField(search, { search = it }, "Search categories", Modifier.fillMaxWidth().testTag("category-search"))
        Row(Modifier.fillMaxWidth().padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Categories", Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
            FilterChip("Clear") { model.category = emptySet() }
        }
        val visible = options.filter { search.isBlank() || it.name.contains(search.trim(), true) }
        LazyColumn(Modifier.weight(1f).padding(top = 6.dp)) {
            items(visible, key = { it.key }) { option ->
                val on = option.key in model.category
                PickerRow(option.name, option.count, on, Modifier.testTag("category-${option.key}"), multiple = true) { model.category = if (on) model.category - option.key else model.category + option.key }
            }
        }
        if (visible.isEmpty()) Text(if (search.isBlank()) "No categories" else "No matching categories", Modifier.padding(8.dp), color = Secondary)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) { TextButton(onClick = close) { Text("Done") } }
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
    val showsAll = search.isBlank() && level != root
    val check = showsAll && level == current || options.any { it.path == current }
    PickerDialog(close) {
        SearchField(search, { search = it }, "Search subfolders", Modifier.fillMaxWidth().testTag("folder-search"))
        Row(Modifier.fillMaxWidth().padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (showsAll) Row(Modifier.weight(1f).clip(RoundedCornerShape(7.dp)).clickable { model.subfolder = parentFolder(level, root) }.heightIn(min = 40.dp).testTag("subfolder-up"), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.ChevronLeft, "Up"); Spacer(Modifier.width(4.dp))
                Text(parentFolder(level, root).let { if (it.isEmpty()) root else folderDisplay(it, root, model.folderTitles) }, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            } else Text("Subfolders", Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
            FilterChip("Clear", Modifier.testTag("all-subfolders")) { model.subfolder = ""; close() }
        }
        LazyColumn(Modifier.weight(1f).padding(top = 6.dp)) {
            if (showsAll) item {
                PickerRow("All in ${folderLeaf(level, model.folderTitles)}", scope.count { it.folder == level || it.folder.startsWith("$level/") }, level == current, Modifier.testTag("subfolder-show-all"), check = check) { model.subfolder = level; close() }
            }
            items(options, key = { it.path }) { option ->
                PickerRow(option.name, option.count, option.path == current, Modifier.testTag("folder-${option.name}"), nested = option.nested, check = check) { model.subfolder = option.path; search = ""; if (!option.nested) close() }
            }
        }
        if (options.isEmpty()) Text(if (search.isBlank()) "No subfolders" else "No matching subfolders", Modifier.padding(8.dp), color = Secondary)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) { TextButton(onClick = close) { Text("Done") } }
    }
}

@Composable
internal fun ArtistPortrait(model: LibraryModel, name: String, modifier: Modifier = Modifier, initials: androidx.compose.ui.unit.TextUnit = 26.sp) {
    val hue = remember(name) { name.fold(0) { acc, c -> (acc * 31 + c.code) % 360 }.toFloat() }
    Box(modifier.background(Color.hsv(hue, 0.28f, 0.36f)), contentAlignment = Alignment.Center) {
        Text(name.split(" ").filter { it.isNotEmpty() }.take(2).joinToString("") { it.take(1) }, color = Color.White.copy(alpha = 0.8f), fontSize = initials, fontWeight = FontWeight.SemiBold)
        model.artistPhotos[name]?.let { AsyncImage(ImageRequest.Builder(LocalContext.current).data(model.url(it)).crossfade(false).build(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
    }
}

private fun coverRequest(context: android.content.Context, model: LibraryModel, movie: Movie) =
    ImageRequest.Builder(context).data(model.url(movie.thumbnail) + "?quality=cover&width=480").size(480, 270).build()

@Composable
private fun Cover(model: LibraryModel, movie: Movie, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    Box(modifier.aspectRatio(16f / 9).background(Color.White.copy(alpha = 0.06f)), contentAlignment = Alignment.Center) {
        Icon(Icons.Outlined.Movie, null, Modifier.size(24.dp), tint = Color.White.copy(alpha = 0.28f))
        AsyncImage(remember(movie.id) { coverRequest(context, model, movie) }, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    }
}

@Composable
private fun Badge(text: String) {
    Text(text, Modifier.background(Plate, RoundedCornerShape(4.dp)).border(1.dp, Color.White.copy(alpha = 0.1f), RoundedCornerShape(4.dp)).padding(horizontal = 5.dp, vertical = 2.dp),
        color = Color.White, fontSize = 11.sp, lineHeight = 13.sp, fontWeight = FontWeight.SemiBold, style = TextStyle(fontFeatureSettings = "tnum"))
}

@Composable
private fun MarkPlate(icon: ImageVector, label: String) {
    Box(Modifier.size(22.dp).background(Plate, RoundedCornerShape(5.dp)), contentAlignment = Alignment.Center) { Icon(icon, label, Modifier.size(13.dp), tint = Accent) }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FilmTile(model: LibraryModel, movie: Movie, marks: Marks) {
    val position = model.positions[movie.id]
    val resumes = (position?.resume ?: 0.0) > 0
    val remaining = if (model.list == SavedList.CONTINUING && resumes) position?.remaining else null
    var menu by remember { mutableStateOf(false) }
    Box {
        Column(Modifier.clip(RoundedCornerShape(8.dp)).combinedClickable(onClick = { model.open(movie) }, onLongClick = { menu = true }, onLongClickLabel = "Marks").testTag("movie-${movie.id}")) {
            Box(Modifier.clip(RoundedCornerShape(8.dp)).border(1.dp, Color.White.copy(alpha = 0.06f), RoundedCornerShape(8.dp))) {
                Cover(model, movie, Modifier.fillMaxWidth())
                Row(Modifier.align(Alignment.TopStart).padding(8.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (marks.favorite) MarkPlate(Icons.Filled.Favorite, "Favorite")
                    if (marks.watchLater && !(model.list == SavedList.CONTINUING && resumes)) MarkPlate(Icons.Filled.Schedule, "Watch Later")
                    if (marks.watched) MarkPlate(Icons.Filled.CheckCircle, "Watched")
                }
                Row(Modifier.align(Alignment.BottomEnd).padding(8.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (movie.english) Badge("CC")
                    (remaining ?: if (movie.duration > 0) "${(movie.duration / 60).toInt().coerceAtLeast(1)}m" else null)?.let { Badge(it) }
                }
                if (position != null && position.fraction > 0) FilmProgress(position, Modifier.align(Alignment.BottomCenter))
            }
            Text(movie.displayTitle, Modifier.padding(top = 8.dp), fontSize = 13.sp, lineHeight = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(movie.byline(model.artist), Modifier.padding(top = 3.dp), fontSize = 12.sp, color = Secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        DropdownMenu(menu, { menu = false }, containerColor = Raised) {
            listOf(Triple("favorite", "Favorite", Icons.Filled.Favorite), Triple("watchLater", "Watch Later", Icons.Filled.Schedule), Triple("watched", "Watched", Icons.Filled.CheckCircle)).forEach { (field, label, icon) ->
                val on = marks.get(field)
                DropdownMenuItem(text = { Text(label, color = if (on) Accent else Color.White) }, leadingIcon = { Icon(icon, null, tint = if (on) Accent else Secondary) }, onClick = { model.toggle(movie, field); menu = false })
            }
        }
    }
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
private fun QuickLook(model: LibraryModel, movie: Movie, candidates: List<Movie>, close: () -> Unit, play: () -> Unit) {
    val context = LocalContext.current
    var moment by remember { mutableIntStateOf(0) }; var previewRequest by remember { mutableIntStateOf(0) }
    var previewError by remember { mutableStateOf(false) }; var loading by remember { mutableStateOf(true) }
    var playing by remember { mutableStateOf(false) }; var ended by remember { mutableStateOf(false) }; var muted by remember { mutableStateOf(false) }
    var prepared by remember { mutableStateOf(false) }
    val preview = remember(movie.id) { ExoPlayer.Builder(context).build().apply { volume = 0.4f } }
    val lifecycle = LocalLifecycleOwner.current
    DisposableEffect(preview, lifecycle) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) preview.pause() }
        val listener = object : Player.Listener {
            override fun onRenderedFirstFrame() { loading = false }
            override fun onIsPlayingChanged(isPlaying: Boolean) { playing = isPlaying }
            override fun onPlaybackStateChanged(state: Int) { if (state == Player.STATE_ENDED) ended = true }
            override fun onPlayerError(error: PlaybackException) { loading = false; previewError = true }
        }
        lifecycle.lifecycle.addObserver(observer); preview.addListener(listener)
        onDispose { lifecycle.lifecycle.removeObserver(observer); preview.removeListener(listener); preview.release() }
    }
    LaunchedEffect(movie.id, moment, previewRequest) {
        preview.pause(); loading = true; previewError = false; ended = false
        try {
            val response = model.request("/api/preview", JSONObject().put("id", movie.id).put("moment", moment)); ensureActive()
            withContext(Dispatchers.Main.immediate) { preview.setMediaItem(MediaItem.fromUri(model.url(response.getString("preview")))); preview.prepare(); preview.play(); prepared = true }
        } catch (e: Exception) { if (e is CancellationException) throw e; loading = false; previewError = true }
    }
    LaunchedEffect(movie.id, loading, moment) {
        if (!loading && !previewError && moment == 0) runCatching { model.request("/api/preview", JSONObject().put("id", movie.id).put("moment", 1)) }
    }
    val resumeAt = model.position(movie.id)
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.padding(12.dp).widthIn(max = 1080.dp).fillMaxWidth().fillMaxHeight(0.94f), color = Raised, contentColor = Color.White, shape = RoundedCornerShape(12.dp)) {
            BoxWithConstraints {
                val wide = maxWidth >= 720.dp
                val previewColumn: @Composable (Modifier) -> Unit = { modifier ->
                    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Box(Modifier.fillMaxWidth().aspectRatio(16f / 9).clip(RoundedCornerShape(8.dp)).background(Color.Black), contentAlignment = Alignment.Center) {
                            Cover(model, movie, Modifier.fillMaxWidth())
                            if (prepared) AndroidView(factory = { PlayerView(it).apply { player = preview; useController = false; setShutterBackgroundColor(android.graphics.Color.TRANSPARENT) } }, modifier = Modifier.fillMaxSize().alpha(if (loading) 0f else 1f))
                            if (loading && !previewError) Box(Modifier.background(Color.Black.copy(alpha = 0.72f), RoundedCornerShape(10.dp)).padding(12.dp)) { CircularProgressIndicator(Modifier.size(22.dp), color = Color.White, strokeWidth = 2.dp) }
                            if (previewError) Column(Modifier.background(Color.Black.copy(alpha = 0.8f), RoundedCornerShape(8.dp)).padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text("Couldn’t load preview", fontSize = 14.sp)
                                PrimaryButton("Try Again", null) { previewRequest++ }
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            IconButton(onClick = { if (ended) { preview.seekTo(0); preview.play(); ended = false } else if (playing) preview.pause() else preview.play() }, enabled = prepared && !loading) {
                                Icon(if (ended) Icons.Filled.Replay else if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (ended) "Replay" else if (playing) "Pause preview" else "Play preview")
                            }
                            MomentLine(movie.duration, moment, Modifier.weight(1f)) { moment = it; previewRequest++ }
                            IconButton(onClick = { muted = !muted; preview.volume = if (muted) 0f else 0.4f }) { Icon(if (muted) Icons.Filled.VolumeOff else Icons.Filled.VolumeUp, if (muted) "Unmute" else "Mute", tint = Secondary) }
                        }
                    }
                }
                val details: @Composable (Modifier) -> Unit = { modifier ->
                    Column(modifier, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            SelectionContainer { Text(movie.displayTitle, Modifier.padding(end = if (wide) 36.dp else 0.dp), fontSize = 24.sp, lineHeight = 29.sp, fontWeight = FontWeight.Bold) }
                            Text(listOf(movie.facts, if (movie.english) "English subtitles" else "").filter { it.isNotEmpty() }.joinToString(", "), color = Secondary, fontSize = 14.sp)
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                            PrimaryButton(if (resumeAt > 0) "Resume from ${timestamp(resumeAt)}" else "Play", Icons.Filled.PlayArrow, Modifier.testTag("play-film")) { preview.pause(); play() }
                            if (model.picking) QuietButton({ model.pick(candidates) }, Modifier.testTag("pick-again"), enabled = candidates.any { model.marks[it.id]?.watched != true }) {
                                Icon(Icons.Outlined.Shuffle, null, Modifier.size(17.dp)); Spacer(Modifier.width(6.dp)); Text("Pick Again", fontSize = 14.sp)
                            }
                            else if (resumeAt > 0) model.positions[movie.id]?.let { position ->
                                Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                                    Text(position.remaining, color = Secondary, fontSize = 12.sp, style = TextStyle(fontFeatureSettings = "tnum"))
                                    Box(Modifier.width(96.dp).height(3.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.18f))) { Box(Modifier.fillMaxHeight().width(maxOf(4.dp, 96.dp * position.fraction)).background(Accent)) }
                                }
                            }
                        }
                        Row(Modifier.offset(x = (-8).dp)) {
                            listOf(Triple("favorite", "Favorite", Icons.Outlined.FavoriteBorder to Icons.Filled.Favorite), Triple("watchLater", "Watch Later", Icons.Outlined.Schedule to Icons.Filled.Schedule), Triple("watched", "Watched", Icons.Outlined.CheckCircle to Icons.Filled.CheckCircle)).forEach { (field, label, icons) ->
                                val on = (model.marks[movie.id] ?: Marks()).get(field)
                                Row(Modifier.clip(RoundedCornerShape(7.dp)).clickable { model.toggle(movie, field) }.heightIn(min = 40.dp).padding(horizontal = 8.dp).testTag("mark-$field").semantics(mergeDescendants = true) { stateDescription = if (on) "On" else "Off" }, verticalAlignment = Alignment.CenterVertically) {
                                    Icon(if (on) icons.second else icons.first, null, Modifier.size(17.dp), tint = if (on) Accent else Color.White); Spacer(Modifier.width(6.dp))
                                    Text(label, fontSize = 13.sp, fontWeight = FontWeight.Medium, color = if (on) Accent else Color.White)
                                }
                            }
                        }
                        if (movie.description.isNotBlank() && movie.description != "null") SelectionContainer { Text(movie.description, fontSize = 14.sp, lineHeight = 21.sp, color = Color.White.copy(alpha = 0.88f)) }
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            model.nextPart(movie)?.let { next -> MetaRow("Next part") { Box(Modifier.clickable { model.open(next) }.heightIn(min = 32.dp).testTag("film-next-part"), contentAlignment = Alignment.CenterStart) { LinkText(next.displayTitle) } } }
                            if (movie.artists.isNotEmpty()) MetaRow("Artists") {
                                FlowRow(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    movie.artists.forEachIndexed { index, name ->
                                        Row(Modifier.padding(end = 10.dp).clickable { model.chooseCast(name) }.heightIn(min = 32.dp).testTag("cast-$index"), verticalAlignment = Alignment.CenterVertically) {
                                            ArtistPortrait(model, name, Modifier.size(22.dp).clip(CircleShape), 9.sp); Spacer(Modifier.width(6.dp)); LinkText(name + if (index < movie.artists.lastIndex) "," else "")
                                        }
                                    }
                                }
                            }
                            movie.folder.removePrefix(model.folder).trimStart('/').takeIf { it.isNotEmpty() }?.let {
                                MetaRow("Folder") { Box(Modifier.clickable { model.showFolder(movie) }.heightIn(min = 32.dp).testTag("film-folder"), contentAlignment = Alignment.CenterStart) { LinkText(folderDisplay(model.folderHome(movie), model.folder, model.folderTitles)) } }
                            }
                            if (movie.studio.isNotEmpty()) MetaRow("Studio") { Box(Modifier.clickable { model.chooseStudio(movie.studio) }.heightIn(min = 32.dp).testTag("film-studio"), contentAlignment = Alignment.CenterStart) { LinkText(movie.studio) } }
                            if (movie.categories.isNotEmpty()) MetaRow("Categories") {
                                FlowRow {
                                    movie.categories.forEachIndexed { index, name ->
                                        Box(Modifier.padding(end = 8.dp).clickable { model.chooseCategory(name) }.heightIn(min = 32.dp).testTag("category-$index"), contentAlignment = Alignment.CenterStart) { LinkText(name + if (index < movie.categories.lastIndex) "," else "") }
                                    }
                                }
                            }
                            if (movie.release.isNotEmpty()) MetaRow("Released") { Text(releaseDate(movie.release), fontSize = 14.sp, modifier = Modifier.heightIn(min = 32.dp).wrapContentHeight(Alignment.CenterVertically)) }
                        }
                        FileInfo(movie)
                    }
                }
                Box {
                    if (wide) Row(Modifier.fillMaxSize().padding(24.dp), horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                        previewColumn(Modifier.weight(0.57f))
                        details(Modifier.weight(0.43f).verticalScroll(rememberScrollState()))
                    } else Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp).padding(top = 56.dp, bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
                        previewColumn(Modifier.fillMaxWidth()); details(Modifier.fillMaxWidth())
                    }
                    IconButton(onClick = close, modifier = Modifier.align(Alignment.TopEnd).padding(top = 8.dp, end = 8.dp)) {
                        Box(Modifier.size(30.dp).background(Color.White.copy(alpha = 0.08f), CircleShape), contentAlignment = Alignment.Center) { Icon(Icons.Outlined.Close, "Close", Modifier.size(15.dp), tint = Secondary) }
                    }
                }
            }
        }
    }
}

@Composable
private fun MetaRow(label: String, content: @Composable () -> Unit) {
    Row {
        Text(label, Modifier.width(92.dp).heightIn(min = 32.dp).wrapContentHeight(Alignment.CenterVertically), color = Secondary, fontSize = 14.sp)
        Box(Modifier.weight(1f)) { content() }
    }
}

@Composable
private fun LinkText(text: String) = Text(text, fontSize = 14.sp, textDecoration = TextDecoration.Underline)

@Composable
private fun FileInfo(movie: Movie) {
    var open by remember { mutableStateOf(false) }
    val context = LocalContext.current
    Column {
        Row(Modifier.clip(RoundedCornerShape(7.dp)).clickable { open = !open }.heightIn(min = 36.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(if (open) Icons.Outlined.KeyboardArrowDown else Icons.Outlined.ChevronRight, null, Modifier.size(16.dp), tint = Secondary); Spacer(Modifier.width(4.dp))
            Text("File Info", color = Secondary, fontSize = 14.sp)
        }
        if (open) SelectionContainer {
            Column(Modifier.padding(start = 20.dp, top = 4.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(movie.relativePath, color = Secondary, fontSize = 12.sp)
                Text(android.text.format.Formatter.formatFileSize(context, movie.size.toLong()), color = Secondary, fontSize = 12.sp)
            }
        }
    }
}

private fun releaseDate(value: String): String = runCatching {
    java.time.LocalDate.parse(value.take(10)).format(java.time.format.DateTimeFormatter.ofLocalizedDate(java.time.format.FormatStyle.LONG))
}.getOrDefault(value)

@Composable
private fun PrimaryButton(title: String, icon: ImageVector?, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Row(modifier.height(44.dp).clip(RoundedCornerShape(8.dp)).background(Accent).clickable(onClick = onClick, role = Role.Button).padding(horizontal = 18.dp), verticalAlignment = Alignment.CenterVertically) {
        icon?.let { Icon(it, null, Modifier.size(18.dp), tint = Color.Black); Spacer(Modifier.width(6.dp)) }
        Text(title, color = Color.Black, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

@Composable
private fun MomentLine(duration: Double, active: Int, modifier: Modifier = Modifier, choose: (Int) -> Unit) {
    BoxWithConstraints(modifier.height(44.dp)) {
        val width = maxWidth
        Box(Modifier.padding(top = 21.dp).fillMaxWidth().height(2.dp).background(Color.White.copy(alpha = 0.14f), CircleShape))
        listOf(0.12, 0.5, 0.78).forEachIndexed { index, fraction ->
            val seconds = (duration * fraction).coerceIn(0.0, (duration - 6).coerceAtLeast(0.0))
            val center = (width * (if (duration > 0) (seconds / duration).toFloat() else fraction.toFloat())).coerceIn(28.dp, (width - 28.dp).coerceAtLeast(28.dp))
            val on = active == index
            Column(Modifier.offset(x = center - 28.dp).width(56.dp).fillMaxHeight().clip(RoundedCornerShape(5.dp)).clickable { choose(index) }.padding(top = 8.dp).testTag("preview-moment-$index")
                .semantics { selected = on }, horizontalAlignment = Alignment.CenterHorizontally) {
                Box(Modifier.size(2.dp, 13.dp).background(if (on) Accent else Color.White.copy(alpha = 0.55f), RoundedCornerShape(1.dp)))
                Text(timestamp(seconds), Modifier.padding(top = 3.dp), color = if (on) Accent else Secondary, fontSize = 11.sp, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium, style = TextStyle(fontFeatureSettings = "tnum"))
            }
        }
    }
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun NativePlayer(model: LibraryModel, movie: Movie, close: () -> Unit) {
    val context = LocalContext.current; val scope = rememberCoroutineScope()
    var attempt by remember { mutableIntStateOf(0) }
    val session = remember(movie.id, attempt) { PlaybackSession(context, movie, model, scope) }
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
    val show = controls && session.error == null
    val duration = session.media?.duration ?: movie.duration
    val shown = scrub?.toDouble() ?: session.position
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        CompositionLocalProvider(LocalContentColor provides Color.White) {
            LaunchedEffect(Unit) { keyboardFocus.requestFocus() }
            Box(Modifier.fillMaxSize().background(Color.Black).focusRequester(keyboardFocus)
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
                AndroidView(factory = { PlayerView(it).apply { player = session.player; useController = false } }, update = { it.player = session.player; it.keepScreenOn = !session.paused; it.subtitleView?.setBottomPaddingFraction(if (show) 0.22f else 0.08f) }, modifier = Modifier.fillMaxSize().safeDrawingPadding())
                Box(Modifier.matchParentSize().testTag("player-gestures").pointerInput(session) {
                    detectTapGestures(
                        onTap = { controls = !controls; reveal++ },
                        onDoubleTap = { point -> session.seek(session.position + if (point.x < size.width / 2f) -5 else 5) }
                    )
                }.semantics { onClick(label = "Show playback controls") { controls = true; reveal++; true } })
                if (session.error == null && session.loading) Row(Modifier.align(Alignment.Center).background(Color.Black.copy(alpha = 0.75f), RoundedCornerShape(8.dp)).padding(horizontal = 14.dp, vertical = 10.dp).testTag("player-loading"), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(16.dp), color = Color.White, strokeWidth = 2.dp); Spacer(Modifier.width(10.dp))
                    Text(if (session.videoReady) "Buffering…" else "Opening film…", fontSize = 14.sp)
                }
                session.error?.let {
                    Column(Modifier.align(Alignment.Center).padding(24.dp).background(Raised, RoundedCornerShape(12.dp)).border(1.dp, Color.White.copy(alpha = 0.08f), RoundedCornerShape(12.dp)).padding(24.dp).testTag("player-error"),
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(movie.displayTitle, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(it, color = Secondary, fontSize = 14.sp)
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            FilterChip("Close", Modifier.height(44.dp)) { close() }
                            PrimaryButton("Try Again", null) { attempt++ }
                        }
                    }
                }
                model.nextPart(movie)?.takeIf { session.completed && session.error == null }?.let { next ->
                    Column(Modifier.align(Alignment.Center).padding(24.dp).widthIn(max = 420.dp).background(Raised, RoundedCornerShape(12.dp)).border(1.dp, Color.White.copy(alpha = 0.08f), RoundedCornerShape(12.dp)).padding(24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        Text(next.displayTitle, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                        PrimaryButton("Next Part", Icons.Filled.SkipNext, Modifier.testTag("player-next-part")) { model.playing = next }
                    }
                }
                if (show) {
                    Column(Modifier.fillMaxSize()) {
                        Row(Modifier.fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.75f), Color.Transparent))).safeDrawingPadding().padding(start = 4.dp, end = 4.dp, top = 4.dp, bottom = 24.dp), verticalAlignment = Alignment.CenterVertically) {
                            IconButton(onClick = close) { Icon(Icons.Outlined.ArrowBack, "Back to library") }
                            Spacer(Modifier.weight(1f))
                            session.media?.notice?.let { Text(it, Modifier.padding(end = 8.dp).background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(7.dp)).padding(horizontal = 10.dp, vertical = 6.dp), fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                        }
                        Spacer(Modifier.weight(1f))
                        Column(Modifier.fillMaxWidth().background(Brush.verticalGradient(0f to Color.Transparent, 0.45f to Color.Black.copy(alpha = 0.55f), 1f to Color.Black.copy(alpha = 0.9f))).safeDrawingPadding().padding(start = 16.dp, end = 16.dp, top = 40.dp, bottom = 8.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(timestamp(shown), Modifier.widthIn(min = if (duration >= 3600) 54.dp else 38.dp).testTag("playback-time"), fontSize = 12.sp, fontWeight = FontWeight.Medium, style = TextStyle(fontFeatureSettings = "tnum"))
                                val sliderColors = SliderDefaults.colors(thumbColor = Accent, activeTrackColor = Accent, inactiveTrackColor = Color.White.copy(alpha = 0.25f))
                                val sliderInteraction = remember { MutableInteractionSource() }
                                Slider(value = scrub ?: session.position.toFloat(), onValueChange = { scrub = it; reveal++ }, onValueChangeFinished = { scrub?.let { session.seek(it.toDouble()) }; scrub = null },
                                    valueRange = 0f..maxOf(1f, duration.toFloat()), modifier = Modifier.weight(1f).padding(horizontal = 8.dp).testTag("playback-position"), colors = sliderColors, interactionSource = sliderInteraction,
                                    thumb = { SliderDefaults.Thumb(sliderInteraction, colors = sliderColors, thumbSize = androidx.compose.ui.unit.DpSize(14.dp, 14.dp), modifier = Modifier.background(Accent, CircleShape)) },
                                    track = { SliderDefaults.Track(it, Modifier.height(4.dp), colors = sliderColors, drawStopIndicator = null, thumbTrackGapSize = 0.dp) })
                                Text("−" + timestamp((duration - shown).coerceAtLeast(0.0)), Modifier.widthIn(min = if (duration >= 3600) 60.dp else 44.dp).testTag("playback-remaining"), fontSize = 12.sp, fontWeight = FontWeight.Medium, textAlign = androidx.compose.ui.text.style.TextAlign.End, style = TextStyle(fontFeatureSettings = "tnum"))
                            }
                            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                IconButton(onClick = { session.toggle(); reveal++ }, modifier = Modifier.testTag("player-toggle")) { Icon(if (session.paused) Icons.Filled.PlayArrow else Icons.Filled.Pause, if (session.paused) "Play" else "Pause") }
                                IconButton(onClick = { session.seek(session.position - 5); reveal++ }) { Icon(Icons.Outlined.Replay5, "Back 5 seconds") }
                                IconButton(onClick = { session.seek(session.position + 5); reveal++ }) { Icon(Icons.Outlined.Forward5, "Forward 5 seconds") }
                                Row(Modifier.weight(1f).padding(horizontal = 8.dp), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                                    Text(movie.displayTitle, Modifier.weight(1f, fill = false), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    if (movie.release.length >= 4) Text(movie.release.take(4), Modifier.padding(start = 8.dp), color = Color.White.copy(alpha = 0.6f), fontSize = 13.sp)
                                }
                                IconButton(onClick = { description = true; controls = true; reveal++ }) { Icon(Icons.Outlined.Info, "Movie Description") }
                                Box {
                                    IconButton(onClick = { tracks = true; controls = true; reveal++ }) { Icon(if (session.subtitle != "off") Icons.Filled.ClosedCaption else Icons.Outlined.ClosedCaption, "Audio and subtitles") }
                                    DropdownMenu(tracks, { tracks = false }, containerColor = Raised) {
                                        val media = session.media
                                        if (!media?.audioTracks.isNullOrEmpty()) Text("Audio", Modifier.padding(horizontal = 16.dp, vertical = 6.dp), color = Secondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                        media?.audioTracks?.forEach { track -> TrackItem(track.title, media.audio == track.id) { session.selectAudio(track.id); tracks = false } }
                                        Text("Subtitles", Modifier.padding(start = 16.dp, end = 16.dp, top = 10.dp, bottom = 6.dp), color = Secondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                        TrackItem("Subtitles off", session.subtitle == "off") { session.selectSubtitle("off"); tracks = false }
                                        media?.subtitles?.forEach { track -> TrackItem(track.title, session.subtitle == track.id) { session.selectSubtitle(track.id); tracks = false } }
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
        Surface(Modifier.widthIn(max = 420.dp).fillMaxWidth().heightIn(max = 480.dp), color = Raised, contentColor = Color.White, shape = RoundedCornerShape(12.dp)) {
            Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(verticalAlignment = Alignment.Top) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(movie.displayTitle, fontSize = 22.sp, fontWeight = FontWeight.Bold)
                        if (movie.facts.isNotEmpty()) Text(movie.facts, color = Secondary, fontSize = 14.sp)
                    }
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
private fun TrackItem(title: String, selected: Boolean, onClick: () -> Unit) {
    DropdownMenuItem(text = { Text(title, color = if (selected) Accent else Color.White) }, leadingIcon = { Icon(Icons.Outlined.Check, null, Modifier.alpha(if (selected) 1f else 0f), tint = Accent) }, onClick = onClick)
}

@Composable
private fun ServerSettings(model: LibraryModel, close: () -> Unit) {
    var address by remember { mutableStateOf(model.server) }; var invalid by remember { mutableStateOf(false) }
    AlertDialog(onDismissRequest = close, containerColor = Raised, title = { Text("Server") }, text = { OutlinedTextField(address, { address = it; invalid = false }, label = { Text("Server address") }, isError = invalid, singleLine = true) }, confirmButton = { TextButton(onClick = {
        val uri = android.net.Uri.parse(address.trim())
        if (uri.scheme !in listOf("http", "https") || uri.host.isNullOrEmpty()) invalid = true else { model.configure(address); close() }
    }) { Text("Connect") } }, dismissButton = { TextButton(onClick = close) { Text("Cancel", color = Color.White) } })
}

@Composable
internal fun FilmProgress(position: Position, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().height(3.dp).background(Color.White.copy(alpha = 0.22f))) {
        Box(Modifier.fillMaxWidth(position.fraction).widthIn(min = 7.dp).fillMaxHeight().background(Accent))
    }
}
