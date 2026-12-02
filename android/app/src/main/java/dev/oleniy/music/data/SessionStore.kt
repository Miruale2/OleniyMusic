package dev.oleniy.music.data

import android.content.Context
import androidx.datastore.preferences.core.*
import androidx.datastore.preferences.preferencesDataStore
import dev.oleniy.music.Vault
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import java.net.URI
import java.util.UUID

private val Context.settings by preferencesDataStore("settings-v2")

data class SessionState(
    val base: String = "", val email: String = "", val name: String = "",
    val userId: String = "", val token: String = "",
) {
    val signedIn: Boolean get() = token.isNotEmpty() && userId.isNotEmpty()
    val scope: String get() = if (signedIn) UUID.nameUUIDFromBytes("$base|$userId".toByteArray()).toString() else ""
}

object ServerAddress {
    fun normalize(raw: String): String {
        val uri = URI(raw.trim())
        val host = requireNotNull(uri.host) { "Введите адрес сервера" }.lowercase()
        require(uri.userInfo == null && uri.query == null && uri.fragment == null &&
            (uri.path.isNullOrEmpty() || uri.path == "/")) { "Нужен адрес без /api и параметров" }
        val octets = host.split('.').mapNotNull(String::toIntOrNull)
        val local = host == "localhost" || host == "[::1]" || (octets.size == 4 && octets.all { it in 0..255 } &&
            (octets[0] == 10 || octets[0] == 127 || octets[0] == 192 && octets[1] == 168 ||
                octets[0] == 172 && octets[1] in 16..31))
        require(uri.scheme == "https" || uri.scheme == "http" && local) { "HTTPS обязателен; HTTP разрешён только в локальной сети" }
        require(uri.port == -1 || uri.port in 1..65535) { "Неверный порт" }
        return raw.trim().trimEnd('/')
    }

    fun sameOrigin(first: String, second: String): Boolean = runCatching {
        val a = URI(first); val b = URI(second)
        fun port(uri: URI) = if (uri.port >= 0) uri.port else if (uri.scheme == "https") 443 else 80
        a.scheme == b.scheme && a.host.equals(b.host, true) && port(a) == port(b)
    }.getOrDefault(false)
}

class SessionStore(private val context: Context, scope: CoroutineScope) {
    private val vault = Vault(context)
    private val state = MutableStateFlow(SessionState())
    val current: StateFlow<SessionState> = state.asStateFlow()
    @Volatile private var token = ""
    private val baseKey = stringPreferencesKey("base")
    private val userKey = stringPreferencesKey("user")
    private val nameKey = stringPreferencesKey("name")
    private val emailKey = stringPreferencesKey("email")
    private val profileKey = stringPreferencesKey("local-profile-name")
    val profileName = context.settings.data.map { it[profileKey] ?: "Слушатель" }
        .catch { emit("Слушатель") }.stateIn(scope, SharingStarted.Eagerly, "Слушатель")

    suspend fun renameProfile(name: String) {
        val clean = name.trim()
        require(clean.length in 1..60) { "Имя должно содержать от 1 до 60 символов" }
        context.settings.edit { it[profileKey] = clean }
    }

    init {
        scope.launch {
            token = vault.token()
            context.settings.data.catch { emit(emptyPreferences()) }.collect { data ->
                state.value = SessionState(
                    data[baseKey] ?: vault.prefs().getString("server", "").orEmpty(),
                    data[emailKey] ?: vault.prefs().getString("email", "").orEmpty(),
                    data[nameKey].orEmpty(), data[userKey].orEmpty(), token
                )
            }
        }
    }

    suspend fun save(base: String, email: String, name: String, user: String, authorization: String) {
        vault.saveToken(authorization); token = authorization
        context.settings.edit { it[baseKey] = base; it[emailKey] = email; it[nameKey] = name; it[userKey] = user }
        state.value = SessionState(base, email, name, user, token)
    }

    suspend fun clear() {
        token = ""; vault.clear()
        context.settings.edit { it.remove(userKey); it.remove(nameKey) }
        state.value = state.value.copy(userId = "", name = "", token = "")
    }
}
