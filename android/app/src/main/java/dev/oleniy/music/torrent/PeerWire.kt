package dev.oleniy.music.torrent

import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.util.BitSet

internal data class PeerAddress(val host: java.net.InetAddress, val port: Int)

/** BEP 3 TCP + BEP 10/9 metadata. Download-only; never advertises local pieces. */
internal class PeerWire(address: PeerAddress, hash: ByteArray, peerId: ByteArray) : AutoCloseable {
    private val socket = Socket()
    private val input: DataInputStream
    private val output: DataOutputStream
    private var choked = true
    private var available: BitSet? = null
    var metadataId = 0; private set
    var metadataSize = 0; private set
    init {
        try {
            socket.connect(InetSocketAddress(address.host, address.port), 5000)
            socket.soTimeout = 6000
            input = DataInputStream(socket.getInputStream()); output = DataOutputStream(socket.getOutputStream())
            val handshake = ByteArray(68)
            handshake[0] = 19; "BitTorrent protocol".toByteArray().copyInto(handshake, 1)
            handshake[25] = 0x10; hash.copyInto(handshake, 28); peerId.copyInto(handshake, 48)
            output.write(handshake); output.flush()
            val response = ByteArray(68).also(input::readFully)
            require(response[0] == 19.toByte() && response.copyOfRange(1,20).toString(Charsets.US_ASCII) == "BitTorrent protocol" &&
                response.copyOfRange(28,48).contentEquals(hash)) { "Неверный handshake пира" }
            send(2) // interested
            if (response[25].toInt() and 0x10 != 0) send(20, byteArrayOf(0) + Bencode.encode(
                mapOf("m" to mapOf("ut_metadata" to 1L), "reqq" to 8L)))
        } catch (error: Throwable) { socket.close(); throw error }
    }
    private fun send(id: Int, data: ByteArray = byteArrayOf()) {
        output.writeInt(data.size+1); output.writeByte(id); output.write(data); output.flush()
    }
    private fun message(): Pair<Int, ByteArray> {
        repeat(200) {
            val size = input.readInt()
            require(size in 0..(4*1024*1024+1024)) { "Слишком большое сообщение пира" }
            if (size > 0) return input.readUnsignedByte() to ByteArray(size-1).also(input::readFully)
        }
        error("Пир не отвечает")
    }
    private fun control(id: Int, data: ByteArray) {
        when (id) {
            0 -> choked = true
            1 -> choked = false
            4 -> if (data.size == 4) {
                val index = ByteBuffer.wrap(data).int
                if (index in 0..400000) available?.set(index)
            }
            5 -> {
                require(data.size <= 50001)
                available = BitSet().apply { data.forEachIndexed { i, b ->
                    for (bit in 0..7) if (b.toInt() and (128 shr bit) != 0) set(i*8+bit)
                } }
            }
            20 -> if (data.firstOrNull() == 0.toByte()) {
                val map = Bencode.decode(data.copyOfRange(1,data.size)).value.dictionary()
                metadataId = ((map["m"] as? Map<*, *>)?.get("ut_metadata") as? Long)?.toInt()?.takeIf { it in 1..255 } ?: 0
                metadataSize = (map["metadata_size"] as? Long)?.toInt()?.takeIf { it in 1..4*1024*1024 } ?: 0
            }
        }
    }
    fun metadata(active: () -> Unit): ByteArray {
        for (attempt in 0 until 60) {
            active()
            if (metadataId > 0 && metadataSize > 0) break
            val (id, data) = message(); control(id, data)
        }
        require(metadataId > 0 && metadataSize > 0) { "Пир не поддерживает magnet-метаданные" }
        val result = ByteArray(metadataSize)
        for (piece in 0 until (metadataSize+16383)/16384) {
            active()
            send(20, byteArrayOf(metadataId.toByte()) + Bencode.encode(mapOf("msg_type" to 0L, "piece" to piece.toLong())))
            var received = false
            for (attempt in 0 until 200) {
                active()
                val (id,data) = message()
                if (id == 20 && data.firstOrNull() == 1.toByte()) {
                    val decoded = Bencode.decode(data,1)
                    val map = decoded.value.dictionary()
                    require(map.number("msg_type") == 1L && map.number("piece") == piece.toLong()) { "Пир отклонил метаданные" }
                    require(map.number("total_size") == metadataSize.toLong())
                    val offset = piece*16384; val length = minOf(16384,metadataSize-offset)
                    require(data.size-decoded.end == length)
                    data.copyInto(result,offset,decoded.end); received=true; break
                } else control(id,data)
            }
            require(received) { "Пир не отдал метаданные" }
        }
        return result
    }
    fun piece(index: Int, size: Int, active: () -> Unit): ByteArray {
        var attempts=0
        while (choked) {
            active(); require(++attempts < 200) { "Пир не разрешил загрузку" }
            val (id,data)=message(); control(id,data)
        }
        require(available?.get(index) != false) { "У пира нет куска" }
        val bytes=ByteArray(size); val count=(size+16383)/16384
        val received=BitSet(count)
        var requested=0; var done=0; var messages=0
        while (done<count) {
            active()
            while (requested<count && requested-done<8) {
                val begin=requested*16384; val length=minOf(16384,size-begin)
                send(6,ByteBuffer.allocate(12).putInt(index).putInt(begin).putInt(length).array()); requested++
            }
            require(++messages < count*8+400) { "Пир не отдаёт кусок" }
            val (id,data)=message()
            if (id==7) {
                require(data.size>=8)
                val buffer=ByteBuffer.wrap(data); val number=buffer.int; val begin=buffer.int
                require(number==index && begin>=0 && begin%16384==0 && begin/16384<requested)
                val length=minOf(16384,size-begin)
                require(data.size-8==length)
                if (!received[begin/16384]) { data.copyInto(bytes,begin,8); received.set(begin/16384); done++ }
            } else { control(id,data); require(!choked) { "Пир приостановил передачу" } }
        }
        return bytes
    }
    override fun close() { socket.close() }
}

internal fun publicPeer(bytes: ByteArray, port: Int): PeerAddress? {
    if (bytes.size!=4 || port !in 1..65535) return null
    val a=bytes[0].toInt() and 255; val b=bytes[1].toInt() and 255
    if (a==0 || a==10 || a==127 || a>=224 || a==169 && b==254 || a==172 && b in 16..31 ||
        a==192 && (b==168 || b==0 || b==2) || a==100 && b in 64..127 || a==198 && b in 18..19) return null
    return PeerAddress(java.net.InetAddress.getByAddress(bytes),port)
}
