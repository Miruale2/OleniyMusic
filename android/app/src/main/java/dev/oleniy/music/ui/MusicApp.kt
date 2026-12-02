@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
package dev.oleniy.music.ui

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.DrawableRes
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import coil.compose.AsyncImage
import coil.request.ImageRequest
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.compose.*
import dev.oleniy.music.R
import dev.oleniy.music.data.*
import dev.oleniy.music.playback.PlaybackState
import androidx.media3.common.Player
import dev.oleniy.music.stats.Statistics
import dev.oleniy.music.MusicApplication
import dev.oleniy.music.artwork.ArtworkQuery
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import java.util.Locale

private val DarkPalette = darkColorScheme(
    primary = Color(0xFFBAC7FF), onPrimary = Color(0xFF20305F), primaryContainer = Color(0xFF354577),
    secondary = Color(0xFFCBC3E9), onSecondary = Color(0xFF322D48), secondaryContainer = Color(0xFF49435F),
    tertiary = Color(0xFFD1BCFF), background = Color(0xFF111318), surface = Color(0xFF111318),
    surfaceContainer = Color(0xFF1D2029), surfaceContainerHigh = Color(0xFF282B35),
    onSurface = Color(0xFFE3E2EA), onSurfaceVariant = Color(0xFFC6C5D2),
    outline = Color(0xFF908F9C), outlineVariant = Color(0xFF454652),
)
private val LightPalette = lightColorScheme(
    primary = Color(0xFF4D5E99), onPrimary = Color.White, primaryContainer = Color(0xFFDEE4FF),
    onPrimaryContainer = Color(0xFF15224F), secondary = Color(0xFF625A7C),
    secondaryContainer = Color(0xFFE9DEFC), onSecondaryContainer = Color(0xFF211A35),
    tertiary = Color(0xFF7051A5), background = Color(0xFFFAF8FF), surface = Color(0xFFFAF8FF),
    surfaceContainer = Color(0xFFF0EEF7), surfaceContainerHigh = Color(0xFFE9E7F1),
    onSurface = Color(0xFF1B1B23), onSurfaceVariant = Color(0xFF464650),
    outline = Color(0xFF777681), outlineVariant = Color(0xFFC8C5D3),
)

@Composable private fun Glyph(@DrawableRes id: Int, label: String?, modifier: Modifier = Modifier, tint: Color = LocalContentColor.current) {
    Icon(painterResource(id), label, modifier, tint)
}

@Composable
fun MusicApp(vm: MusicViewModel, initiallyPlayer: Boolean, openPlayer: Flow<Unit>) {
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) DarkPalette else LightPalette) {
        val state by vm.state.collectAsStateWithLifecycle()
        val catalog by vm.catalog.collectAsStateWithLifecycle()
        val playback by vm.playback.collectAsStateWithLifecycle()
        val work by vm.workInfo.collectAsStateWithLifecycle()
        val statistics by vm.statistics.collectAsStateWithLifecycle()
        val storage by vm.storage.collectAsStateWithLifecycle()
        val torrents by vm.torrents.collectAsStateWithLifecycle()
        val playingTrack = state.tracks.find { it.id == playback.id }
            ?: state.screen.playbackQueue.find { it.id == playback.id }
            ?: catalog.tracks.find { it.id == playback.id }
        val nav = rememberNavController()
        val entry by nav.currentBackStackEntryAsState()
        val route = entry?.destination?.route ?: "music"
        val snackbar = remember { SnackbarHostState() }
        val context = LocalContext.current
        var askedNotifications by rememberSaveable { mutableStateOf(false) }
        val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
        fun requestNotifications() {
            if (Build.VERSION.SDK_INT >= 33 && !askedNotifications &&
                ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                askedNotifications = true
                permission.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
        fun playerPage() { nav.navigate("player") { launchSingleTop = true } }
        val play: (Track, List<Track>) -> Unit = { track, queue ->
            vm.play(track, queue)
            if (track.status == "ready") { requestNotifications(); playerPage() }
        }
        LaunchedEffect(Unit) { vm.messages.collect { snackbar.showSnackbar(it) } }
        LaunchedEffect(Unit) { openPlayer.collect { playerPage() } }
        LaunchedEffect(initiallyPlayer) { if (initiallyPlayer) playerPage() }
        LaunchedEffect(state.session.scope) {
            if (state.session.signedIn) vm.refresh()
        }
        LaunchedEffect(state.session.signedIn, route) {
            if (state.session.signedIn && route in listOf("login", "register"))
                nav.navigate("library") { popUpTo("music"); launchSingleTop = true }
        }
        val rootRoute = route in listOf("music", "library", "playlists")
        Scaffold(
            snackbarHost = { SnackbarHost(snackbar) },
            bottomBar = {
                if (rootRoute) Column {
                    if (playback.id.isNotEmpty()) MiniPlayer(playback, playingTrack?.artwork.orEmpty(),
                        { playerPage() }, { vm.player.toggle() })
                    NavigationBar(
                        containerColor = MaterialTheme.colorScheme.surface,
                        tonalElevation = 0.dp,
                        windowInsets = WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom),
                    ) {
                        listOf(Triple("music", "Музыка", R.drawable.ic_music),
                            Triple("library", "Библиотека", R.drawable.ic_library),
                            Triple("playlists", "Плейлисты", R.drawable.ic_playlist)).forEach { (destination, label, icon) ->
                            NavigationBarItem(selected = route == destination, onClick = {
                                nav.navigate(destination) { popUpTo("music") { saveState = true }; launchSingleTop = true; restoreState = true }
                            }, icon = { Glyph(icon, null) }, label = { Text(label) })
                        }
                    }
                }
            }
        ) { padding ->
            Column(Modifier.fillMaxSize().padding(padding)) {
                if (state.screen.error.isNotBlank()) Surface(color = MaterialTheme.colorScheme.errorContainer) {
                    Row(Modifier.fillMaxWidth().padding(start = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(state.screen.error, Modifier.weight(1f).padding(vertical = 10.dp),
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onErrorContainer)
                        IconButton(onClick = vm::dismissError) { Glyph(R.drawable.ic_close, "Закрыть ошибку") }
                    }
                }
                NavHost(nav, startDestination = "music", modifier = Modifier.weight(1f)) {
                    composable("music") {
                        Catalog(catalog, playback.id, { nav.navigate("settings") }, vm, play, { nav.navigate("torrents") })
                    }
                    composable("torrents") {
                        TorrentPage(torrents, { nav.popBackStack() }, vm::searchTorrents)
                    }
                    composable("library") {
                        Library(state, playback.id, { nav.navigate("settings") }, { nav.navigate("imports") }, vm::refresh, play, vm::favorite)
                    }
                    composable("playlists") {
                        Playlists(state, { nav.navigate("imports") }, { id -> nav.navigate("playlist/${Uri.encode(id)}") })
                    }
                    composable("playlist/{id}") { destination ->
                        val id = destination.arguments?.getString("id").orEmpty()
                        LaunchedEffect(id) { vm.loadPlaylist(id) }
                        val latest = state.tracks.associateBy { it.id }
                        PlaylistPage(state.playlists.find { it.id == id }?.title ?: "Плейлист",
                            state.screen.playlistTracks.map { latest[it.id] ?: it }, state.screen.busy, { nav.popBackStack() }, play, vm::favorite)
                    }
                    composable("player") {
                        val track = playingTrack ?: state.tracks.find { it.id == state.screen.pendingTrack }
                        PlayerPage(track, playback, { nav.popBackStack() }, vm, { nav.navigate("statistics") })
                    }
                    composable("settings") {
                        LaunchedEffect(Unit) { vm.refreshStorage() }
                        Settings(state, { nav.popBackStack() }, { nav.navigate("login") },
                            { nav.navigate("register") }, vm::logout, storage, vm::optimizeLibrary,
                            { nav.navigate("statistics") }, { nav.navigate("imports") })
                    }
                    composable("statistics") {
                        StatisticsPage(statistics, { nav.popBackStack() }, vm::clearStatistics)
                    }
                    composable("login") {
                        Authentication(false, state, { nav.popBackStack() }, { nav.navigate("register") }, vm::authenticate)
                    }
                    composable("register") {
                        Authentication(true, state, { nav.popBackStack() }, { nav.navigate("login") }, vm::authenticate)
                    }
                    composable("imports") {
                        Imports(state, work, vm, { nav.navigate("login") }, { requestNotifications() }, { nav.popBackStack() })
                    }
                }
            }
        }
    }
}

@Composable private fun PageTitle(title: String, back: (() -> Unit)? = null, actions: @Composable RowScope.() -> Unit = {}) {
    TopAppBar(title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        navigationIcon = { if (back != null) IconButton(onClick = back) { Glyph(R.drawable.ic_back, "Назад") } },
        actions = actions, windowInsets = WindowInsets(0, 0, 0, 0))
}

@Composable private fun Artwork(id: String, modifier: Modifier = Modifier, image: String = "", query: ArtworkQuery? = null) {
    val application = LocalContext.current.applicationContext as MusicApplication
    val resolved by key(query?.key) {
        produceState<String?>(initialValue = null) {
            if (query != null) value = application.graph.artwork.find(query)
        }
    }
    var failed by remember(resolved, image) { mutableStateOf(false) }
    val displayImage = if (!failed) resolved ?: image else image
    val colors = listOf(Color(0xFF5A69A2), Color(0xFF6C5D92), Color(0xFF59699A), Color(0xFF8373AF))
    val color = colors[(id.hashCode().ushr(1)) % colors.size]
    Box(modifier.clip(RoundedCornerShape(12.dp)).background(
        Brush.linearGradient(listOf(color, Color(0xFF35304E)))),
        contentAlignment = Alignment.Center) {
        Glyph(R.drawable.ic_music, null, Modifier.fillMaxSize(.4f), tint = Color(0xFFE4DCFF))
        if (displayImage.isNotBlank()) AsyncImage(
            model = ImageRequest.Builder(LocalContext.current).data(displayImage).crossfade(true).apply {
                val host = runCatching { java.net.URI(displayImage).host.orEmpty() }.getOrDefault("")
                if (host == "hitmcdn.com" || host.endsWith(".hitmcdn.com") ||
                    host == "hitmox.net" || host.endsWith(".hitmox.net")) {
                    addHeader("User-Agent", HitmoxCatalog.USER_AGENT)
                    addHeader("Referer", "${HitmoxCatalog.ORIGIN}/")
                }
            }.build(),
            contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.matchParentSize(),
            onError = { if (resolved != null) failed = true },
        )
    }
}

@Composable private fun Catalog(catalog: CatalogState, playing: String, settings: () -> Unit,
                                vm: MusicViewModel, play: (Track, List<Track>) -> Unit, torrents: () -> Unit) {
    Column(Modifier.fillMaxSize()) {
        PageTitle("Музыка", actions = {
            IconButton(onClick = torrents) { Glyph(R.drawable.ic_search, "Поиск торрентов") }
            IconButton(onClick = { vm.loadCatalog() }, enabled = !catalog.loading) { Glyph(R.drawable.ic_refresh, "Обновить каталог") }
            IconButton(onClick = settings) { Glyph(R.drawable.ic_settings, "Настройки") }
        })
        Column(Modifier.padding(horizontal = 20.dp)) {
            OutlinedTextField(catalog.query, vm::searchCatalog, Modifier.fillMaxWidth(),
                placeholder = { Text("Песни, исполнители") }, singleLine = true, shape = RoundedCornerShape(28.dp),
                leadingIcon = { Glyph(R.drawable.ic_search, null) },
                trailingIcon = {
                    if (catalog.query.isNotBlank()) IconButton(onClick = { vm.searchCatalog("") }) {
                        Glyph(R.drawable.ic_close, "Очистить поиск")
                    }
                })
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                HitmoxCatalog.GENRES.forEach { (genre, label) ->
                    FilterChip(selected = genre == catalog.genre, onClick = { vm.selectGenre(genre) }, label = { Text(label) })
                }
            }
        }
        LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(bottom = 20.dp)) {
            if (catalog.loading) item {
                Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 3.dp)
                    Spacer(Modifier.height(14.dp)); Text("Загружаем музыку…", style = MaterialTheme.typography.bodyMedium)
                }
            }
            if (catalog.error.isNotBlank()) item {
                OutlinedCard(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp)) {
                    Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text("Не удалось обновить каталог", style = MaterialTheme.typography.titleMedium)
                        Text(catalog.error, style = MaterialTheme.typography.bodyMedium)
                        FilledTonalButton(onClick = { vm.loadCatalog(more = catalog.tracks.isNotEmpty()) }) { Text("Повторить") }
                    }
                }
            }
            if (catalog.cached) item {
                Text("Сохранённая подборка · для воспроизведения нужен интернет",
                    Modifier.padding(horizontal = 20.dp, vertical = 8.dp), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (catalog.tracks.isNotEmpty() && catalog.query.isBlank()) {
                item {
                    Text(if (catalog.genre.isBlank()) "Сейчас слушают" else HitmoxCatalog.GENRES[catalog.genre].orEmpty(),
                        Modifier.padding(horizontal = 20.dp, vertical = 12.dp), style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Medium)
                    LazyRow(contentPadding = PaddingValues(horizontal = 20.dp),
                        horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                        items(catalog.tracks.take(8), key = Track::id) { track ->
                            Column(Modifier.width(152.dp).clickable { play(track, catalog.tracks) }) {
                                Artwork(track.id, Modifier.size(152.dp), track.artwork)
                                Spacer(Modifier.height(10.dp))
                                Text(track.title, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                    style = MaterialTheme.typography.titleSmall)
                                Text(track.artist, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                    Spacer(Modifier.height(18.dp))
                }
            }
            if (catalog.tracks.isNotEmpty()) item {
                Text(if (catalog.query.isBlank()) "Популярные треки" else "Результаты поиска",
                    Modifier.padding(horizontal = 20.dp, vertical = 8.dp), style = MaterialTheme.typography.titleMedium)
            }
            items(catalog.tracks, key = Track::id) { track ->
                Box(Modifier.padding(horizontal = 12.dp)) {
                    TrackRow(track, track.id == playing, { play(track, catalog.tracks) }, { vm.favorite(track) })
                }
            }
            if (!catalog.loading && catalog.error.isBlank() && catalog.tracks.isEmpty()) item {
                Column(Modifier.fillMaxWidth().padding(28.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("Ничего не найдено", style = MaterialTheme.typography.titleLarge)
                    Text("Попробуй другое название или жанр.", Modifier.padding(top = 8.dp),
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            if (catalog.nextOffset != null) item {
                Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
                    if (catalog.loadingMore) CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
                    else OutlinedButton(onClick = { vm.loadCatalog(more = true) }) { Text("Ещё треки") }
                }
            }
            item {
                Text("Каталог ru.hitmox.net",
                    Modifier.padding(horizontal = 20.dp, vertical = 16.dp), style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable private fun TorrentPage(state: TorrentState, back: () -> Unit, search: (String) -> Unit) {
    var query by rememberSaveable { mutableStateOf(state.query) }
    val context = LocalContext.current
    val clipboard = context.getSystemService(ClipboardManager::class.java)
    var open by remember { mutableStateOf<TorrentResult?>(null) }
    var error by remember { mutableStateOf("") }
    Column(Modifier.fillMaxSize()) {
        PageTitle("Поиск торрентов", back)
        Column(Modifier.padding(horizontal = 20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Аудио-раздачи · публичный индекс APIBay", style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
            OutlinedTextField(query, { query = it.take(200) }, Modifier.fillMaxWidth(), singleLine = true,
                label = { Text("Исполнитель, альбом или трек") })
            Button(onClick = { search(query) }, Modifier.fillMaxWidth(), enabled = !state.loading && query.trim().length >= 2) {
                Text("Найти раздачи")
            }
            Text("Приложение ищет только метаданные. Для загрузки потребуется отдельный torrent-клиент. Выбирай раздачи, которые вправе скачивать.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (state.loading) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (state.error.isNotBlank()) Text(state.error, color = MaterialTheme.colorScheme.error)
            if (error.isNotBlank()) Text(error, color = MaterialTheme.colorScheme.error)
        }
        LazyColumn(contentPadding = PaddingValues(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (state.searched && state.items.isEmpty() && state.error.isBlank()) item { Text("Раздач не найдено") }
            items(state.items, key = { it.infoHash }) { result ->
                OutlinedCard(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(result.title, style = MaterialTheme.typography.titleMedium)
                        Text("${space(result.bytes)} · сиды ${result.seeders} · пиры ${result.leechers}",
                            style = MaterialTheme.typography.bodySmall)
                        Row {
                            TextButton(onClick = { clipboard.setPrimaryClip(ClipData.newPlainText("Magnet", result.magnet)) }) { Text("Копировать magnet") }
                            TextButton(onClick = { open = result }) { Text("Открыть") }
                        }
                    }
                }
            }
        }
    }
    open?.let { result -> AlertDialog(onDismissRequest = { open = null }, title = { Text("Передать в torrent-клиент?") },
        text = { Text(result.title + "\nЗагрузка начнётся только в выбранном вами внешнем приложении.") },
        confirmButton = { TextButton(onClick = {
            open = null
            try { context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, Uri.parse(result.magnet))) }
            catch (_: android.content.ActivityNotFoundException) { error = "Torrent-клиент не установлен. Можно скопировать magnet-ссылку." }
        }) { Text("Открыть клиент") } },
        dismissButton = { TextButton(onClick = { open = null }) { Text("Отмена") } }) }
}

@Composable private fun Library(state: MusicUiState, playing: String, settings: () -> Unit, imports: () -> Unit,
                                refresh: () -> Unit, play: (Track, List<Track>) -> Unit, like: (Track) -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    var filter by rememberSaveable { mutableIntStateOf(0) }
    val tracks = remember(state.tracks, query, filter) { state.tracks.filter {
        ("${it.title} ${it.artist}").contains(query, ignoreCase = true) &&
            (filter != 1 || it.localPath != null || it.kind == "demo") && (filter != 2 || it.liked)
    } }
    Column(Modifier.fillMaxSize()) {
        PageTitle("Библиотека", actions = {
            IconButton(onClick = imports) { Glyph(R.drawable.ic_add, "Добавить музыку") }
            IconButton(onClick = settings) { Glyph(R.drawable.ic_settings, "Настройки и аккаунт") }
        })
        Column(Modifier.padding(horizontal = 20.dp)) {
            Text(if (state.session.signedIn) "На устройстве и на сервере · ${state.session.name}" else "Твоя локальная библиотека",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.height(18.dp))
            OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth(), placeholder = { Text("Трек или исполнитель") },
                leadingIcon = { Glyph(R.drawable.ic_search, null) }, singleLine = true, shape = RoundedCornerShape(18.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                listOf("Все", "Офлайн", "Избранное").forEachIndexed { index, text ->
                    FilterChip(selected = filter == index, onClick = { filter = index }, label = { Text(text) })
                }
                Spacer(Modifier.weight(1f))
                if (state.session.signedIn) IconButton(onClick = refresh, enabled = !state.screen.busy) {
                    Glyph(R.drawable.ic_refresh, "Обновить")
                }
            }
        }
        if (state.screen.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (tracks.isEmpty()) EmptyLibrary("Треки не найдены", "Добавь аудиофайл, ZIP с MP3 или перенеси музыку из Яндекса.", imports)
        else LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)) {
            items(tracks, key = { it.id }) { track ->
                TrackRow(track, track.id == playing, { play(track, tracks) }, { like(track) })
            }
        }
    }
}

@Composable private fun TrackRow(track: Track, playing: Boolean = false, click: () -> Unit, like: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = click).padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
        Artwork(track.id, Modifier.size(52.dp), track.artwork)
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f)) {
            Text(track.title, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium,
                color = if (playing) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface)
            Text(if (track.status == "ready") track.artist else if (track.status == "failed") "Ошибка обработки" else "Конвертация в Opus",
                style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (track.localPath != null || track.kind == "demo")
            Glyph(R.drawable.ic_download, "Доступен офлайн", Modifier.size(16.dp), MaterialTheme.colorScheme.onSurfaceVariant)
        IconButton(onClick = like) {
            Glyph(if (track.liked) R.drawable.ic_heart else R.drawable.ic_heart_outline, "Избранное",
                tint = if (track.liked) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable private fun EmptyLibrary(title: String, hint: String, action: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(28.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Glyph(R.drawable.ic_library, null, Modifier.size(48.dp), MaterialTheme.colorScheme.secondary)
        Spacer(Modifier.height(12.dp)); Text(title, style = MaterialTheme.typography.titleLarge)
        Spacer(Modifier.height(8.dp)); Text(hint, style = MaterialTheme.typography.bodyMedium)
        Spacer(Modifier.height(16.dp)); FilledTonalButton(onClick = action) { Text("Добавить музыку") }
    }
}

@Composable private fun MiniPlayer(playback: PlaybackState, artwork: String, open: () -> Unit, toggle: () -> Unit) {
    Surface(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp).clickable(onClick = open),
        shape = RoundedCornerShape(18.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
        Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Artwork(playback.id, Modifier.size(42.dp), artwork); Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(playback.title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall)
                Text(playback.artist, maxLines = 1, style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            IconButton(onClick = toggle) {
                Glyph(if (playback.playing) R.drawable.ic_pause else R.drawable.ic_play, "Пауза или воспроизведение")
            }
        }
    }
}

@Composable private fun PlayerPage(track: Track?, playback: PlaybackState, back: () -> Unit, vm: MusicViewModel,
                                  statistics: () -> Unit) {
    Column(Modifier.fillMaxSize()) {
        PageTitle("Сейчас играет", back)
        if (track == null && playback.id.isEmpty()) {
            EmptyLibrary("Выбери трек", "Открой библиотеку и нажми на песню.", back)
            return
        }
        val title = track?.title ?: playback.title
        val artist = track?.artist ?: playback.artist
        val offline = track?.localPath != null || track?.kind in listOf("demo", "local")
        BoxWithConstraints(Modifier.fillMaxSize().padding(horizontal = 24.dp)) {
            val cover: @Composable (Modifier) -> Unit = { modifier ->
                Artwork(track?.id ?: playback.id, modifier.aspectRatio(1f), track?.artwork.orEmpty(),
                    ArtworkQuery(track?.artist ?: playback.artist, track?.title ?: playback.title, track?.album.orEmpty()))
            }
            val controls: @Composable () -> Unit = {
                Column(Modifier.fillMaxWidth()) {
                    Spacer(Modifier.height(24.dp))
                    Text(title, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                    Spacer(Modifier.height(8.dp)); Text(artist, style = MaterialTheme.typography.titleMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.height(18.dp))
                    var drag by remember { mutableStateOf<Float?>(null) }
                    val duration = playback.duration.takeIf { it > 0 } ?: track?.durationMs ?: 0
                    Slider(value = drag ?: playback.position.toFloat().coerceIn(0f, duration.toFloat().coerceAtLeast(1f)),
                        onValueChange = { drag = it }, onValueChangeFinished = {
                            drag?.let { vm.player.seek(it.toLong()) }; drag = null
                        }, valueRange = 0f..duration.toFloat().coerceAtLeast(1f))
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text(time(playback.position), style = MaterialTheme.typography.labelSmall)
                        Text(time(duration), style = MaterialTheme.typography.labelSmall)
                    }
                    Row(Modifier.fillMaxWidth().padding(vertical = 20.dp), horizontalArrangement = Arrangement.SpaceEvenly,
                        verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = { vm.player.cycleRepeat() }, Modifier.size(40.dp)) {
                            Box {
                                Glyph(R.drawable.ic_repeat, when (playback.repeatMode) {
                                    Player.REPEAT_MODE_ONE -> "Повтор трека включён"
                                    Player.REPEAT_MODE_ALL -> "Повтор очереди включён"
                                    else -> "Повтор выключен"
                                }, Modifier.size(24.dp), if (playback.repeatMode != Player.REPEAT_MODE_OFF)
                                    MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                                if (playback.repeatMode == Player.REPEAT_MODE_ONE)
                                    Text("1", Modifier.align(Alignment.Center), style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.primary)
                            }
                        }
                        IconButton(onClick = { vm.player.previous() }, Modifier.size(48.dp)) {
                            Glyph(R.drawable.ic_previous, "Предыдущий", Modifier.size(34.dp))
                        }
                        FilledIconButton(onClick = { vm.player.toggle() }, Modifier.size(80.dp)) {
                            if (playback.buffering) CircularProgressIndicator(Modifier.size(32.dp), color = MaterialTheme.colorScheme.onPrimary)
                            else Glyph(if (playback.playing) R.drawable.ic_pause else R.drawable.ic_play,
                                if (playback.playing) "Пауза" else "Воспроизвести", Modifier.size(42.dp))
                        }
                        IconButton(onClick = { vm.player.next() }, Modifier.size(48.dp)) {
                            Glyph(R.drawable.ic_next, "Следующий", Modifier.size(34.dp))
                        }
                        IconButton(onClick = statistics, Modifier.size(40.dp)) { Glyph(R.drawable.ic_stats, "Статистика") }
                    }
                    Text(when (playback.repeatMode) {
                        Player.REPEAT_MODE_ONE -> "Повтор одного трека"
                        Player.REPEAT_MODE_ALL -> "Повтор всей очереди"
                        else -> "Повтор выключен"
                    }, Modifier.padding(bottom = 12.dp), style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        OutlinedButton(onClick = { track?.let(vm::favorite) }, Modifier.weight(1f), enabled = track != null) {
                            Glyph(if (track?.liked == true) R.drawable.ic_heart else R.drawable.ic_heart_outline, null, Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp)); Text("Нравится")
                        }
                        FilledTonalButton(onClick = { track?.let(vm::download) }, Modifier.weight(1f),
                            enabled = track != null && !offline && track.downloadAllowed) {
                            Glyph(if (offline) R.drawable.ic_check else R.drawable.ic_download, null, Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp)); Text(if (offline) "Офлайн" else "Скачать")
                        }
                    }
                    if (track?.localPath?.endsWith(".opv") == true)
                        Text("${track.storageCodec} · ${space(track.storedBytes)} · защищённый контейнер",
                            Modifier.padding(top = 12.dp), style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (track?.kind == "audius") {
                        val browser = LocalUriHandler.current
                        Text(if (track.downloadAllowed) "Audius · скачивание разрешено автором" else "Audius · доступно только прослушивание",
                            Modifier.padding(top = 12.dp), style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (track.permalink.isNotBlank()) TextButton(onClick = { browser.openUri(track.permalink) }) {
                            Text("Открыть в Audius")
                        }
                    }
                    if (track?.kind == "hitmox") {
                        val browser = LocalUriHandler.current
                        Text("Источник: ru.hitmox.net", Modifier.padding(top = 12.dp),
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (track.permalink.isNotBlank()) TextButton(onClick = { browser.openUri(track.permalink) }) {
                            Text("Страница трека")
                        }
                    }
                    playback.error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 12.dp)) }
                    Spacer(Modifier.height(20.dp))
                }
            }
            if (maxWidth > 650.dp) Row(Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(32.dp), verticalAlignment = Alignment.CenterVertically) {
                cover(Modifier.weight(1f)); Column(Modifier.weight(1f)) { controls() }
            } else Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                Spacer(Modifier.height(16.dp)); cover(Modifier.fillMaxWidth()); controls()
            }
        }
    }
}

@Composable private fun Playlists(state: MusicUiState, imports: () -> Unit, open: (String) -> Unit) {
    Column(Modifier.fillMaxSize()) {
        PageTitle("Плейлисты", actions = { IconButton(onClick = imports) { Glyph(R.drawable.ic_add, "Добавить плейлист") } })
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            items(state.playlists, key = { it.id }) { item ->
                OutlinedCard(onClick = { open(item.id) }, Modifier.fillMaxWidth()) {
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Artwork(item.id, Modifier.size(64.dp)); Spacer(Modifier.width(16.dp))
                        Column { Text(item.title, style = MaterialTheme.typography.titleMedium)
                            Text("${item.count} треков · ${if (item.kind == "server") "Сервер" else "На устройстве"}",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                }
            }
            item { OutlinedButton(onClick = imports, Modifier.fillMaxWidth()) { Text("Импортировать ZIP с MP3") } }
        }
    }
}

@Composable private fun PlaylistPage(title: String, tracks: List<Track>, busy: Boolean, back: () -> Unit,
                                    play: (Track, List<Track>) -> Unit, like: (Track) -> Unit) {
    Column {
        PageTitle(title, back)
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        LazyColumn(contentPadding = PaddingValues(12.dp)) {
            items(tracks, key = { it.id }) { track -> TrackRow(track, click = { play(track, tracks) }, like = { like(track) }) }
            if (tracks.isEmpty() && !busy) item { Text("В плейлисте пока нет треков", Modifier.padding(24.dp)) }
        }
    }
}

@Composable private fun Settings(state: MusicUiState, back: () -> Unit, login: () -> Unit,
                                register: () -> Unit, logout: () -> Unit, storage: StorageSummary,
                                optimize: () -> Unit, statistics: () -> Unit, imports: () -> Unit) {
    var confirmOptimize by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        PageTitle("Настройки", back)
        Column(Modifier.verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text("Аккаунт", style = MaterialTheme.typography.headlineSmall)
            if (state.session.signedIn) {
                Text(state.session.name, style = MaterialTheme.typography.titleLarge)
                Text(state.session.email); Text(state.session.base, color = MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedButton(onClick = logout, enabled = !state.screen.busy) { Text("Выйти из аккаунта") }
            } else {
                Text("Каталог и локальная музыка работают без аккаунта. Сервер нужен для своей библиотеки и миграции Яндекса.")
                Button(onClick = login, Modifier.fillMaxWidth()) { Text("Войти") }
                OutlinedButton(onClick = register, Modifier.fillMaxWidth()) { Text("Создать аккаунт") }
            }
            HorizontalDivider()
            FilledTonalButton(onClick = statistics, Modifier.fillMaxWidth()) {
                Glyph(R.drawable.ic_stats, null); Spacer(Modifier.width(8.dp)); Text("Статистика прослушиваний")
            }
            Text("Хранилище", style = MaterialTheme.typography.titleLarge)
            Text("На устройстве: ${space(storage.bytes)}")
            Text("Защищено: ${storage.protected} · старых файлов: ${storage.legacy}")
            if (storage.originalBytes > storage.bytes)
                Text("Экономия: ${space(storage.originalBytes-storage.bytes)}", color = MaterialTheme.colorScheme.primary)
            Text("Новые загрузки и ZIP: сжатие с потерями до целевых 64 кбит/с и шифрование AES-GCM. Расшифровка — только в памяти, буфер плеера около 10 секунд. Шифрование само по себе размер не уменьшает.")
            Text("1000 треков по 3–4 минуты при 64 кбит/с — примерно 1,5–2 ГБ, а не несколько мегабайт.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            OutlinedButton(onClick = { confirmOptimize = true }, Modifier.fillMaxWidth(), enabled = storage.legacy > 0) {
                Text("Сжать и защитить старые треки")
            }
            TextButton(onClick = imports) { Text("Прогресс импорта и оптимизации") }
            Text("Удаление приложения удалит аудио и ключ расшифровки. Ключ не экспортируется.")
            Text("Архитектура", style = MaterialTheme.typography.titleLarge)
            Text("Jetpack Compose · Material 3 · Media3 · Room · WorkManager", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    if (confirmOptimize) AlertDialog(onDismissRequest = { confirmOptimize = false },
        title = { Text("Оптимизировать офлайн-библиотеку?") },
        text = { Text("Сжатие до целевых 64 кбит/с уменьшает качество. Старые внутренние файлы удаляются только после успешного сохранения контейнера. Ваши исходные ZIP и файлы за пределами приложения не меняются. Процесс может занять время.") },
        confirmButton = { TextButton(onClick = { confirmOptimize = false; optimize() }) { Text("Оптимизировать") } },
        dismissButton = { TextButton(onClick = { confirmOptimize = false }) { Text("Отмена") } })
}

@Composable private fun StatisticsPage(statistics: Statistics, back: () -> Unit, clear: () -> Unit) {
    var confirmation by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        PageTitle("Статистика", back)
        LazyColumn(contentPadding = PaddingValues(20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            item {
                Text("Твоя музыка в цифрах", style = MaterialTheme.typography.headlineMedium)
                Text("Только на этом устройстве. Никуда не отправляется.",
                    Modifier.padding(top = 8.dp), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            item {
                OutlinedCard(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(listeningTime(statistics.all.listenedMs), style = MaterialTheme.typography.headlineLarge)
                        Text("Всего прослушано")
                        Text("${statistics.all.plays} прослушиваний · ${statistics.all.tracks} разных треков")
                        HorizontalDivider()
                        Text("Сегодня: ${listeningTime(statistics.today.listenedMs)}")
                        Text("За 7 дней: ${listeningTime(statistics.week.listenedMs)}")
                    }
                }
            }
            item { Text("Последние 7 дней", style = MaterialTheme.typography.titleLarge) }
            if (statistics.days.isEmpty()) item {
                Text("Пока нет данных. Включи музыку — время будет учитываться и с выключенным экраном.")
            }
            items(statistics.days, key = { it.dayKey }) { day ->
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text(day.dayKey); Text(listeningTime(day.listenedMs))
                    }
                    val maximum = statistics.days.maxOfOrNull { it.listenedMs }?.coerceAtLeast(1) ?: 1
                    LinearProgressIndicator(progress = { day.listenedMs.toFloat()/maximum }, Modifier.fillMaxWidth())
                }
            }
            item { Text("Чаще всего слушаешь", style = MaterialTheme.typography.titleLarge) }
            items(statistics.top, key = { it.trackId }) { track ->
                Column {
                    Text(track.title, style = MaterialTheme.typography.titleMedium)
                    Text(track.artist, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("${listeningTime(track.listenedMs)} · ${track.plays} прослушиваний",
                        style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 4.dp))
                }
            }
            item {
                Text("Прослушивание засчитывается после 30 секунд или половины короткого трека. Паузы, загрузка и перемотка не добавляют время. Последние несколько секунд могут потеряться при аварийном завершении.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton(onClick = { confirmation = true }) { Text("Сбросить статистику") }
            }
        }
    }
    if (confirmation) AlertDialog(onDismissRequest = { confirmation = false }, title = { Text("Сбросить статистику?") },
        text = { Text("История прослушиваний на устройстве будет удалена. Сами треки останутся.") },
        confirmButton = { TextButton(onClick = { confirmation = false; clear() }) { Text("Сбросить") } },
        dismissButton = { TextButton(onClick = { confirmation = false }) { Text("Отмена") } })
}

private fun listeningTime(milliseconds: Long): String {
    val seconds = milliseconds.coerceAtLeast(0)/1000
    return if (seconds >= 3600) "${seconds/3600} ч ${(seconds%3600)/60} мин"
        else if (seconds >= 60) "${seconds/60} мин ${seconds%60} с" else "$seconds с"
}
private fun space(bytes: Long): String = if (bytes >= 1024L*1024*1024)
    String.format(Locale.getDefault(), "%.2f ГБ", bytes.toDouble()/(1024*1024*1024))
else String.format(Locale.getDefault(), "%.1f МБ", bytes.toDouble()/(1024*1024))

@Composable private fun Authentication(register: Boolean, state: MusicUiState, back: () -> Unit,
                                      switch: () -> Unit, submit: (String, String, String, String?) -> Unit) {
    var base by rememberSaveable { mutableStateOf(state.session.base) }
    var email by rememberSaveable { mutableStateOf(state.session.email) }
    var name by rememberSaveable { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var visible by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        PageTitle(if (register) "Создать аккаунт" else "Войти", back)
        Column(Modifier.verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text(if (register) "Твоя личная\nмузыкальная библиотека." else "С возвращением.", style = MaterialTheme.typography.headlineLarge)
            Text("Укажи свой сервер приложения. Пароль Яндекса здесь вводить не нужно.",
                color = MaterialTheme.colorScheme.onSurfaceVariant)
            OutlinedTextField(base, { base = it }, Modifier.fillMaxWidth(), label = { Text("Адрес сервера") },
                singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri))
            if (register) OutlinedTextField(name, { name = it }, Modifier.fillMaxWidth(), label = { Text("Имя") }, singleLine = true)
            OutlinedTextField(email, { email = it }, Modifier.fillMaxWidth(), label = { Text("Email") },
                singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email))
            OutlinedTextField(password, { password = it }, Modifier.fillMaxWidth(), label = { Text("Пароль") },
                supportingText = { Text("Минимум 8 символов") }, singleLine = true,
                visualTransformation = if (visible) VisualTransformation.None else PasswordVisualTransformation(),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                trailingIcon = { IconButton(onClick = { visible = !visible }) { Glyph(R.drawable.ic_eye, "Показать или скрыть пароль") } })
            Button(onClick = { submit(base, email, password, if (register) name else null) },
                Modifier.fillMaxWidth().height(52.dp), enabled = !state.screen.busy) {
                if (state.screen.busy) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                else Text(if (register) "Зарегистрироваться" else "Войти")
            }
            TextButton(onClick = switch, Modifier.fillMaxWidth()) {
                Text(if (register) "Уже есть аккаунт? Войти" else "Нет аккаунта? Зарегистрироваться")
            }
        }
    }
}

@Composable private fun ImportCard(title: String, @DrawableRes icon: Int, content: @Composable ColumnScope.() -> Unit) {
    OutlinedCard(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Glyph(icon, null, Modifier.size(24.dp), MaterialTheme.colorScheme.primary); Spacer(Modifier.width(12.dp))
                Text(title, style = MaterialTheme.typography.titleLarge)
            }
            content()
        }
    }
}

@Composable private fun Imports(state: MusicUiState, work: List<androidx.work.WorkInfo>, vm: MusicViewModel,
                               login: () -> Unit, notifications: () -> Unit, back: () -> Unit) {
    val context = LocalContext.current
    val browser = LocalUriHandler.current
    var playlistName by rememberSaveable { mutableStateOf("") }
    var includePlaylists by rememberSaveable { mutableStateOf(true) }
    val zipPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let { notifications(); vm.importUri(it, true, playlistName) }
    }
    val audioPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let { notifications(); vm.importUri(it, false, playlistName) }
    }
    LaunchedEffect(state.session.scope) {
        while (state.session.signedIn) { vm.refreshImports(); delay(5000) }
    }
    Column(Modifier.fillMaxSize()) {
        PageTitle("Добавить свою музыку", back)
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            item { ImportCard("ZIP в плейлист", R.drawable.ic_archive) {
                Text("Все MP3 из архива будут добавлены в отдельный локальный плейлист. Сервер не нужен.")
                OutlinedTextField(playlistName, { playlistName = it }, Modifier.fillMaxWidth(),
                    label = { Text("Название плейлиста") }, placeholder = { Text("По имени архива") }, singleLine = true)
                Button(onClick = { zipPicker.launch(arrayOf("application/zip", "application/x-zip-compressed", "application/octet-stream")) },
                    Modifier.fillMaxWidth()) { Glyph(R.drawable.ic_archive, null, Modifier.size(18.dp)); Spacer(Modifier.width(8.dp)); Text("Выбрать ZIP") }
                OutlinedButton(onClick = { audioPicker.launch(arrayOf("audio/*", "application/ogg")) }, Modifier.fillMaxWidth()) {
                    Text("Добавить отдельный аудиофайл")
                }
            } }
            item { ImportCard("Яндекс Музыка", R.drawable.ic_playlist) {
                Text("Перенос «Мне нравится» и своих плейлистов. Вход подтверждается только на странице Яндекса. Недоступные MP3 попадут в отчёт.")
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Перенести также плейлисты", Modifier.weight(1f))
                    Switch(includePlaylists, { includePlaylists = it })
                }
                if (state.session.signedIn) Button(onClick = { vm.startYandex(includePlaylists) },
                    Modifier.fillMaxWidth(), enabled = !state.screen.busy) { Text("Подключить Яндекс") }
                else OutlinedButton(onClick = login, Modifier.fillMaxWidth()) { Text("Сначала подключить свой сервер") }
                Text("Уже есть ZIP из экспортера? Импортируй его выше — это тоже перенос треков Яндекса.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            } }
            items(state.screen.jobs, key = { "server:" + it.id }) { job ->
                ImportCard("Перенос Яндекса", R.drawable.ic_playlist) {
                    Text(job.message.ifBlank { if (job.status == "waiting") "Подтверди вход на странице Яндекса" else "Статус: ${job.status}" })
                    if (job.status == "waiting") {
                        Text(job.code, style = MaterialTheme.typography.headlineMedium, fontFamily = FontFamily.Monospace)
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(onClick = {
                                context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Код Яндекса", job.code))
                            }) { Glyph(R.drawable.ic_copy, null, Modifier.size(18.dp)); Text("Копировать") }
                            Button(onClick = {
                                val parsed = runCatching { java.net.URI(job.url) }.getOrNull()
                                if (parsed?.scheme == "https" && parsed.host in listOf("ya.ru", "oauth.yandex.ru", "oauth.yandex.com",
                                        "passport.yandex.ru", "passport.yandex.com")) browser.openUri(job.url)
                            }) { Text("Открыть Яндекс") }
                        }
                    }
                    if (job.total > 0) {
                        LinearProgressIndicator(progress = { job.processed.toFloat() / job.total }, Modifier.fillMaxWidth())
                        Text("${job.processed} / ${job.total} · Добавлено ${job.imported} · Пропущено ${job.skipped}",
                            style = MaterialTheme.typography.bodySmall)
                    }
                    if (job.status in listOf("waiting", "queued", "running"))
                        TextButton(onClick = { vm.cancelImport(job.id) }) { Text("Отменить перенос") }
                }
            }
            items(work, key = { "work:" + it.id }) { item ->
                ImportCard("Локальная задача", R.drawable.ic_download) {
                    Text((if (item.state.isFinished) item.outputData else item.progress).getString("message")
                        ?: if (item.state == androidx.work.WorkInfo.State.ENQUEUED) "В очереди" else "Импорт выполняется")
                    if (!item.state.isFinished) {
                        val total = item.progress.getInt("total", 0)
                        if (total > 0) LinearProgressIndicator(progress = {
                            item.progress.getInt("processed", 0).toFloat() / total }, Modifier.fillMaxWidth())
                        else LinearProgressIndicator(Modifier.fillMaxWidth())
                        TextButton(onClick = { vm.cancelWork(item.id) }) { Text("Отменить") }
                    }
                }
            }
        }
    }
}

private fun time(milliseconds: Long): String {
    val seconds = milliseconds.coerceAtLeast(0) / 1000
    return String.format(Locale.ROOT, "%d:%02d", seconds/60, seconds%60)
}
