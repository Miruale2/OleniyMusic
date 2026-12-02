package dev.oleniy.music.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.json.JSONObject
import org.jsoup.Jsoup
import java.io.File
import java.io.IOException
import java.net.URI
import java.util.concurrent.TimeUnit
import java.text.Normalizer
import java.util.Locale

data class CatalogArtist(val id: String, val name: String)
data class HitmoxPage(val tracks: List<Track>, val nextOffset: Int?, val fromCache: Boolean = false,
                      val artists: List<CatalogArtist> = emptyList())

/** Reads the site's public HTML only. No WebView, JavaScript, analytics, or ad code. */
class HitmoxCatalog(
    private val cache: File? = null,
    val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(12, TimeUnit.SECONDS).readTimeout(25, TimeUnit.SECONDS)
        .followRedirects(false).cookieJar(PublicSiteCookies()).build(),
) {
    companion object {
        const val ORIGIN = "https://ru.hitmox.net"
        const val VIRTUAL_ORIGIN = "https://hitmox.oleniy.invalid"
        // The site's HTML and media endpoints reject non-browser clients.
        const val USER_AGENT = "Mozilla/5.0 (Linux; Android 15; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36"
        const val MAX_HTML = 4L * 1024 * 1024
        val GENRES = linkedMapOf("" to "Популярное", "2" to "Поп", "75" to "Русский рэп",
            "6" to "Рок", "8" to "Электроника", "11" to "Танцевальная", "39" to "Джаз",
            "7" to "Альтернатива", "18" to "Инди", "12" to "Панк", "76" to "Русский рок",
            "3" to "Рэп и хип-хоп", "10" to "Металл", "213" to "Пост-панк", "14" to "Шансон",
            "19" to "R&B", "24" to "Соул", "17" to "Блюз", "42" to "Кантри", "9" to "Музыка мира",
            "114" to "Классическая музыка", "216" to "Фолк")

        fun normalizeSearch(value: String): String = Normalizer.normalize(value, Normalizer.Form.NFKC)
            .replace('\u00a0', ' ').replace(Regex("\\s+"), " ").trim().take(200)

        fun artistKey(value: String): String = normalizeSearch(value).lowercase(Locale.ROOT).replace('ё', 'е')
            .replace(Regex("[^\\p{L}\\p{N}]+"), " ").trim()

        fun artistMatches(artist: String, wanted: String): Boolean {
            val key = artistKey(wanted)
            return key.isNotBlank() && (artistKey(artist) == key || artist.split(Regex(",|\\s+feat\\.?\\s+|\\s+&\\s+"))
                .any { artistKey(it) == key })
        }

        /** Resolve actual relative URLs first, then run the same HTTPS/domain allowlist. */
        fun mediaReference(value: String, base: String): String = runCatching {
            if (value.isBlank()) return ""
            safeMedia(URI(base).resolve(value).toString())
        }.getOrDefault("")

        fun artistId(value: String): String? = runCatching {
            val url = value.toHttpUrl()
            if (url.scheme != "https" || url.host !in setOf("ru.hitmox.net", "hitmox.net") ||
                url.username.isNotBlank() || url.password.isNotBlank() || url.port != 443 ||
                url.query != null || url.fragment != null) return null
            Regex("/artist/([0-9]{1,20})").matchEntire(url.encodedPath)?.groupValues?.get(1)
        }.getOrNull()

        fun sourceId(value: String): String? = runCatching {
            val uri = URI(value)
            if (uri.scheme != "https" || uri.host != "hitmox.oleniy.invalid" || uri.rawUserInfo != null ||
                uri.port != -1 || uri.rawQuery != null || uri.rawFragment != null) return null
            uri.path.removePrefix("/track/").takeIf {
                uri.path.startsWith("/track/") && it.matches(Regex("[0-9]{1,20}"))
            }
        }.getOrNull()

        private fun https(value: String): URI? = runCatching {
            val uri = URI(value)
            require(uri.scheme == "https" && uri.host != null && uri.rawUserInfo == null &&
                uri.port in listOf(-1, 443))
            uri
        }.getOrNull()

        private fun domain(host: String, root: String) = host == root || host.endsWith(".$root")

        fun safeMedia(value: String): String {
            val uri = https(value) ?: return ""
            return value.takeIf {
                domain(uri.host.lowercase(), "hitmox.net") || domain(uri.host.lowercase(), "deliciousoranges.com") ||
                    domain(uri.host.lowercase(), "deliciouspeaches.com") || domain(uri.host.lowercase(), "hitmcdn.com")
            }.orEmpty()
        }

        fun image(value: String): String {
            val uri = https(value) ?: return ""
            return value.takeIf { domain(uri.host.lowercase(), "hitmcdn.com") ||
                domain(uri.host.lowercase(), "hitmox.net") }.orEmpty()
        }

        fun pageUrl(query: String, genre: String, offset: Int): String {
            require(offset >= 0 && offset <= 1_000_000) { "Недопустимая страница" }
            require(genre in GENRES) { "Неизвестный жанр" }
            val path = when {
                query.isNotBlank() -> "/search"
                genre.isNotBlank() -> "/genre/$genre"
                else -> "/songs/top-today"
            } + if (offset > 0) "/start/$offset" else ""
            val url = (ORIGIN + path).toHttpUrl().newBuilder()
            if (query.isNotBlank()) url.addQueryParameter("q", normalizeSearch(query))
            return url.build().toString()
        }

        fun duration(text: String): Long {
            val parts = text.trim().split(':').map { it.toLongOrNull() ?: return 0 }
            if (parts.size !in 2..3 || parts.any { it < 0 } || parts.drop(1).any { it > 59 }) return 0
            return parts.fold(0L) { total, value -> total * 60 + value }.coerceAtMost(7L * 24 * 3600) * 1000
        }

        data class Parsed(val tracks: List<Track>, val nextOffset: Int?, val audio: Map<String, Pair<String, String>>,
                          val artists: List<CatalogArtist> = emptyList())

        fun parse(html: String, base: String, offset: Int = 0): Parsed {
            val document = Jsoup.parse(html, base)
            val tracks = linkedMapOf<String, Track>()
            val audio = linkedMapOf<String, Pair<String, String>>()
            // JSON is an attribute of real track elements, never an executable script.
            for (element in document.select("[data-musmeta]")) {
                val meta = runCatching { JSONObject(element.attr("data-musmeta")) }.getOrNull() ?: continue
                val id = meta.optString("id").removePrefix("track-id-")
                    .takeIf { it.matches(Regex("[0-9]{1,20}")) } ?: continue
                val title = meta.optString("title").trim().take(300)
                val stream = mediaReference(meta.optString("url"), base)
                if (title.isBlank() || stream.isBlank()) continue
                val ownDownload = element.selectFirst("a.track__download-btn[href*='/get/music/']")
                    ?.absUrl("href").orEmpty()
                val detailDownload = if (document.selectFirst(".p-track [data-musid='track-id-$id']") != null)
                    document.selectFirst(".p-track-download__btn[href]")?.absUrl("href").orEmpty() else ""
                val download = safeMedia(ownDownload.ifBlank { detailDownload })
                tracks.putIfAbsent(id, Track(
                    id = "hitmox:$id", title = title,
                    artist = meta.optString("artist").trim().take(200).ifBlank { "Неизвестный исполнитель" },
                    durationMs = duration(element.selectFirst(".track__fulltime")?.text().orEmpty()),
                    sourceUri = "$VIRTUAL_ORIGIN/track/$id", kind = "hitmox", remoteId = id,
                    artwork = image(meta.optString("img")), permalink = "$ORIGIN/song/$id",
                    downloadAllowed = download.isNotBlank(),
                    genre = Regex("/genre/([0-9]+)").find(URI(base).path)?.groupValues?.get(1).orEmpty(),
                ))
                audio.putIfAbsent(id, stream to download)
            }
            // The site uses /start/48, not page=2. Follow only pagination for this same listing.
            val current = base.toHttpUrl()
            val currentPath = current.encodedPath.replace(Regex("/start/[0-9]+$"), "")
            val next = document.select(".pagination a[href]").mapNotNull { link ->
                val url = runCatching { link.absUrl("href").toHttpUrl() }.getOrNull() ?: return@mapNotNull null
                if (url.scheme != "https" || url.host != current.host ||
                    url.queryParameter("q").orEmpty() != current.queryParameter("q").orEmpty()) return@mapNotNull null
                val match = Regex(Regex.escape(currentPath) + "/start/([0-9]+)").matchEntire(url.encodedPath)
                match?.groupValues?.get(1)?.toIntOrNull()?.takeIf { it > offset && it <= 1_000_000 }
            }.minOrNull()
            // Search results and recording credits only, not the unrelated top-artists sidebar.
            val artists = document.select(".album-link[href*='/artist/'], .p-track a[href*='/artist/']")
                .mapNotNull { link ->
                    val id = artistId(link.absUrl("href")) ?: return@mapNotNull null
                    val name = link.selectFirst(".album-title")?.text()?.trim() ?: link.text().trim()
                    name.takeIf { it.isNotBlank() }?.let { CatalogArtist(id, it.take(200)) }
                }.distinctBy { it.id }
            return Parsed(tracks.values.toList(), next, audio, artists)
        }
    }

    @Volatile private var initialized = false
    private val sessionLock = Any()

    private fun execute(request: Request): Response {
        var failure: IOException? = null
        repeat(2) { attempt ->
            try {
                return http.newCall(request).execute()
            } catch (error: IOException) {
                failure = error
                if (attempt == 0) {
                    if (Thread.currentThread().isInterrupted) throw java.io.InterruptedIOException()
                    Thread.sleep(300)
                }
            }
        }
        throw failure ?: IOException("Нет соединения с Hitmox")
    }

    private fun initialize() {
        if (initialized) return
        synchronized(sessionLock) {
            if (!initialized) {
                // Establish the ordinary anonymous sid cookie before opening deep links.
                html("$ORIGIN/")
                initialized = true
            }
        }
    }

    private fun html(page: String): String {
        var url = page
        repeat(4) {
            val uri = https(url)
            if (uri == null || uri.host !in setOf("ru.hitmox.net", "hitmox.net"))
                throw IOException("Сайт вернул неподдерживаемый адрес")
            execute(Request.Builder().url(url).header("User-Agent", USER_AGENT)
                .header("Accept", "text/html,application/xhtml+xml")
                .header("Accept-Language", "ru-RU,ru;q=0.9").header("Referer", "$ORIGIN/").build()).use { response ->
                    if (response.code in listOf(301, 302, 303, 307, 308)) {
                        url = response.header("Location")?.let { URI(url).resolve(it).toString() }
                            ?: throw IOException("Не указан адрес страницы")
                    } else {
                        if (!response.isSuccessful) throw IOException(
                            if (response.code in listOf(403, 429)) "Hitmox ограничил доступ (HTTP ${response.code}). Попробуйте позже."
                            else "Hitmox недоступен (HTTP ${response.code})")
                        response.body.byteStream().use { input ->
                            val output = java.io.ByteArrayOutputStream()
                            val buffer = ByteArray(16384)
                            while (true) {
                                val count = input.read(buffer)
                                if (count == -1) break
                                if (output.size() + count > MAX_HTML) throw IOException("Страница Hitmox слишком большая")
                                output.write(buffer, 0, count)
                            }
                            return output.toString(Charsets.UTF_8.name())
                        }
                    }
                }
        }
        throw IOException("Слишком много перенаправлений Hitmox")
    }

    suspend fun page(query: String, genre: String, offset: Int): HitmoxPage = withContext(Dispatchers.IO) {
        val url = pageUrl(query, genre, offset)
        val isDefault = query.isBlank() && genre.isBlank() && offset == 0
        var cached = false
        val text = try {
            initialize()
            html(url).also {
                ensureActive()
                if (isDefault && cache != null && parse(it, url).tracks.isNotEmpty()) runCatching {
                    cache.parentFile?.mkdirs()
                    val temporary = File(cache.path + ".partial")
                    temporary.writeText(it)
                    check(temporary.renameTo(cache))
                }
            }
        } catch (error: IOException) {
            ensureActive()
            if (isDefault && cache?.isFile == true && cache.length() <= MAX_HTML) {
                cached = true
                cache.readText()
            } else throw error
        }
        val parsed = parse(text, url, offset)
        if (parsed.tracks.isEmpty() && query.isBlank())
            throw IOException("Не удалось прочитать треки Hitmox: возможно, сайт изменил разметку")
        HitmoxPage(parsed.tracks, if (cached) null else parsed.nextOffset, cached, parsed.artists)
    }

    suspend fun artistPage(name: String, id: String = "", offset: Int = 0): HitmoxPage = withContext(Dispatchers.IO) {
        require(name.isNotBlank() && offset in 0..1_000_000)
        var resolved = id
        if (resolved.isBlank()) {
            val search = page(name, "", 0)
            resolved = search.artists.firstOrNull { artistMatches(it.name, name) }?.id.orEmpty()
            if (resolved.isBlank()) return@withContext search.copy(
                tracks = search.tracks.filter { artistMatches(it.artist, name) }, nextOffset = null)
        }
        require(resolved.matches(Regex("[0-9]{1,20}")))
        initialize()
        val url = "$ORIGIN/artist/$resolved" + if (offset > 0) "/start/$offset" else ""
        val parsed = parse(html(url), url, offset)
        HitmoxPage(parsed.tracks, parsed.nextOffset, artists = listOf(CatalogArtist(resolved, name)))
    }

    /** Fresh page links are resolved off the UI thread, with only public audio URLs followed. */
    fun resolve(id: String, downloading: Boolean = false): String {
        require(id.matches(Regex("[0-9]{1,20}")))
        initialize()
        val parsed = parse(html("$ORIGIN/song/$id"), "$ORIGIN/song/$id")
        val pair = parsed.audio[id] ?: throw IOException("Трек не найден на Hitmox")
        var url = if (downloading) pair.second.ifBlank { throw IOException("На странице нет ссылки скачивания") } else pair.first
        repeat(6) {
            if (Thread.currentThread().isInterrupted) throw java.io.InterruptedIOException()
            if (safeMedia(url).isBlank()) throw IOException("Неподдерживаемый аудиосервер Hitmox")
            execute(Request.Builder().url(url).header("User-Agent", USER_AGENT)
                .header("Accept", "*/*").header("Accept-Language", "ru-RU,ru;q=0.9")
                .header("Referer", "$ORIGIN/song/$id").header("Range", "bytes=0-511").build()).use { response ->
                    if (response.code in listOf(301, 302, 303, 307, 308)) {
                        url = response.header("Location")?.let { URI(url).resolve(it).toString() }
                            ?: throw IOException("Нет аудиоссылки")
                    } else {
                        if (!response.isSuccessful) throw IOException("Аудиосервер Hitmox вернул HTTP ${response.code}")
                        if (!response.header("Content-Type").orEmpty().substringBefore(';').startsWith("audio/"))
                            throw IOException("Ссылка Hitmox вернула не аудио")
                        val sample = response.body.source().readByteArray(3)
                        if (!(sample.contentEquals(byteArrayOf(0x49, 0x44, 0x33)) ||
                                ((sample[0].toInt() and 0xff) == 0xff && (sample[1].toInt() and 0xe0) == 0xe0)))
                            throw IOException("Получен некорректный MP3")
                        return url
                    }
                }
        }
        throw IOException("Слишком много перенаправлений аудио")
    }
}

/** Anonymous public cookies are never mixed with our backend's credentials or sent to another domain. */
private class PublicSiteCookies : CookieJar {
    private val stored = mutableMapOf<String, Cookie>()
    @Synchronized override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
        if (!(url.host == "hitmox.net" || url.host.endsWith(".hitmox.net"))) return
        cookies.forEach { stored["${it.domain}|${it.path}|${it.name}"] = it }
    }
    @Synchronized override fun loadForRequest(url: HttpUrl): List<Cookie> {
        stored.entries.removeAll { it.value.expiresAt <= System.currentTimeMillis() }
        return stored.values.filter { it.matches(url) }
    }
}
