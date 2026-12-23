import Darwin
import Foundation

@main struct Check {
  static func main() async throws {
    let base = "http://127.0.0.1:" + CommandLine.arguments[1]
    let proxy = VideoProxyServer.shared
    func fetch(_ url: URL, _ head: Bool = false, _ range: String? = nil) async throws -> (
      Data, HTTPURLResponse
    ) {
      var r = URLRequest(url: url)
      r.httpMethod = head ? "HEAD" : "GET"
      r.setValue(range, forHTTPHeaderField: "Range")
      let (d, h) = try await URLSession.shared.data(for: r)
      return (d, h as! HTTPURLResponse)
    }
    for file in ["master", "movie.mp4", "bad"] {
      let u = try await proxy.proxiedURL(
        for: DetectedVideo(
          title: "Test", url: URL(string: base + "/" + file)!,
          quality: file == "master" ? "HLS" : "MP4", isPreferred: true))
      if file == "bad" {
        _ = try await fetch(u)
        guard case .http(403) = proxy.status(for: u) else { fatalError("missing HTTP failure") }
        continue
      }
      let (empty, h) = try await fetch(u, true)
      precondition(h.statusCode == 200 && empty.isEmpty)
      if file == "master" {
        let (d, r) = try await fetch(u, false, "bytes=0-")
        let body = String(decoding: d, as: UTF8.self)
        precondition(
          h.expectedContentLength == d.count && r.statusCode == 200 && body.contains("/p/"))
        precondition(r.value(forHTTPHeaderField: "contentFeatures.dlna.org") == nil)
        let nested = URL(string: String(body.split(separator: "\n").last!))!
        let (sub, _) = try await fetch(nested)
        let segment = URL(
          string: String(String(decoding: sub, as: UTF8.self).split(separator: "\n").last!))!
        let (data, _) = try await fetch(segment)
        precondition(data == Data("segment".utf8))
      } else {
        precondition(h.expectedContentLength == 1000)
        let (d, r) = try await fetch(u, false, "bytes=2-9")
        precondition(r.statusCode == 206 && d.count == 8)
        // Without this, LG TVs refuse to seek in a relayed MP4.
        precondition(
          r.value(forHTTPHeaderField: "contentFeatures.dlna.org")?.contains("DLNA.ORG_OP=01") == true)
      }
    }
    let vod = try await proxy.proxiedURL(for: DetectedVideo(
      title: "VOD", url: URL(string: base + "/vod.m3u8")!, quality: "HLS", isPreferred: true))
    let (stream, duration) = try await proxy.transportURL(for: vod) { _ in }
    let (_, head) = try await fetch(stream, true)
    precondition(duration == 11 && head.expectedContentLength == 376)
    let (cross, response) = try await fetch(stream, false, "bytes=186-190")
    precondition(response.statusCode == 206 && cross == Data("aaGbb".utf8))
    let (_, invalid) = try await fetch(stream, false, "bytes=376-")
    precondition(invalid.statusCode == 416)
    let (seek, offset, remaining) = proxy.restartStream(stream, at: 6)!
    let (tail, _) = try await fetch(seek)
    precondition(offset == 4 && remaining == 7 && tail.count == 188 && tail.last == 98)
    proxy.removeStream(stream)
    proxy.removeStream(seek)
    let (_, removed) = try await fetch(seek)
    precondition(removed.statusCode == 404)

    // One 503 per playlist, length probe and segment must not end playback.
    func prepare(_ name: String) async throws -> URL {
      let relay = try await proxy.proxiedURL(for: DetectedVideo(
        title: "VOD", url: URL(string: base + "/" + name + ".m3u8")!, quality: "HLS", isPreferred: true))
      return try await proxy.transportURL(for: relay) { _ in }.0
    }
    let flaky = try await prepare("flaky")
    let (whole, _) = try await fetch(flaky)
    precondition(whole == Data(("G" + String(repeating: "1", count: 187) + "G" + String(repeating: "2", count: 187)).utf8))
    print("Flaky source passed")
    // A TV reading slowly inside segment 2 must already have segment 3 on its way.
    let big = try await prepare("big")
    let tv = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(tv) }
    var small: Int32 = 65536
    setsockopt(tv, SOL_SOCKET, SO_RCVBUF, &small, socklen_t(MemoryLayout<Int32>.size))
    var peer = sockaddr_in()
    peer.sin_family = sa_family_t(AF_INET)
    peer.sin_port = in_port_t(big.port!).bigEndian
    peer.sin_addr.s_addr = inet_addr(big.host!)
    let connected = withUnsafePointer(to: &peer) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(tv, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    precondition(connected == 0)
    let ask = "GET \(big.path) HTTP/1.1\r\nHost: tv\r\n\r\n"
    precondition(send(tv, ask, ask.utf8.count, 0) == ask.utf8.count)
    var buffer = [UInt8](repeating: 0, count: 65536)
    var read = 0
    while read < 188 * 60000 + 100000 {
      let count = recv(tv, &buffer, buffer.count, 0)
      precondition(count > 0)
      read += count
    }
    try await Task.sleep(for: .seconds(1))
    let (ahead, _) = try await fetch(URL(string: base + "/ahead")!)
    precondition(ahead == Data("1".utf8), "segment 3 was not read ahead")

    let refusals: [(String, TransportStream.Failure)] = [
      ("expired", .http(403)), ("locked", .encrypted), ("live", .live),
      ("spliced", .discontinuous), ("audio", .separateAudio),
    ]
    for (name, expected) in refusals {
      do {
        _ = try await prepare(name)
        fatalError(name + " should not be prepared")
      } catch { precondition(TransportStream.Failure(error) == expected, "\(name): \(error)") }
    }
    print("Relay integration passed")
  }
}
