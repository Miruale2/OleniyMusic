@file:OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
package dev.oleniy.music.stats

import dev.oleniy.music.data.SessionStore
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.*
import java.time.LocalDate
import java.util.concurrent.atomic.AtomicLong

/** Device-only statistics. No analytics network requests or identifiers are sent anywhere. */
class StatisticsRepository(private val dao: ListeningDao, sessions: SessionStore, scope: CoroutineScope) {
    private data class Batch(val generation: Long, val rows: List<HeardUpdate>)
    private val writes = Channel<Batch>(Channel.UNLIMITED)
    private val generation = AtomicLong(0)
    private val lock = kotlinx.coroutines.sync.Mutex()

    init {
        scope.launch {
            for (batch in writes) {
                lock.lock()
                try {
                    if (batch.generation != generation.get()) continue
                    dao.save(batch.rows.map { row -> ListeningEntry(row.id, row.sessionId, row.track.scope,
                        row.track.id, row.track.title, row.track.artist, row.day, row.startedAt,
                        row.listenedMs, row.plays, row.lastHeardAt) })
                } catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) { /* A disk failure must not stop audio playback. */ }
                finally { lock.unlock() }
            }
        }
    }

    fun record(rows: List<HeardUpdate>) {
        if (rows.isNotEmpty()) writes.trySend(Batch(generation.get(), rows))
    }
    fun revision(): Long = generation.get()

    private val day = flow {
        while (currentCoroutineContext().isActive) { emit(LocalDate.now()); delay(60_000) }
    }.distinctUntilChanged()

    val statistics = combine(sessions.current.map { it.scope }.distinctUntilChanged(), day) { account, date -> account to date }
        .flatMapLatest { (account, date) ->
            val weekStart = date.minusDays(6).toString()
            combine(dao.summary(account, ""), dao.summary(account, date.toString()),
                dao.summary(account, weekStart), dao.days(account, weekStart), dao.top(account)) { all, today, week, days, top ->
                Statistics(all, today, week, days, top)
            }
        }

    suspend fun clear(scope: String) {
        lock.lock()
        try { generation.incrementAndGet(); dao.clear(scope) }
        finally { lock.unlock() }
    }
}
