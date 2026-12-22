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
    print("Relay integration passed")
  }
}
