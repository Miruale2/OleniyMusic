package dev.oleniy.music.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.URI
import java.util.concurrent.TimeUnit

data class CatalogPage(val tracks: List<Track>, val nextOffset: Int?, val fromCache: Boolean = false)

/** Public provider client. It never receives a user token from our server. */
class OnlineCatalog(
    private val cache: File? = null,
    private val http: OkHttpClient = OkHttpClient.Builder().connectTimeout(12, TimeUnit.SECONDS)
        .readTimeout(25, TimeUnit.SECONDS).followRedirects(false).build(),
) {
    companion object {
        const val API = "https://api.audius.co/v1"
        const val VIRTUAL_ORIGIN = "https://catalog.oleniy.invalid"
        const val PAGE_SIZE = 30
        private const val MAX_JSON = 8L * 1024 * 1024
        val GENRES = linkedMapOf(
            "" to "Все", "Electronic" to "Электроника", "Hip-Hop/Rap" to "Хип-хоп",
            "Pop" to "Поп", "Rock" to "Рок", "Ambient" to "Эмбиент", "Jazz" to "Джаз",
        )

        fun safeHttps(value: String): String = runCatching {
            val uri = URI(value)
            require(uri.scheme == "https" && uri.host != null && uri.rawUserInfo == null)
            require(uri.port == -1 || uri.port == 443)
            value
        }.getOrDefault("")

        fun sourceId(uri: String): String? = runCatching {
            val parsed = URI(uri)
            if (parsed.scheme != "https" || parsed.host != "catalog.oleniy.invalid" || parsed.rawUserInfo != null
                || parsed.port != -1 || parsed.rawQuery != null || parsed.rawFragment != null) return null
            val id = parsed.path.removePrefix("/track/")
            id.takeIf { parsed.path.startsWith("/track/") && it.matches(Regex("[a-zA-Z0-9]{1,40}")) }
        }.getOrNull()

        fun parseTrack(item: JSONObject): Track? {
            val id = item.optString("id")
            if (!id.matches(Regex("[a-zA-Z0-9]{1,40}")) || item.optBoolean("is_delete") ||
                !item.optBoolean("is_available", true) || !item.optBoolean("is_streamable", true) ||
                item.optBoolean("is_stream_gated") || item.optJSONObject("access")?.optBoolean("stream", true) == false) return null
            val title = item.optString("title").take(300)
            if (title.isBlank()) return null
            val artwork = item.optJSONObject("artwork")
            val link = item.optString("permalink").takeIf { it.startsWith("/") && !it.startsWith("//") }
                ?.let { "https://audius.co$it" }.orEmpty()
            return Track(
                id = "audius:$id", title = title,
                artist = item.optJSONObject("user")?.optString("name", "Исполнитель")?.take(200) ?: "Исполнитель",
                durationMs = item.optLong("duration").coerceIn(0L, 7L * 24 * 3600) * 1000,
                sourceUri = "$VIRTUAL_ORIGIN/track/$id", kind = "audius", remoteId = id,
                artwork = safeHttps(artwork?.optString("480x480").orEmpty())
                    .ifBlank { safeHttps(artwork?.optString("150x150").orEmpty()) },
                genre = item.optString("genre").take(80), permalink = link,
                downloadAllowed = item.optBoolean("is_downloadable") && !item.optBoolean("is_download_gated") &&
                    item.optJSONObject("access")?.optBoolean("download", true) != false,
            )
        }

        fun mediaCandidates(item: JSONObject, downloading: Boolean): List<String> {
            val track = parseTrack(item) ?: throw IOException("Трек сейчас недоступен для прослушивания")
            if (downloading && !track.downloadAllowed) throw IOException("Автор не разрешил скачивание этого трека")
            val media = item.optJSONObject(if (downloading) "download" else "stream")
            val url = safeHttps(media?.optString("url").orEmpty())
            if (url.isBlank()) return emptyList()
            val source = URI(url)
            val mirrors = media?.optJSONArray("mirrors")
            val candidates = mutableListOf(url)
            if (mirrors != null) for (index in 0 until mirrors.length()) {
                val mirror = safeHttps(mirrors.optString(index)).takeIf { it.isNotBlank() } ?: continue
                // Only provider-advertised nodes; preserve the signed query byte-for-byte.
                val origin = URI(mirror)
                candidates += "https://${origin.rawAuthority}${source.rawPath}" +
                    source.rawQuery?.let { "?$it" }.orEmpty()
            }
            return candidates.distinct().take(5)
        }
    }

    private fun json(url: String): JSONObject {
        http.newCall(Request.Builder().url(url).header("Accept", "application/json")
            .header("User-Agent", "OleniyMusic/0.3").build()).execute().use { response ->
            if (!response.isSuccessful) throw IOException(if (response.code == 429) "Каталог перегружен. Попробуйте чуть позже"
                else "Каталог Audius недоступен (HTTP ${response.code})")
            val text = response.body.byteStream().use { input ->
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(16384)
                while (true) {
                    val count = input.read(buffer)
                    if (count == -1) break
                    if (output.size() + count > MAX_JSON) throw IOException("Слишком большой ответ каталога")
                    output.write(buffer, 0, count)
                }
                output.toString(Charsets.UTF_8.name())
            }
            return JSONObject(text)
        }
    }

    suspend fun page(query: String, genre: String, offset: Int): CatalogPage = withContext(Dispatchers.IO) {
        require(offset >= 0)
        val url = (API + if (query.isBlank()) "/tracks/trending" else "/tracks/search").toHttpUrl().newBuilder()
            .addQueryParameter("app_name", "OleniyMusic").addQueryParameter("limit", PAGE_SIZE.toString())
            .addQueryParameter("offset", offset.toString())
        if (query.isNotBlank()) url.addQueryParameter("query", query.take(200))
        if (genre.isNotBlank()) url.addQueryParameter("genre", genre)
        if (query.isBlank()) url.addQueryParameter("time", "week")
        val defaultPage = query.isBlank() && genre.isBlank() && offset == 0
        var response: JSONObject
        var cached = false
        try {
            response = json(url.build().toString())
            ensureActive()
            if (defaultPage && cache != null) runCatching {
                cache.parentFile?.mkdirs()
                val partial = File(cache.path + ".partial")
                partial.writeText(response.toString())
                check(partial.renameTo(cache))
            }
        } catch (error: IOException) {
            ensureActive()
            if (defaultPage && cache?.isFile == true && cache.length() <= MAX_JSON) {
                response = runCatching { JSONObject(cache.readText()) }.getOrElse { throw error }
                cached = true
            } else throw error
        }
        val data = response.getJSONArray("data")
        CatalogPage((0 until data.length()).mapNotNull { parseTrack(data.getJSONObject(it)) },
            if (!cached && data.length() == PAGE_SIZE) offset + data.length() else null, cached)
    }

    /** Invoked by Media3 on its loading thread: refresh expiring links and try advertised nodes. */
    fun resolve(id: String, downloading: Boolean = false): String {
        require(id.matches(Regex("[a-zA-Z0-9]{1,40}")))
        val item = json("$API/tracks/$id?app_name=OleniyMusic").getJSONObject("data")
        val track = parseTrack(item) ?: throw IOException("Трек удалён или недоступен")
        if (downloading && !track.downloadAllowed) throw IOException("Автор не разрешил скачивание этого трека")
        val candidates = mediaCandidates(item, downloading).ifEmpty {
            listOf("$API/tracks/$id/${if (downloading) "download" else "stream"}?app_name=OleniyMusic")
        }
        for (candidate in candidates) {
            var url = candidate
            for (redirect in 0..4) {
                if (Thread.currentThread().isInterrupted) throw java.io.InterruptedIOException()
                if (safeHttps(url).isEmpty()) break
                try {
                    http.newCall(Request.Builder().url(url).header("Range", "bytes=0-0").build()).execute().use { response ->
                        if (response.code in listOf(301, 302, 303, 307, 308)) {
                            url = response.header("Location")?.let { URI(url).resolve(it).toString() }.orEmpty()
                        } else {
                            if (response.isSuccessful && response.header("Content-Type").orEmpty().substringBefore(';')
                                    .lowercase().let { it.startsWith("audio/") || it == "application/octet-stream" || it == "video/mp4" }) {
                                return url
                            }
                            url = ""
                        }
                    }
                } catch (_: IOException) { break }
                if (url.isBlank()) break
            }
        }
        throw IOException("Аудио временно недоступно на узлах Audius. Попробуйте другой трек")
    }
}
