"""Run on a Mac with a LAN address. Only the temporary relay listens on LAN."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import tempfile
import threading


class Origin(BaseHTTPRequestHandler):
    def do_HEAD(self):
        if self.path in ("/a.ts", "/b.ts"):
            self.send_response(200)
            self.send_header("Content-Length", "188")
            self.end_headers()
        else:
            self.send_error(405)

    def do_GET(self):
        if self.path == "/bad":
            return self.send_error(403)
        requested = self.headers.get("Range")
        if self.path == "/movie.mp4":
            start, end = map(int, requested[6:].split("-"))
            data = b"x" * (1 + end - start)
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/1000")
        else:
            assert not requested
            data = {
                "/vod.m3u8": b"#EXTM3U\n#EXTINF:4,\na.ts\n#EXTINF:7,\nb.ts\n#EXT-X-ENDLIST\n",
                "/a.ts": b"G" + b"a" * 187,
                "/b.ts": b"G" + b"b" * 187,
                "/master": b"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\nv/index\n",
                "/v/index": b"#EXTM3U\n#EXTINF:2,\nx.ts\n",
                "/v/x.ts": b"segment",
            }[self.path]
            self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


if __name__ == "__main__":
    here = Path(__file__).resolve().parent
    app = here.parents[1] / "webCastingGemini"
    with tempfile.TemporaryDirectory() as folder:
        binary = Path(folder) / "checkRelay"
        subprocess.run([
            "xcrun", "swiftc", "-O", "-default-isolation", "MainActor",
            app / "Shared/Models/DetectedVideo.swift",
            app / "Core/Services/VideoProxyServer.swift",
            app / "Core/Services/TransportStream.swift",
            app / "Core/Services/VideoProber.swift",
            here / "Check.swift", "-o", binary,
        ], check=True)
        with ThreadingHTTPServer(("127.0.0.1", 0), Origin) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            subprocess.run([binary, str(server.server_port)], check=True, timeout=90)
