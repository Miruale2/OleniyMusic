package dev.oleniy.music.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit

class ApiFailure(message: String, val code: Int = 0) : IOException(message)

class ApiClient(val sessions: SessionStore) {
    val http: OkHttpClient = OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS).followRedirects(false).followSslRedirects(false).build()

    suspend fun call(path: String, method: String = "GET", body: JSONObject? = null,
                     baseOverride: String? = null, anonymous: Boolean = false): JSONObject = withContext(Dispatchers.IO) {
        val session = sessions.current.value
        val base = baseOverride ?: session.base
        if (base.isBlank()) throw ApiFailure("Подключите свой сервер в настройках")
        val request = Request.Builder().url(base + path).header("Accept", "application/json")
        if (!anonymous && session.signedIn && ServerAddress.sameOrigin(base, session.base))
            request.header("Authorization", "Bearer " + session.token)
        val payload = body?.toString()?.toRequestBody("application/json; charset=utf-8".toMediaType())
        request.method(method, if (method in listOf("POST", "PUT", "PATCH")) payload ?: ByteArray(0).toRequestBody() else payload)
        http.newCall(request.build()).execute().use { response ->
            val text = response.body.string()
            val json = runCatching { JSONObject(text) }.getOrElse { throw ApiFailure("Сервер вернул HTTP ${response.code}", response.code) }
            if (!response.isSuccessful) {
                if (response.code == 401 && !anonymous) sessions.clear()
                throw ApiFailure(json.opt("detail") as? String ?: "Ошибка запроса: HTTP ${response.code}", response.code)
            }
            json
        }
    }

    suspend fun authenticate(base: String, email: String, password: String, name: String?) {
        val normalized = ServerAddress.normalize(base)
        val body = JSONObject().put("email", email.trim()).put("password", password)
        if (name != null) body.put("display_name", name.trim())
        val result = call("/api/auth/${if (name == null) "login" else "register"}", "POST", body, normalized, true)
        val user = result.getJSONObject("user")
        sessions.save(normalized, email.trim(), user.getString("display_name"), user.getString("id"), result.getString("token"))
    }

    suspend fun tracks(): List<JSONObject> {
        val result = mutableListOf<JSONObject>()
        do {
            val page = call("/api/catalog/tracks?limit=200&offset=${result.size}")
            val items = page.getJSONArray("items")
            if (items.length() == 0) break
            for (index in 0 until items.length()) result += items.getJSONObject(index)
        } while (result.size < page.getInt("total"))
        return result
    }

    suspend fun playlistTracks(id: String): List<JSONObject> {
        val result = mutableListOf<JSONObject>()
        do {
            val page = call("/api/catalog/playlists/$id/tracks?limit=200&offset=${result.size}")
            val items = page.getJSONArray("items")
            if (items.length() == 0) break
            for (index in 0 until items.length()) result += items.getJSONObject(index)
        } while (result.size < page.getInt("total"))
        return result
    }
}
