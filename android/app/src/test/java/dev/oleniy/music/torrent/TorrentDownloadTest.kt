package dev.oleniy.music.torrent

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.ByteBuffer
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class TorrentDownloadTest {
    private fun sha(bytes: ByteArray)=MessageDigest.getInstance("SHA-1").digest(bytes)
    private val payload=ByteArray(180_123) { (it*31).toByte() }
    private fun info(path: List<String> = listOf("song.mp3")): ByteArray {
        val hashes=payload.toList().chunked(32768).flatMap { sha(it.toByteArray()).toList() }.toByteArray()
        return Bencode.encode(mapOf("name" to "Test album", "piece length" to 32768L, "pieces" to hashes,
            "files" to listOf(mapOf("length" to payload.size.toLong(),"path" to path))))
    }

    @Test fun bencodeBoundsAndInfoHashAndPathsAreValidated() {
        val bytes=info(); val manifest=TorrentManifest.parse(bytes,sha(bytes))
        assertEquals(payload.size.toLong(),manifest.size)
        assertEquals("song.mp3",manifest.files.single().path)
        assertTrue(manifest.verifies(0,payload.copyOfRange(0,32768)))
        assertFalse(manifest.verifies(0,ByteArray(32768)))
        assertThrows(IllegalArgumentException::class.java) { TorrentManifest.parse(bytes,ByteArray(20)) }
        for (path in listOf(listOf("..","song.mp3"),listOf("/absolute.mp3"),listOf("a\\song.mp3"))) {
            val bad=info(path)
            assertThrows(IllegalArgumentException::class.java) { TorrentManifest.parse(bad,sha(bad)) }
        }
        for (bad in listOf("99999999:x","i01e","d1:ai1e1:ai2ee","llll")) {
            assertThrows(Exception::class.java) { Bencode.decode(bad.toByteArray()) }
        }
        assertThrows(IllegalArgumentException::class.java) { Bencode.decode(("l".repeat(34)+"e".repeat(34)).toByteArray()) }
    }

    @Test fun privatePeerAddressesAreRejected() {
        for (ip in listOf("127.0.0.1","10.0.0.1","172.16.0.1","192.168.1.1","169.254.1.1","100.64.1.1","224.0.0.1")) {
            assertNull(ip,publicPeer(InetAddress.getByName(ip).address,6881))
        }
        assertNotNull(publicPeer(InetAddress.getByName("1.1.1.1").address,6881))
        assertNull(publicPeer(InetAddress.getByName("1.1.1.1").address,0))
    }

    @Test fun completeMultiPeerDownloadUsesMetadataAndVerifiesEveryPiece() = runBlocking {
        val bytes=info(); val hash=sha(bytes)
        val directory=Files.createTempDirectory("torrent-test").toFile()
        val pool=Executors.newCachedThreadPool()
        ServerSocket(0,20,InetAddress.getLoopbackAddress()).use { server ->
            server.soTimeout=15000
            val serving=pool.submit {
                try { while (!server.isClosed) {
                    val socket=server.accept()
                    pool.submit {
                        socket.use {
                            socket.soTimeout=10000
                            val input=DataInputStream(socket.getInputStream()); val output=DataOutputStream(socket.getOutputStream())
                            fun send(id: Int,data: ByteArray) {
                                output.writeInt(data.size+1); output.writeByte(id); output.write(data); output.flush()
                            }
                            try {
                                val handshake=ByteArray(68).also(input::readFully)
                                assertArrayEquals(hash,handshake.copyOfRange(28,48))
                                output.write(handshake); output.flush()
                                send(20,byteArrayOf(0)+Bencode.encode(mapOf("m" to mapOf("ut_metadata" to 3L),"metadata_size" to bytes.size.toLong())))
                                send(1,byteArrayOf())
                                send(5,byteArrayOf(0xfc.toByte()))
                                while (true) {
                                    val length=input.readInt(); if (length==0) continue
                                    val id=input.readUnsignedByte(); val data=ByteArray(length-1).also(input::readFully)
                                    if (id==20 && data.firstOrNull()==3.toByte()) {
                                        val request=Bencode.decode(data,1).value.dictionary()
                                        val piece=request.number("piece").toInt()
                                        send(20,byteArrayOf(1)+Bencode.encode(mapOf("msg_type" to 1L,"piece" to piece.toLong(),
                                            "total_size" to bytes.size.toLong()))+bytes.copyOfRange(piece*16384,minOf(bytes.size,(piece+1)*16384)))
                                    }
                                    if (id==6) {
                                        val request=ByteBuffer.wrap(data); val index=request.int; val begin=request.int; val size=request.int
                                        val start=index*32768+begin
                                        send(7,ByteBuffer.allocate(8).putInt(index).putInt(begin).array()+payload.copyOfRange(start,start+size))
                                    }
                                }
                            } catch (_: java.io.IOException) { }
                        }
                    }
                } } catch (_: java.io.IOException) { }
            }
            try {
                val downloader=TorrentDownload { List(4) { PeerAddress(InetAddress.getLoopbackAddress(),server.localPort) } }
                val (manifest,file)=downloader.download(hash.joinToString("") { "%02x".format(it.toInt() and 255) },directory,1024L*1024*1024) {}
                assertArrayEquals(payload,file.readBytes())
                assertEquals(6,manifest.count)
            } finally { server.close(); serving.cancel(true); pool.shutdownNow(); pool.awaitTermination(15,TimeUnit.SECONDS); directory.deleteRecursively() }
        }
    }
}
