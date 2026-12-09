#!/usr/bin/env python3
"""
analysis-and-descriptors — Zero-dependency HTTP + WebSocket <-> UDP OSC micro-bridge.

Stateless transport bridge strictly separating the SuperCollider engine (sc/) from the
decoupled web UI (ui/web/):
  - Serves static files from ui/web/ over HTTP (default http://127.0.0.1:8080)
  - Accepts RFC 6455 WebSocket connections on /ws
  - Translates Browser JSON {"address": "/ui/cmd/...", "args": [...]} -> UDP OSC -> sclang:57121
  - Translates sclang UDP OSC (listening on :57122) -> JSON -> broadcasts to all WS clients

Requires only Python 3 standard library (no pip packages needed).
Usage:
    python3 ui/bridge/ws_osc_bridge.py
    python3 ui/bridge/ws_osc_bridge.py --host 0.0.0.0 --port 8080  # LAN / tablet control
"""

import argparse
import asyncio
import base64
import hashlib
import json
import math
import mimetypes
import signal
import struct
import sys
from pathlib import Path
from typing import Any, List, Set, Tuple

WS_MAGIC = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


# =============================================================================
# Minimal RFC-compliant OSC 1.0 Binary Encoder & Decoder
# =============================================================================

def _osc_pad(data: bytes) -> bytes:
    rem = len(data) % 4
    return data if rem == 0 else data + (b"\x00" * (4 - rem))


def _osc_encode_str(s: str) -> bytes:
    raw = s.encode("utf-8") + b"\x00"
    return _osc_pad(raw)


def encode_osc_message(address: str, args: List[Any]) -> bytes:
    """Encode an OSC address + Python args into a binary OSC 1.0 message."""
    tags = [","]
    payload = bytearray()
    for a in args:
        if isinstance(a, bool):
            tags.append("i")
            payload.extend(struct.pack(">i", 1 if a else 0))
        elif isinstance(a, int):
            tags.append("i")
            payload.extend(struct.pack(">i", a))
        elif isinstance(a, float):
            tags.append("f")
            payload.extend(struct.pack(">f", a))
        elif a is None:
            tags.append("N")
        else:
            tags.append("s")
            payload.extend(_osc_encode_str(str(a)))
    return _osc_encode_str(address) + _osc_encode_str("".join(tags)) + bytes(payload)


def _osc_read_str(buf: bytes, offset: int) -> Tuple[str, int]:
    nul = buf.index(0, offset)
    s = buf[offset:nul].decode("utf-8", errors="replace")
    next_off = (nul + 4) & ~3
    return s, next_off


def decode_osc_packet(data: bytes) -> List[Tuple[str, List[Any]]]:
    """Decode an OSC message or #bundle into a list of (address, args)."""
    if not data:
        return []
    if data.startswith(b"#bundle\x00"):
        out: List[Tuple[str, List[Any]]] = []
        off = 16  # "#bundle\0" (8) + timetag (8)
        n = len(data)
        while off + 4 <= n:
            elem_len = struct.unpack(">i", data[off:off + 4])[0]
            off += 4
            if elem_len <= 0 or off + elem_len > n:
                break
            out.extend(decode_osc_packet(data[off:off + elem_len]))
            off += elem_len
        return out

    address, off = _osc_read_str(data, 0)
    if off >= len(data):
        return [(address, [])]
    typetags, off = _osc_read_str(data, off)
    if not typetags.startswith(","):
        return [(address, [])]

    args: List[Any] = []
    for tag in typetags[1:]:
        if tag == "i":
            args.append(struct.unpack(">i", data[off:off + 4])[0])
            off += 4
        elif tag == "f":
            args.append(struct.unpack(">f", data[off:off + 4])[0])
            off += 4
        elif tag == "d":
            args.append(struct.unpack(">d", data[off:off + 8])[0])
            off += 8
        elif tag == "s":
            s, off = _osc_read_str(data, off)
            args.append(s)
        elif tag == "b":
            blen = struct.unpack(">i", data[off:off + 4])[0]
            off += 4
            args.append(base64.b64encode(data[off:off + blen]).decode("ascii"))
            off += (blen + 3) & ~3
        elif tag == "T":
            args.append(True)
        elif tag == "F":
            args.append(False)
        elif tag == "N":
            args.append(None)
    return [(address, args)]


# =============================================================================
# Minimal RFC 6455 WebSocket Frame Encoder / Decoder
# =============================================================================

def ws_encode_frame(payload: bytes, opcode: int = 0x1) -> bytes:
    header = bytearray([0x80 | (opcode & 0x0F)])
    n = len(payload)
    if n < 126:
        header.append(n)
    elif n < 65536:
        header.append(126)
        header.extend(struct.pack("!H", n))
    else:
        header.append(127)
        header.extend(struct.pack("!Q", n))
    return bytes(header) + payload


async def ws_read_frame(reader: asyncio.StreamReader) -> Tuple[int, bytes]:
    hdr = await reader.readexactly(2)
    b1, b2 = hdr[0], hdr[1]
    opcode = b1 & 0x0F
    masked = (b2 & 0x80) != 0
    length = b2 & 0x7F
    if length == 126:
        length = struct.unpack("!H", await reader.readexactly(2))[0]
    elif length == 127:
        length = struct.unpack("!Q", await reader.readexactly(8))[0]
    mask_key = await reader.readexactly(4) if masked else b""
    payload = await reader.readexactly(length) if length > 0 else b""
    if masked and payload:
        payload = bytes(payload[i] ^ mask_key[i & 3] for i in range(length))
    return opcode, payload


# =============================================================================
# Bridge Server (UDP OSC <-> Asyncio WebSocket + Static HTTP)
# =============================================================================

class OscUdpProtocol(asyncio.DatagramProtocol):
    def __init__(self, bridge: "WsOscBridge"):
        self.bridge = bridge
        self.transport: asyncio.DatagramTransport | None = None

    def connection_made(self, transport: asyncio.BaseTransport) -> None:
        self.transport = transport  # type: ignore[assignment]

    def datagram_received(self, data: bytes, addr: Tuple[str, int]) -> None:
        try:
            messages = decode_osc_packet(data)
            for osc_addr, osc_args in messages:
                self.bridge.broadcast_osc(osc_addr, osc_args)
        except Exception as exc:
            print(f"[bridge] OSC decode error from {addr}: {exc}", file=sys.stderr)


class WsOscBridge:
    def __init__(
        self,
        web_root: Path,
        http_host: str,
        http_port: int,
        sc_host: str,
        sc_port: int,
        osc_listen_host: str,
        osc_listen_port: int,
    ):
        self.web_root = web_root.resolve()
        self.http_host = http_host
        self.http_port = http_port
        self.sc_target = (sc_host, sc_port)
        self.osc_listen = (osc_listen_host, osc_listen_port)
        self.clients: Set[asyncio.StreamWriter] = set()
        self.udp_protocol: OscUdpProtocol | None = None
        self.http_server: asyncio.AbstractServer | None = None
        self.stop_event: asyncio.Event | None = None

    def send_osc_to_sc(self, address: str, args: List[Any]) -> None:
        if self.udp_protocol and self.udp_protocol.transport:
            pkt = encode_osc_message(address, args)
            self.udp_protocol.transport.sendto(pkt, self.sc_target)

    def broadcast_osc(self, address: str, args: List[Any]) -> None:
        if not self.clients:
            return
        safe_args = [
            (0.0 if (isinstance(a, float) and not math.isfinite(a)) else a)
            for a in args
        ]
        msg_bytes = json.dumps(
            {"address": address, "args": safe_args},
            separators=(",", ":"),
            allow_nan=False,
        ).encode("utf-8")
        frame = ws_encode_frame(msg_bytes, opcode=0x1)
        dead: List[asyncio.StreamWriter] = []
        for writer in list(self.clients):
            if writer.is_closing():
                dead.append(writer)
                continue
            try:
                writer.write(frame)
            except Exception:
                dead.append(writer)
        for w in dead:
            self.clients.discard(w)

    async def handle_tcp_client(
        self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter
    ) -> None:
        try:
            raw_req = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=10.0)
        except Exception:
            writer.close()
            return

        lines = raw_req.decode("latin-1", errors="replace").split("\r\n")
        if not lines or len(lines[0].split(" ")) < 2:
            writer.close()
            return

        method, target = lines[0].split(" ")[:2]
        path_only = target.split("?", 1)[0]
        headers = {}
        for line in lines[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                headers[k.strip().lower()] = v.strip()

        if headers.get("upgrade", "").lower() == "websocket" and path_only == "/ws":
            await self._handle_websocket(reader, writer, headers)
        else:
            await self._handle_http_static(writer, method, path_only)

    async def _handle_websocket(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        headers: dict,
    ) -> None:
        key = headers.get("sec-websocket-key")
        if not key:
            writer.write(b"HTTP/1.1 400 Bad Request\r\n\r\n")
            await writer.drain()
            writer.close()
            return

        accept = base64.b64encode(
            hashlib.sha1((key + WS_MAGIC).encode("ascii")).digest()
        ).decode("ascii")
        resp = (
            "HTTP/1.1 101 Switching Protocols\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
        )
        writer.write(resp.encode("ascii"))
        await writer.drain()

        self.clients.add(writer)
        # Immediately request an authoritative state snapshot from sclang
        self.send_osc_to_sc("/ui/cmd/sync", [])

        try:
            while True:
                opcode, payload = await ws_read_frame(reader)
                if opcode == 0x8:  # Close
                    writer.write(ws_encode_frame(b"", opcode=0x8))
                    await writer.drain()
                    break
                elif opcode == 0x9:  # Ping -> Pong
                    writer.write(ws_encode_frame(payload, opcode=0xA))
                    await writer.drain()
                elif opcode == 0x1:  # Text JSON -> OSC
                    try:
                        obj = json.loads(payload.decode("utf-8"))
                        osc_addr = str(obj.get("address", ""))
                        osc_args = obj.get("args", [])
                        if osc_addr.startswith("/") and isinstance(osc_args, list):
                            self.send_osc_to_sc(osc_addr, osc_args)
                            if osc_addr == "/ui/cmd/system/shutdown":
                                print("[bridge] Shutdown requested from GUI; closing bridge after relay...", flush=True)
                                self.broadcast_osc("/ui/system/goodbye", ["Moteur SuperCollider et bridge arrêtés proprement."])
                                if self.stop_event is not None:
                                    loop = asyncio.get_running_loop()
                                    loop.call_later(0.6, self.stop_event.set)
                    except Exception as exc:
                        print(f"[bridge] Invalid WS payload: {exc}", file=sys.stderr)
        except (asyncio.IncompleteReadError, ConnectionResetError, BrokenPipeError):
            pass
        finally:
            self.clients.discard(writer)
            if not writer.is_closing():
                writer.close()

    async def _handle_http_static(
        self, writer: asyncio.StreamWriter, method: str, path_only: str
    ) -> None:
        if method not in ("GET", "HEAD"):
            writer.write(b"HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\n\r\n")
            await writer.drain()
            writer.close()
            return

        # Read-only access to project documentation, SuperCollider source & cues/*.json (for Comparator)
        project_root = self.web_root.parent.parent.resolve()
        if (
            path_only.startswith("/docs/")
            or path_only.startswith("/sc/")
            or path_only.startswith("/cues/")
            or path_only in ("/ARCHITECTURE.md", "/CHANGELOG.md")
        ):
            rel_proj = path_only.lstrip("/")
            try:
                from urllib.parse import unquote
                rel_proj = unquote(rel_proj)
                file_path = (project_root / rel_proj).resolve()
                file_path.relative_to(project_root)
                allowed = (
                    file_path.is_file()
                    and (
                        rel_proj in ("ARCHITECTURE.md", "CHANGELOG.md")
                        or rel_proj.startswith("docs/")
                        or rel_proj.startswith("sc/")
                        or (rel_proj.startswith("cues/") and file_path.suffix == ".json")
                    )
                    and file_path.suffix in (".md", ".scd", ".json")
                )
            except Exception:
                allowed = False
            if not allowed:
                writer.write(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                await writer.drain()
                writer.close()
                return
            body = file_path.read_bytes()
            ctype = "application/json; charset=utf-8" if file_path.suffix == ".json" else "text/plain; charset=utf-8"
            header = (
                f"HTTP/1.1 200 OK\r\n"
                f"Content-Type: {ctype}\r\n"
                f"Content-Length: {len(body)}\r\n"
                f"Cache-Control: no-cache\r\n"
                f"Connection: close\r\n\r\n"
            ).encode("ascii")
            writer.write(header)
            if method == "GET":
                writer.write(body)
            await writer.drain()
            writer.close()
            return

        rel = "index.html" if path_only in ("/", "") else path_only.lstrip("/")
        try:
            file_path = (self.web_root / rel).resolve()
            file_path.relative_to(self.web_root)
        except Exception:
            writer.write(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
            await writer.drain()
            writer.close()
            return

        if not file_path.is_file():
            body = b"404 Not Found"
            writer.write(
                f"HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n".encode("ascii")
                + (body if method == "GET" else b"")
            )
            await writer.drain()
            writer.close()
            return

        body = file_path.read_bytes()
        ctype, _ = mimetypes.guess_type(str(file_path))
        ctype = ctype or "application/octet-stream"
        if ctype.startswith("text/") or ctype in ("application/javascript", "application/json"):
            ctype = f"{ctype}; charset=utf-8"

        header = (
            f"HTTP/1.1 200 OK\r\n"
            f"Content-Type: {ctype}\r\n"
            f"Content-Length: {len(body)}\r\n"
            f"Cache-Control: no-cache\r\n"
            f"Connection: close\r\n\r\n"
        ).encode("ascii")
        writer.write(header)
        if method == "GET":
            writer.write(body)
        await writer.drain()
        writer.close()

    async def start(self) -> None:
        loop = asyncio.get_running_loop()
        _, proto = await loop.create_datagram_endpoint(
            lambda: OscUdpProtocol(self),
            local_addr=self.osc_listen,
        )
        self.udp_protocol = proto  # type: ignore[assignment]
        self.http_server = await asyncio.start_server(
            self.handle_tcp_client, self.http_host, self.http_port
        )
        print(
            f"[bridge] UI HTTP + WS serving {self.web_root} at http://{self.http_host}:{self.http_port} (ws://.../ws)",
            flush=True,
        )
        print(
            f"[bridge] OSC bridge listening on UDP {self.osc_listen[0]}:{self.osc_listen[1]} <-> sclang UDP {self.sc_target[0]}:{self.sc_target[1]}",
            flush=True,
        )

    async def stop(self) -> None:
        for w in list(self.clients):
            try:
                w.close()
            except Exception:
                pass
        self.clients.clear()
        if self.http_server:
            self.http_server.close()
            await self.http_server.wait_closed()
        if self.udp_protocol and self.udp_protocol.transport:
            self.udp_protocol.transport.close()


async def main_async(args: argparse.Namespace) -> None:
    web_root = Path(args.web_root) if args.web_root else (Path(__file__).resolve().parent.parent / "web")
    bridge = WsOscBridge(
        web_root=web_root,
        http_host=args.host,
        http_port=args.port,
        sc_host=args.sc_host,
        sc_port=args.sc_port,
        osc_listen_host=args.osc_host,
        osc_listen_port=args.osc_port,
    )
    await bridge.start()

    stop_event = asyncio.Event()
    bridge.stop_event = stop_event
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, stop_event.set)
        except NotImplementedError:
            pass

    await stop_event.wait()
    await bridge.stop()


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description="analysis-and-descriptors WebSocket <-> OSC bridge")
    p.add_argument("--host", default="127.0.0.1", help="HTTP/WS bind host (use 0.0.0.0 for LAN/tablet)")
    p.add_argument("--port", type=int, default=8080, help="HTTP/WS TCP port (default 8080)")
    p.add_argument("--sc-host", default="127.0.0.1", help="SuperCollider UI server host")
    p.add_argument("--sc-port", type=int, default=57121, help="SuperCollider UI server UDP port")
    p.add_argument("--osc-host", default="127.0.0.1", help="Local UDP bind host for sclang telemetry")
    p.add_argument("--osc-port", type=int, default=57122, help="Local UDP port receiving sclang telemetry")
    p.add_argument("--web-root", default=None, help="Override path to ui/web directory")
    return p.parse_args()


if __name__ == "__main__":
    asyncio.run(main_async(parse_args()))
