package dev.oleniy.music.artwork

import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.net.URLEncoder
import java.security.MessageDigest
import java.text.Normalizer
import java.util.Locale

/** Native URLSearchParams equivalent: UTF-8 form query encoding, never string interpolation. */
class URLSearchParams {
    private val parameters = mutableListOf<Pair<String, String>>()
    fun append(name: String, value: String) { parameters += name to value }
    override fun toString(): String = parameters.joinToString("&") { (name, value) ->
        URLEncoder.encode(name, "UTF-8") + "=" + URLEncoder.encode(value, "UTF-8")
    }
}

data class ArtworkQuery(val artist: String, val title: String, val album: String = "") {
    val key: String get() = MessageDigest.getInstance("SHA-256").digest(
        listOf(artist, title, album).joinToString("\u0000") { ArtworkMatching.normalize(it) }.toByteArray(Charsets.UTF_8)
    ).joinToString("") { "%02x".format(it.toInt() and 255) }
    val url: String get() {
        val parameters = URLSearchParams().apply {
            append("term", "${artist.trim()} ${title.trim()}")
            append("entity", "song")
            append("limit", "10")
        }
        return "https://itunes.apple.com/search?$parameters"
    }
}

object ArtworkMatching {
    fun normalize(value: String): String = Normalizer.normalize(value, Normalizer.Form.NFKD)
        .replace(Regex("\\p{M}+"), "").lowercase(Locale.ROOT).replace('ё', 'е')
        .replace(Regex("[^\\p{L}\\p{N}]+"), " ").trim().replace(Regex("\\s+"), " ")

    private val versions = linkedMapOf(
        "remix" to setOf("remix", "ремикс", "mix", "микс"),
        "cover" to setOf("cover", "кавер", "tribute", "трибьют", "karaoke", "караоке"),
        "live" to setOf("live", "концерт", "концертная", "концертный", "концертное", "концерте", "concert"),
        "acoustic" to setOf("acoustic", "акустика", "акустическая", "акустический"),
        "speed" to setOf("sped", "speed", "slowed", "nightcore", "ускоренная", "замедленная"),
        "instrumental" to setOf("instrumental", "инструментал", "инструментальная"),
    )
    private fun flags(value: String): Set<String> {
        // Split normalized Unicode words explicitly: JVM/Android regex \b rules differ.
        val words = normalize(value).split(' ').toSet()
        return versions.filterValues { markers -> markers.any { it in words } }.keys
    }

    private fun similarity(first: String, second: String): Double {
        if (first.isBlank() || second.isBlank()) return 0.0
        if (first == second) return 1.0
        val a = first.split(' ').toSet(); val b = second.split(' ').toSet()
        return 2.0 * a.intersect(b).size / (a.size + b.size)
    }

    fun select(query: ArtworkQuery, results: JSONArray): JSONObject? {
        val artist = normalize(query.artist); val title = normalize(query.title); val album = normalize(query.album)
        val requestedVersions = flags(query.title + " " + query.album)
        var best: JSONObject? = null
        var bestScore = 0.0
        for (index in 0 until minOf(results.length(), 10)) {
            val result = results.optJSONObject(index) ?: continue
            if (result.optString("kind", "song") != "song") continue
            val candidateTitle = result.optString("trackName")
            val candidateAlbum = result.optString("collectionName")
            // Match version in both track and collection (e.g. a live album).
            if (flags(candidateTitle + " " + candidateAlbum) != requestedVersions) continue
            val artistScore = similarity(artist, normalize(result.optString("artistName")))
            val titleScore = similarity(title, normalize(candidateTitle))
            if (artistScore < 0.8 || titleScore < 0.84) continue
            if (artworkCandidates(result.optString("artworkUrl100")).isEmpty()) continue
            val albumScore = if (album.isBlank()) 0.0 else similarity(album, normalize(candidateAlbum))
            // Exact artist/title are decisive; album resolves duplicate releases.
            val score = artistScore * 4 + titleScore * 5 + albumScore * 2
            if (score > bestScore) { bestScore = score; best = result }
        }
        return best
    }

    fun appleImage(value: String): Boolean = runCatching {
        val uri = URI(value)
        uri.scheme == "https" && uri.rawUserInfo == null && uri.port in listOf(-1, 443) &&
            uri.host?.lowercase(Locale.ROOT)?.let { it == "mzstatic.com" || it.endsWith(".mzstatic.com") } == true
    }.getOrDefault(false)

    fun artworkCandidates(original: String): List<String> {
        if (!appleImage(original)) return emptyList()
        // Only replace the final, exact artwork component; never a substring of another URL.
        if (!original.endsWith("100x100bb.jpg")) return listOf(original)
        val prefix = original.removeSuffix("100x100bb.jpg")
        return listOf(prefix + "3000x3000bb.jpg", prefix + "1000x1000bb.jpg", original)
    }
}
