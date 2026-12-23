"""Run on a Mac with a LAN address. Only the temporary relay listens on LAN."""
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import tempfile
import threading


hits = Counter()
BIG = 188 * 60000  # Larger than the socket buffers between relay and TV.
# Each of these answers 503 once, as a rate-limited or restarting CDN does.
flaky = {("GET", "/flaky.m3u8"), ("GET", "/f1.ts"), ("HEAD", "/f2.ts"), ("GET", "/f2.ts")}


class Origin(BaseHTTPRequestHandler):
    def busy(self):
        key = (self.command, self.path)
        hits[key] += 1
        if key in flaky and hits[key] == 1:
            self.send_error(503)
            return True
        return False

    def do_HEAD(self):
        if self.busy():
            return
        if self.path in ("/a.ts", "/b.ts", "/f1.ts", "/f2.ts") or self.path.startswith("/big"):
            self.send_response(200)
            self.send_header("Content-Length", str(BIG if self.path.startswith("/big") else 188))
            self.end_headers()
        else:
            self.send_error(405)

    def do_GET(self):
        if self.busy():
            return
        if self.path in ("/bad", "/gone.ts"):
            return self.send_error(403)
        if self.path == "/ahead":
            data = str(hits["GET", "/big3.ts"]).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            return self.wfile.write(data)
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
                "/flaky.m3u8": b"#EXTM3U\n#EXTINF:4,\nf1.ts\n#EXTINF:7,\nf2.ts\n#EXT-X-ENDLIST\n",
                "/f1.ts": b"G" + b"1" * 187,
                "/f2.ts": b"G" + b"2" * 187,
                "/expired.m3u8": b"#EXTM3U\n#EXTINF:4,\ngone.ts\n#EXT-X-ENDLIST\n",
                "/locked.m3u8": b'#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k"\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
                "/live.m3u8": b"#EXTM3U\n#EXTINF:4,\na.ts\n",
                "/spliced.m3u8": b"#EXTM3U\n#EXTINF:4,\na.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:7,\nb.ts\n#EXT-X-ENDLIST\n",
                "/audio.m3u8": b'#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000,AUDIO="a"\nvod.m3u8\n',
                "/big.m3u8": b"#EXTM3U\n" + b"".join(b"#EXTINF:4,\nbig%d.ts\n" % i for i in (1, 2, 3)) + b"#EXT-X-ENDLIST\n",
                **{f"/big{i}.ts": b"G" + b"x" * (BIG - 1) for i in (1, 2, 3)},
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
            # A definite refusal is not worth repeating: one HEAD, one fallback GET.
            assert hits["HEAD", "/gone.ts"] == 1 and hits["GET", "/gone.ts"] == 1, hits
