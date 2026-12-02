package dev.oleniy.music.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import java.io.IOException
import java.net.URLEncoder
import java.util.concurrent.TimeUnit

data class TorrentResult(val id: String, val title: String, val bytes: Long, val seeders: Int, val leechers: Int,
                         val infoHash: String) {
    val magnet: String get() = "magnet:?xt=urn:btih:$infoHash&dn=" + URLEncoder.encode(title, "UTF-8")
}
data class TorrentState(val query: String = "", val loading: Boolean = false,
                        val items: List<TorrentResult> = emptyList(), val error: String = "", val searched: Boolean = false)

/** Search metadata only. No torrent engine, automatic download or execution of remote content. */
class TorrentSearch(private val http: OkHttpClient = OkHttpClient.Builder().connectTimeout(12, TimeUnit.SECONDS)
    .readTimeout(25, TimeUnit.SECONDS).followRedirects(false).build()) {
    companion object {
        fun parse(text: String): List<TorrentResult> {
            val items = JSONArray(text)
            return (0 until minOf(items.length(), 100)).mapNotNull { index ->
                val item = items.getJSONObject(index)
                val hash = item.optString("info_hash").lowercase()
                val category = item.optString("category").toIntOrNull() ?: 0
                val id = item.optString("id")
                if (id == "0" || !id.matches(Regex("[0-9]{1,20}")) ||
                    !hash.matches(Regex("[0-9a-f]{40}")) || hash.all { it=='0' } || category !in 100..199) return@mapNotNull null
                val title = item.optString("name").take(400)
                if (title.isBlank()) return@mapNotNull null
                TorrentResult(id, title, item.optString("size").toLongOrNull()?.coerceAtLeast(0) ?: 0,
                    item.optString("seeders").toIntOrNull()?.coerceAtLeast(0) ?: 0,
                    item.optString("leechers").toIntOrNull()?.coerceAtLeast(0) ?: 0, hash)
            }.distinctBy { it.infoHash }.sortedByDescending { it.seeders }
        }
    }
    suspend fun search(query: String): List<TorrentResult> = withContext(Dispatchers.IO) {
        require(query.trim().length in 2..200) { "Введите от 2 до 200 символов" }
        val url = "https://apibay.org/q.php".toHttpUrl().newBuilder()
            .addQueryParameter("q", query.trim()).addQueryParameter("cat", "100").build()
        http.newCall(Request.Builder().url(url).header("Accept", "application/json")
            .header("User-Agent", "OleniyMusic/0.5").build()).execute().use { response ->
            if (!response.isSuccessful) throw IOException("Поиск торрентов недоступен (HTTP ${response.code})")
            val result = java.io.ByteArrayOutputStream()
            response.body.byteStream().use { input ->
                val buffer = ByteArray(8192)
                while (true) {
                    ensureActive()
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (result.size() + count > 2 * 1024 * 1024) throw IOException("Слишком большой ответ индекса")
                    result.write(buffer, 0, count)
                }
            }
            parse(result.toString("UTF-8"))
        }
    }
}
