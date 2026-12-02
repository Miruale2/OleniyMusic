package dev.oleniy.music.data

import android.content.Context
import androidx.datastore.preferences.core.*
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

private val Context.musicPreferences by preferencesDataStore("music-preferences")

enum class AudioQuality(val kbps: Int, val label: String, val detail: String) {
    COMPACT(64, "64 кбит/с", "Компактно · около 1,9 МБ за 4 минуты"),
    BALANCED(128, "128 кбит/с", "Баланс · около 3,8 МБ за 4 минуты"),
    HIGH(320, "320 кбит/с", "Высокое · около 9,6 МБ за 4 минуты"),
    ORIGINAL(0, "Оригинал", "Без перекодирования · размер исходника");

    fun matchesStored(codec: String): Boolean = if (this == ORIGINAL) codec == "исходный" else
        codec.startsWith("AAC · цель $kbps кбит/с") || codec == "AAC $kbps кбит/с"

    companion object {
        // Keep the storage choice of existing installs until explicitly changed.
        fun fromKbps(value: Int): AudioQuality = entries.firstOrNull { it.kbps == value } ?: COMPACT
    }
}

enum class AppDesign(val label: String, val detail: String) {
    GOOGLE("Google", "Мягкие формы · сине-фиолетовая · светлая/тёмная по системе"),
    CYBERPUNK("Киберпанк", "Ночной город · жёлтый и циан · срезанные углы"),
    FOREST("Лес", "Тёплый светлый фон · зелёные акценты · округлые формы"),
    MONO("Моно", "Чёрный и белый · строгие линии · минимум цвета");

    companion object {
        fun fromId(value: String?) = entries.firstOrNull { it.name == value } ?: GOOGLE
    }
}

data class MusicPreferences(val quality: AudioQuality = AudioQuality.COMPACT, val design: AppDesign = AppDesign.GOOGLE)

class UserPreferences(private val context: Context) {
    private val quality = intPreferencesKey("audio-kbps")
    private val design = stringPreferencesKey("design")
    val values = context.musicPreferences.data.catch { error ->
        if (error is java.io.IOException) emit(emptyPreferences()) else throw error
    }.map { MusicPreferences(AudioQuality.fromKbps(it[quality] ?: 64), AppDesign.fromId(it[design])) }

    suspend fun current() = values.first()
    suspend fun setQuality(value: AudioQuality) { context.musicPreferences.edit { it[quality] = value.kbps } }
    suspend fun setDesign(value: AppDesign) { context.musicPreferences.edit { it[design] = value.name } }
}
