package dev.oleniy.music.playback

import dev.oleniy.music.data.HitmoxCatalog
import dev.oleniy.music.data.Track
import java.util.Locale

/** Explicit metadata only; unknown genre must never turn into an unrelated top-chart feed. */
object RadioPolicy {
    fun initialQueue(items: List<Track>, selected: Track, enabled: Boolean): List<Track> =
        (if (enabled) listOf(selected) else items).filter { it.status == "ready" }

    fun genre(value: String): String? {
        if (value.isNotBlank() && value in HitmoxCatalog.GENRES) return value
        val text = value.trim().lowercase(Locale.ROOT)
        return when (text) {
            "pop", "поп", "pop/rock", "russian pop" -> "2"
            "rock", "рок" -> "6"
            "alternative", "альтернатива", "alternative rock", "alternative & indie" -> "7"
            "indie", "indie pop", "инди" -> "18"
            "punk", "punk rock", "панк" -> "12"
            "post-punk", "пост-панк" -> "213"
            "russian rock", "русский рок" -> "76"
            "hip-hop/rap", "hip hop/rap", "hip-hop", "rap", "рэп и хип-хоп" -> "3"
            "русский рэп", "russian hip-hop" -> "75"
            "electronic", "electronica", "электроника" -> "8"
            "dance", "танцевальная" -> "11"
            "metal", "heavy metal", "металл" -> "10"
            "jazz", "джаз" -> "39"
            "r&b/soul", "r&b" -> "19"
            "soul", "соул" -> "24"
            "blues", "блюз" -> "17"
            "country", "кантри" -> "42"
            "folk", "singer/songwriter", "folk-rock", "фолк" -> "216"
            "classical", "классическая музыка" -> "114"
            else -> null
        }
    }

    fun candidates(tracks: List<Track>, genre: String, excluded: Set<String>): List<Track> =
        tracks.filter { it.status == "ready" && it.genre == genre && it.id !in excluded }
            .distinctBy { it.id }.take(12)
}
