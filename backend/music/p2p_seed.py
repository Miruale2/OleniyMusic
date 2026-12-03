"""Explicit public directory only: HTTP discovery + read-only BitTorrent v1 TCP seed."""
import asyncio
import hashlib
import os
import struct
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, HTTPException
from fastapi.responses import Response

PIECE = 256 * 1024
ROOT = Path(os.environ.get("P2P_PUBLIC_ROOT", "/public-media")).resolve()
PORT = int(os.environ.get("P2P_PORT", "6881"))
MAX_SIZE = 2 * 1024 * 1024 * 1024


def encode(value):
    if isinstance(value, int): return b"i" + str(value).encode() + b"e"
    if isinstance(value, str): value = value.encode()
    if isinstance(value, bytes): return str(len(value)).encode() + b":" + value
    if isinstance(value, list): return b"l" + b"".join(encode(x) for x in value) + b"e"
    return b"d" + b"".join(encode(k) + encode(value[k]) for k in sorted(value)) + b"e"


def decode(data):
    def read(pos, depth=0):
        if depth > 16 or pos >= len(data): raise ValueError("bencode")
        mark = data[pos:pos+1]
        if mark == b"i":
            end = data.index(b"e", pos+1)
            return int(data[pos+1:end]), end+1
        if mark == b"d":
            result = {}; pos += 1
            while data[pos:pos+1] != b"e":
                key, pos = read(pos, depth+1); value, pos = read(pos, depth+1)
                result[key] = value
            return result, pos+1
        colon = data.index(b":", pos)
        size = int(data[pos:colon]); end = colon+1+size
        if size < 0 or end > len(data): raise ValueError("string")
        return data[colon+1:end], end
    return read(0)


class Seed:
    def __init__(self, path):
        self.path = path
        stat = path.stat(); self.identity = (stat.st_size, stat.st_mtime_ns)
        pieces = bytearray()
        with path.open("rb") as source:
            while chunk := source.read(PIECE): pieces += hashlib.sha1(chunk).digest()
        self.info = encode({"length": stat.st_size, "name": path.name,
                            "piece length": PIECE, "pieces": bytes(pieces)})
        self.hash = hashlib.sha1(self.info).digest()
        self.torrent = encode({"info": {"length": stat.st_size, "name": path.name,
                            "piece length": PIECE, "pieces": bytes(pieces)}})
        self.count = len(pieces)//20
        self.size = stat.st_size

    def unchanged(self):
        stat = self.path.stat()
        return self.identity == (stat.st_size, stat.st_mtime_ns)


class SeedServer:
    def __init__(self, root, port=PORT):
        self.seeds = {}
        self.port = port
        self.slots = asyncio.Semaphore(32)
        self.clients = set()
        self.server = None
        if root.is_dir():
            for path in sorted(root.iterdir())[:1000]:
                if (not path.is_symlink() and path.is_file() and path.suffix.lower() in
                        {".mp3", ".m4a", ".ogg", ".opus", ".flac", ".wav"} and
                        0 < path.stat().st_size <= MAX_SIZE):
                    seed = Seed(path); self.seeds[seed.hash.hex()] = seed

    async def start(self):
        self.server = await asyncio.start_server(self.client, "0.0.0.0", self.port)
        self.port = self.server.sockets[0].getsockname()[1]

    async def close(self):
        if self.server:
            self.server.close(); await self.server.wait_closed()
        for writer in list(self.clients): writer.close()

    async def client(self, reader, writer):
        if self.slots.locked(): writer.close(); return
        self.clients.add(writer)
        async with self.slots:
            try:
                await asyncio.wait_for(self.transfer(reader, writer), 3600)
            except (OSError, ValueError, asyncio.IncompleteReadError, asyncio.TimeoutError, KeyError, IndexError):
                pass
            finally:
                self.clients.discard(writer)
                writer.close()
                try: await writer.wait_closed()
                except OSError: pass

    async def transfer(self, reader, writer):
        async def read(n): return await asyncio.wait_for(reader.readexactly(n), 30)
        async def send(mid, payload=b""):
            writer.write(struct.pack(">IB", len(payload)+1, mid) + payload)
            await asyncio.wait_for(writer.drain(), 15)
        hello = await read(68)
        if hello[:20] != b"\x13BitTorrent protocol": return
        seed = self.seeds.get(hello[28:48].hex())
        if seed is None or not seed.unchanged(): return
        flags = bytearray(8); flags[5] = 0x10
        writer.write(b"\x13BitTorrent protocol" + flags + seed.hash + b"-OMSEED-" + os.urandom(12))
        bits = bytearray((seed.count+7)//8)
        for index in range(seed.count): bits[index//8] |= 128 >> (index%8)
        await send(5, bits); await send(1)
        await send(20, b"\0" + encode({"m": {"ut_metadata": 1}, "metadata_size": len(seed.info)}))
        peer_metadata = 0
        with seed.path.open("rb") as source:
            while True:
                size = struct.unpack(">I", await read(4))[0]
                if size == 0: continue
                if size > 65536: return
                message = await read(size); mid, payload = message[0], message[1:]
                if mid == 20 and payload:
                    if payload[0] == 0:
                        meta, _ = decode(payload[1:]); peer_metadata = meta.get(b"m", {}).get(b"ut_metadata", 0)
                    elif payload[0] == 1 and peer_metadata in range(1,256):
                        request, _ = decode(payload[1:]); index = request.get(b"piece", -1)
                        if request.get(b"msg_type") != 0 or not 0 <= index < (len(seed.info)+16383)//16384: return
                        block = seed.info[index*16384:(index+1)*16384]
                        await send(20, bytes([peer_metadata]) + encode({"msg_type": 1, "piece": index,
                            "total_size": len(seed.info)}) + block)
                elif mid == 6:
                    if len(payload) != 12 or not seed.unchanged(): return
                    index, begin, length = struct.unpack(">III", payload)
                    offset = index*PIECE+begin
                    if not (index < seed.count and 0 < length <= 16384 and begin+length <= min(PIECE,seed.size-index*PIECE)): return
                    source.seek(offset); block = source.read(length)
                    if len(block) != length: return
                    await send(7, struct.pack(">II", index, begin)+block)


seed_server = None
@asynccontextmanager
async def lifespan(app):
    global seed_server
    seed_server = await asyncio.to_thread(SeedServer, ROOT)
    await seed_server.start()
    yield
    await seed_server.close()

app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)

@app.get("/health/live")
def health(): return {"status": "ok", "seeds": len(seed_server.seeds) if seed_server else 0}

@app.get("/v1/search")
def search(q: str = ""):
    return {"items": [{"title": s.path.stem, "info_hash": key, "seeders": 1, "bytes": s.size}
        for key,s in seed_server.seeds.items() if q.casefold() in s.path.stem.casefold()][:100]}

@app.get("/v1/torrents/{info_hash}")
def torrent(info_hash: str):
    seed = seed_server.seeds.get(info_hash)
    if seed is None: raise HTTPException(404, "Torrent not found")
    return Response(seed.torrent, media_type="application/x-bittorrent")

@app.get("/v1/peers/{info_hash}")
def peers(info_hash: str):
    if info_hash not in seed_server.seeds: raise HTTPException(404, "Torrent not found")
    return {"port": int(os.environ.get("P2P_ADVERTISE_PORT", str(PORT)))}
