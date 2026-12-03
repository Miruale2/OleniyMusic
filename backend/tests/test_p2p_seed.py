import asyncio
import hashlib
import struct

from music.p2p_seed import SeedServer, encode, decode


def test_seed_metadata_piece_and_rejection(tmp_path):
    payload = bytes(range(256)) * 300
    (tmp_path / "demo.mp3").write_bytes(payload)
    (tmp_path / "private.json").write_text("not audio")
    (tmp_path / "symlink.mp3").symlink_to(tmp_path / "demo.mp3")

    async def verify():
        server = SeedServer(tmp_path, 0)
        assert len(server.seeds) == 1
        seed = next(iter(server.seeds.values()))
        assert hashlib.sha1(seed.info).digest() == seed.hash
        assert decode(seed.torrent)[0][b"info"][b"name"] == b"demo.mp3"
        await server.start()
        reader, writer = await asyncio.open_connection("127.0.0.1", server.port)
        try:
            writer.write(b"\x13BitTorrent protocol" + bytes(8) + seed.hash + b"-TEST00-" + bytes(12))
            await writer.drain()
            assert (await reader.readexactly(68))[28:48] == seed.hash
            writer.write(struct.pack(">IBIII",13,6,0,0,16384))
            await writer.drain()
            while True:
                length = struct.unpack(">I", await reader.readexactly(4))[0]
                message = await reader.readexactly(length)
                if message[0] == 7:
                    assert message[9:] == payload[:16384]
                    break
            writer.write(struct.pack(">IBIII",13,6,0,0,1<<20))
            await writer.drain()
            assert await reader.read() == b""
        finally:
            writer.close(); await writer.wait_closed(); await server.close()
    asyncio.run(verify())
