package dev.oleniy.music

import android.app.Application
import androidx.room.Room
import dev.oleniy.music.data.*
import kotlinx.coroutines.*
import dev.oleniy.music.storage.CompactAudioStore
import dev.oleniy.music.stats.StatisticsRepository
import dev.oleniy.music.artwork.ArtworkRepository

class MusicApplication : Application() {
    lateinit var graph: AppGraph
        private set
    override fun onCreate() {
        super.onCreate()
        graph = AppGraph(this)
    }
}

class AppGraph(context: Application) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    val sessions = SessionStore(context, scope)
    val preferences = UserPreferences(context)
    val localImports = kotlinx.coroutines.sync.Mutex()
    val database = Room.databaseBuilder(context, MusicDatabase::class.java, "music-v2.db")
        .addMigrations(MusicDatabase.MIGRATION_1_2, MusicDatabase.MIGRATION_2_3).build()
    val api = ApiClient(sessions)
    val catalog = OnlineCatalog(java.io.File(context.cacheDir, "catalog/trending.json"))
    val hitmox = HitmoxCatalog(java.io.File(context.cacheDir, "catalog/hitmox-top.html"))
    val repository = MusicRepository(context, database, api)
    val offline = CompactAudioStore(context)
    val artwork = ArtworkRepository(java.io.File(context.cacheDir, "itunes-artwork"))
    val statistics = StatisticsRepository(database.listening(), sessions, scope)
    init { scope.launch { repository.seed() } }
}
