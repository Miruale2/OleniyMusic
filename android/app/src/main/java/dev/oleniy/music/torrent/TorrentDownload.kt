package dev.oleniy.music.torrent

import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import java.io.File
import java.io.RandomAccessFile
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicInteger

/** Small bounded BEP 15/9/3 downloader. Four TCP peers; integrity verified before writing. */
internal class TorrentDownload(private val discovery: ((ByteArray) -> List<PeerAddress>)? = null) {
    private val random=SecureRandom()
    private val peerId=ByteArray(20).also { random.nextBytes(it); "-OM0600-".toByteArray().copyInto(it) }
    private val trackers=listOf("tracker.opentrackr.org" to 1337,"open.stealth.si" to 80,
        "tracker.torrent.eu.org" to 451,"exodus.desync.com" to 6969)

    private fun peers(host: String, port: Int, hash: ByteArray): List<PeerAddress> {
        val address=InetAddress.getAllByName(host).firstOrNull { it.address.size==4 && publicPeer(it.address,port)!=null }
            ?: return emptyList()
        DatagramSocket().use { socket ->
            socket.connect(address,port); socket.soTimeout=4000
            fun exchange(request: ByteArray, transaction: Int, action: Int): ByteArray {
                socket.send(DatagramPacket(request,request.size))
                val result=DatagramPacket(ByteArray(65507),65507); socket.receive(result)
                require(result.length>=8)
                val buffer=ByteBuffer.wrap(result.data,0,result.length)
                require(buffer.int==action && buffer.int==transaction) { "Некорректный tracker-ответ" }
                return result.data.copyOf(result.length)
            }
            val transaction=random.nextInt()
            val connection=exchange(ByteBuffer.allocate(16).putLong(0x41727101980L).putInt(0).putInt(transaction).array(),transaction,0)
            require(connection.size>=16)
            val id=ByteBuffer.wrap(connection).getLong(8); val announce=random.nextInt()
            val response=exchange(ByteBuffer.allocate(98).putLong(id).putInt(1).putInt(announce)
                .put(hash).put(peerId).putLong(0).putLong(1).putLong(0).putInt(2).putInt(0)
                .putInt(random.nextInt()).putInt(80).putShort(6881.toShort()).array(),announce,1)
            require(response.size>=20 && (response.size-20)%6==0)
            return (20 until response.size step 6).mapNotNull { i ->
                val p=((response[i+4].toInt() and 255) shl 8) or (response[i+5].toInt() and 255)
                publicPeer(response.copyOfRange(i,i+4),p)
            }.distinct().take(100)
        }
    }

    suspend fun download(infoHash: String, directory: File, freeBytes: Long,
                         progress: suspend (String) -> Unit): Pair<TorrentManifest, File> = withContext(Dispatchers.IO) {
        require(infoHash.matches(Regex("[0-9a-fA-F]{40}"))) { "Нужен BitTorrent v1 info-hash" }
        val hash=infoHash.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        directory.mkdirs()
        progress("Поиск пиров на torrent-трекерах")
        val addresses=discovery?.invoke(hash) ?: coroutineScope { trackers.map { (host,port) -> async {
            runCatching { peers(host,port,hash) }.getOrDefault(emptyList())
        } }.awaitAll().flatten().distinct().take(100) }
        require(addresses.isNotEmpty()) { "Нет доступных пиров. Нужны сиды и доступ к UDP-трекерам" }
        progress("Получение torrent-метаданных · пиров ${addresses.size}")
        val metadata=withTimeout(90_000) { coroutineScope {
            val result=CompletableDeferred<ByteArray>()
            val remaining=AtomicInteger(addresses.take(16).size)
            val tasks=addresses.take(16).map { address -> launch {
                try {
                    val metadataContext=currentCoroutineContext()
                    PeerWire(address,hash,peerId).use { wire ->
                        val info=wire.metadata { metadataContext.ensureActive() }
                        TorrentManifest.parse(info,hash)
                        result.complete(info)
                    }
                } catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) { }
                finally { if (remaining.decrementAndGet()==0 && !result.isCompleted)
                    result.completeExceptionally(java.io.IOException("Пиры не отдали подходящие метаданные")) }
            } }
            try { result.await() } finally { tasks.forEach { it.cancel() } }
        } }
        val manifest=TorrentManifest.parse(metadata,hash)
        require(manifest.size * 2 < freeBytes - 128L*1024*1024) { "Недостаточно места для раздачи и обработки аудио" }
        val file=File(directory,"pieces.download")
        val checked=BooleanArray(manifest.count)
        val lock=Any()
        RandomAccessFile(file,"rw").use { data ->
            data.setLength(manifest.size)
            val needed=manifest.files.filter { it.audio && it.length>0 }.flatMap { audio ->
                ((audio.offset/manifest.pieceLength).toInt()..((audio.offset+audio.length-1)/manifest.pieceLength).toInt()).toList()
            }.distinct()
            val queue=Channel<Int>(Channel.UNLIMITED)
            needed.forEach { queue.trySend(it) }
            val done=AtomicInteger()
            coroutineScope {
                val workers=(0 until minOf(4,addresses.size)).map { worker -> launch {
                    val workerContext=currentCoroutineContext()
                    var failures=0; var peerIndex=worker; var wire: PeerWire?=null
                    try {
                        while (isActive && done.get()<needed.size && failures<40) {
                            val index=withTimeoutOrNull(2000) { queue.receive() } ?: continue
                            if (checked[index]) continue
                            try {
                                if (wire==null) wire=PeerWire(addresses[peerIndex%addresses.size],hash,peerId)
                                val bytes=wire.piece(index,manifest.length(index)) { workerContext.ensureActive() }
                                require(manifest.verifies(index,bytes)) { "SHA-1 куска не совпадает" }
                                synchronized(lock) { data.seek(index.toLong()*manifest.pieceLength); data.write(bytes); checked[index]=true }
                                val complete=done.incrementAndGet()
                                progress("P2P · $complete / ${needed.size} проверенных кусков · до 4 пиров")
                            } catch (cancelled: CancellationException) { queue.trySend(index); throw cancelled }
                            catch (_: Exception) { failures++; peerIndex++; wire?.close(); wire=null; queue.trySend(index) }
                        }
                    } finally { wire?.close() }
                } }
                workers.joinAll()
            }
            queue.close()
            require(needed.all { checked[it] }) { "Пиры недоступны или не отдали все куски. Попробуй раздачу с большим числом сидов" }
        }
        manifest to file
    }
}
