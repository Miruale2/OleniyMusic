package dev.oleniy.music.artwork

import android.graphics.BitmapFactory
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

/** Independent from playback and our authenticated backend; API keys are not required. */
class ArtworkRepository(
    private val directory: File,
    private val http: OkHttpClient = OkHttpClient.Builder().connectTimeout(8, TimeUnit.SECONDS)
        .readTimeout(15, TimeUnit.SECONDS).callTimeout(25, TimeUnit.SECONDS).followRedirects(false).build(),
    private val dimensions: (File) -> Pair<Int, Int> = { file ->
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, options)
        options.outWidth to options.outHeight
    },
    private val minimumIntervalMs: Long = 3100,
) {
    private val gate = Mutex()
    private val searchGate = Mutex()
    private var lastSearch = 0L
    private val memory = linkedMapOf<String, Pair<Long, String?>>()
    companion object {
        private const val DAY = 24L * 60 * 60 * 1000
        private const val MAX_IMAGE = 16L * 1024 * 1024
    }

    /** Shared cached search metadata for artwork and genre radio; no duplicate Apple requests. */
    suspend fun matchingSong(query: ArtworkQuery): JSONObject? = withContext(Dispatchers.IO) {
        if (query.artist.isBlank() || query.title.isBlank()) return@withContext null
        searchGate.withLock {
            ensureActive()
            directory.mkdirs()
            val record = File(directory, "${query.key}.search.json")
            val now = System.currentTimeMillis()
            val cached = runCatching { JSONObject(record.readText()) }.getOrNull()
            if (cached != null && cached.optLong("expires") > now) {
                return@withLock ArtworkMatching.select(query, cached.getJSONArray("results"))
            }
            val wait = minimumIntervalMs - (System.nanoTime()/1_000_000 - lastSearch)
            if (wait > 0) delay(wait)
            ensureActive()
            lastSearch = System.nanoTime()/1_000_000
            val response = fetch(query.url, 2L*1024*1024) ?: throw IOException("iTunes search unavailable")
            val results = JSONObject(response.toString(Charsets.UTF_8)).getJSONArray("results")
            runCatching {
                val temporary = File(record.path + ".partial")
                temporary.writeText(JSONObject().put("expires", now + 7*DAY).put("results", results).toString())
                check(temporary.renameTo(record))
            }
            ArtworkMatching.select(query, results)
        }
    }

    suspend fun find(query: ArtworkQuery): String? = withContext(Dispatchers.IO) {
        if (query.artist.isBlank() || query.title.isBlank()) return@withContext null
        gate.withLock {
            ensureActive()
            val now = System.currentTimeMillis()
            val id = query.key
            memory[id]?.takeIf { it.first > now && (it.second == null || File(it.second!!).isFile) }
                ?.let { return@withLock it.second }
            directory.mkdirs()
            val record = File(directory, "$id.json")
            val image = File(directory, "$id.jpg")
            runCatching { JSONObject(record.readText()) }.getOrNull()?.let { entry ->
                if (entry.optLong("expires") > now && (!entry.optBoolean("found") || image.isFile)) {
                    val path = image.absolutePath.takeIf { entry.optBoolean("found") }
                    remember(id, entry.optLong("expires"), path)
                    return@withLock path
                }
            }
            try {
                val selected = matchingSong(query)
                if (selected == null) {
                    save(record, id, now + 7*DAY, null)
                    return@withLock null
                }
                for (candidate in ArtworkMatching.artworkCandidates(selected.optString("artworkUrl100"))) {
                    ensureActive()
                    val downloaded = runCatching { fetch(candidate, MAX_IMAGE) }.getOrNull() ?: continue
                    val temporary = File(directory, "$id.partial")
                    try {
                        temporary.writeBytes(downloaded)
                        val (width, height) = runCatching { dimensions(temporary) }.getOrDefault(-1 to -1)
                        val expected = when {
                            candidate.endsWith("3000x3000bb.jpg") -> 3000
                            candidate.endsWith("1000x1000bb.jpg") -> 1000
                            else -> 1
                        }
                        // A server can return HTTP 200 but a small placeholder. Verify actual dimensions.
                        if (width < expected || height < expected || width > 10000 || height > 10000) continue
                        check(temporary.renameTo(image))
                        save(record, id, now + 30*DAY, image.absolutePath)
                        return@withLock image.absolutePath
                    } finally { temporary.delete() }
                }
                // Short-lived negative cache for CDN failures; preserve the original provider cover.
                save(record, id, now + 30*60*1000, null)
                null
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) {
                save(record, id, now + 30*60*1000, null)
                null
            }
        }
    }

    private fun fetch(original: String, maximum: Long): ByteArray? {
        var url = original
        repeat(4) {
            if (Thread.currentThread().isInterrupted) throw java.io.InterruptedIOException()
            val allowed = url.startsWith("https://itunes.apple.com/search?") || ArtworkMatching.appleImage(url)
            if (!allowed) return null
            http.newCall(Request.Builder().url(url).header("User-Agent", "OleniyMusic/0.5").build()).execute().use { response ->
                if (response.code in listOf(301,302,303,307,308)) {
                    url = response.header("Location")?.let { java.net.URI(url).resolve(it).toString() } ?: return null
                } else {
                    if (!response.isSuccessful || response.body.contentLength() > maximum) return null
                    val output = java.io.ByteArrayOutputStream()
                    response.body.byteStream().use { input ->
                        val buffer = ByteArray(16384)
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            if (output.size() + count > maximum) return null
                            output.write(buffer, 0, count)
                        }
                    }
                    return output.toByteArray()
                }
            }
        }
        return null
    }
    private fun remember(id: String, expires: Long, path: String?) {
        if (memory.size >= 1000) memory.remove(memory.keys.first())
        memory[id] = expires to path
    }
    private fun save(record: File, id: String, expires: Long, path: String?) {
        remember(id, expires, path)
        runCatching {
            val temporary = File(record.path + ".partial")
            temporary.writeText(JSONObject().put("expires", expires).put("found", path != null).toString())
            check(temporary.renameTo(record))
            trimCache()
        }
    }
    private fun trimCache() {
        val images = directory.listFiles()?.filter { it.extension == "jpg" }?.sortedBy { it.lastModified() }.orEmpty()
        var total = images.sumOf { it.length() }
        for (image in images) {
            if (total <= 100L*1024*1024) break
            total -= image.length(); image.delete(); File(directory, image.nameWithoutExtension + ".json").delete()
            memory.remove(image.nameWithoutExtension)
        }
        directory.listFiles()?.filter { it.extension == "json" }?.sortedByDescending { it.lastModified() }
            ?.drop(5000)?.forEach(File::delete)
    }
}
