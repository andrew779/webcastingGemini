import Foundation
import Network
import Darwin

/// Each relay URL carries a random token. Only playlists need full buffering.
nonisolated final class VideoProxyServer: NSObject, @unchecked Sendable {
    static let shared = VideoProxyServer()

    enum Status { case waiting, requested, failed, http(Int), sent }
    final class Report: @unchecked Sendable {
        private let lock = NSLock()
        private var status = Status.waiting
        private var requests = 0
        private var sent: ContinuousClock.Instant?
        var value: Status { lock.withLock { status } }
        var serving: Bool { lock.withLock { requests > 0 } }
        var lastSent: ContinuousClock.Instant? { lock.withLock { sent } }
        func begin() { lock.withLock { requests += 1 } }
        func end() { lock.withLock { requests -= 1 } }
        func record(_ next: Status) {
            lock.withLock {
                if case .sent = next { sent = .now }
                if case .requested = next, case .sent = status { return }
                status = next
            }
        }
    }
    func status(for url: URL) -> Status {
        entry(for: url.deletingPathExtension().lastPathComponent)?.report.value ?? .waiting
    }
    /// Whether the TV still holds a connection for this video.
    func isServing(_ url: URL) -> Bool {
        entry(for: url.deletingPathExtension().lastPathComponent)?.report.serving == true
    }
    func hasSent(_ url: URL, since time: ContinuousClock.Instant) -> Bool {
        entry(for: url.deletingPathExtension().lastPathComponent)?.report.lastSent.map { $0 > time } == true
    }

    struct Entry {
        let report: Report
        let playlist: Bool
        var origin: String
        let url: URL
        let referer: String?
        let userAgent: String?
        var stream: TransportStream? = nil
    }

    private let stateLock = NSLock()
    private var port: UInt16?
    /// The port to ask for again, so that a TV can keep using its address.
    private var preferredPort: UInt16?
    private var listener: NWListener?
    private var entries: [String: Entry] = [:]
    private let entriesLock = NSLock()
    private let queue = DispatchQueue(label: "VideoProxyServer.network", qos: .userInitiated)
    private let upstream: URLSession

    init(upstream: URLSession = URLSession(configuration: .ephemeral), port: UInt16? = nil) {
        self.upstream = upstream
        preferredPort = port
    }

    /// iOS takes the listening socket away from a suspended app, not always with
    /// an error. Connections that survived are not affected by a new listener.
    func restart() {
        let stopped = stateLock.withLock {
            port = nil
            // The port is free only once this has finished. Then it starts again.
            listener?.cancel()
            return listener == nil && preferredPort != nil
        }
        if stopped { try? start() }
    }

    private func start() throws {
        try stateLock.withLock {
            guard listener == nil else { return }
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            // Relay addresses are IPv4. A listener for both kinds reports ready
            // on iOS even if another app holds the IPv4 port.
            (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
            let server = try NWListener(using: parameters, on: preferredPort.flatMap(NWEndpoint.Port.init) ?? .any)
            server.newConnectionHandler = { [weak self] conn in self?.handleConnection(conn) }
            server.stateUpdateHandler = { [weak self, weak server] state in
                guard let self, let server else { return }
                defer { if case .cancelled = state { try? self.start() } }
                self.stateLock.withLock {
                    guard self.listener === server else { return }
                    switch state {
                    case .ready:
                        self.port = server.port?.rawValue
                        self.preferredPort = self.port
                    case .cancelled:
                        self.listener = nil
                    case .failed(let error):
                        // Another app has the former port, so take any other.
                        if error == .posix(.EADDRINUSE) { self.preferredPort = nil }
                        self.port = nil
                        self.listener = nil
                    default: break
                    }
                }
            }
            listener = server
            server.start(queue: queue)
        }
    }

    private func origin(for receiver: String?) async throws -> String {
        for _ in 0..<100 {
            try Task.checkCancellation()
            try start()
            if let port = stateLock.withLock({ self.port }) {
                guard let host = Self.findLANIP(receiver: receiver) else { break }
                return "http://\(host):\(port)"
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw URLError(.cannotConnectToHost)
    }

    @MainActor
    func proxiedURL(for video: DetectedVideo, receiver: String? = nil) async throws -> URL {
        let origin = try await origin(for: receiver)
        let hls = video.quality == "HLS" || video.url.pathExtension.lowercased() == "m3u8"
        let token = registerEntry(Entry(report: Report(), playlist: hls, origin: origin, url: video.url, referer: video.referer, userAgent: video.userAgent))
        let ext = hls ? ".m3u8" : (video.url.pathExtension.isEmpty ? "" : "." + video.url.pathExtension)
        guard let url = URL(string: "\(origin)/p/\(token)\(ext)") else { throw URLError(.badURL) }
        return url
    }

    /// Where a relayed video can be reached now. The port or this device's
    /// address may have changed since it was registered.
    func address(of url: URL, receiver: String? = nil) async throws -> URL {
        let origin = try await origin(for: receiver)
        guard let current = URL(string: origin + url.path) else { throw URLError(.badURL) }
        entriesLock.withLock { entries[url.deletingPathExtension().lastPathComponent]?.origin = origin }
        return current
    }

    func transportURL(for relay: URL, progress: @escaping @MainActor @Sendable (Int) -> Void) async throws -> (URL, Int) {
        guard var source = entry(for: relay.deletingPathExtension().lastPathComponent), source.playlist else {
            throw TransportStream.Failure.unsupported
        }
        let stream = try await TransportStream.prepare(request(for: source), session: upstream, progress: progress)
        try Task.checkCancellation()
        source.stream = stream
        let token = registerEntry(source)
        return (relay.deletingLastPathComponent().appendingPathComponent(token + ".ts"), stream.duration)
    }

    func restartStream(_ root: URL, at seconds: Int) -> (URL, Int, Int)? {
        guard var source = entry(for: root.deletingPathExtension().lastPathComponent),
              let full = source.stream else { return nil }
        let (suffix, offset) = full.starting(at: seconds)
        source.stream = suffix
        let url = root.deletingLastPathComponent().appendingPathComponent(registerEntry(source) + ".ts")
        return (url, offset, suffix.duration)
    }

    func removeStream(_ url: URL) {
        let token = url.deletingPathExtension().lastPathComponent
        entriesLock.withLock {
            if entries[token]?.stream != nil { entries[token] = nil }
        }
    }

    private func request(for entry: Entry) -> URLRequest {
        var req = URLRequest(url: entry.url)
        req.setValue(entry.referer, forHTTPHeaderField: "Referer")
        req.setValue(entry.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.timeoutInterval = 30
        return req
    }

    private func load(_ part: TransportStream.Part, entry: Entry) async throws -> Data {
        var req = request(for: entry)
        req.url = part.url
        req.timeoutInterval = 15
        let segment = req
        return try await TransportStream.retrying { [upstream] in
            let (data, response) = try await upstream.data(for: segment)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw TransportStream.Failure.http((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            guard data.count == part.bytes.count, data.first == 0x47 else { throw TransportStream.Failure.invalidSegment }
            return data
        }
    }

    private func sendStream(_ stream: TransportStream, entry: Entry, range: String?, head: Bool, conn: NWConnection) async {
        guard let wanted = TransportStream.range(range, length: stream.length) else {
            let reply = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(stream.length)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            try? await write(Data(reply.utf8), to: conn)
            conn.cancel()
            return
        }
        var reply = range == nil ? "HTTP/1.1 200 OK\r\n" : "HTTP/1.1 206 Partial Content\r\n"
        if range != nil { reply += "Content-Range: bytes \(wanted.lowerBound)-\(wanted.upperBound - 1)/\(stream.length)\r\n" }
        reply += "Content-Type: video/MP2T\r\nContent-Length: \(wanted.count)\r\nAccept-Ranges: bytes\r\n"
        reply += "contentFeatures.dlna.org: \(TransportStream.dlnaFeatures)\r\ntransferMode.dlna.org: Streaming\r\nConnection: close\r\n\r\n"
        var initial = Data(reply.utf8)
        var sent = false
        // Fetch one segment ahead, so a slow or repeated request uses up the
        // TV's reading time instead of leaving a gap.
        var next: Task<Data, Error>?
        defer { next?.cancel() }
        do {
            if head { try await write(initial, to: conn); conn.cancel(); return }
            let parts = stream.parts.filter { wanted.overlaps($0.bytes) }
            for (index, part) in parts.enumerated() {
                let data: Data
                if let next { data = try await next.value } else { data = try await load(part, entry: entry) }
                next = nil
                // A TV often opens a stream just to inspect its start, so wait
                // for the first segment to be accepted before reading ahead.
                if sent, index + 1 < parts.count {
                    let following = parts[index + 1]
                    next = Task { try await self.load(following, entry: entry) }
                }
                let start = max(0, wanted.lowerBound - part.bytes.lowerBound)
                let end = min(data.count, wanted.upperBound - part.bytes.lowerBound)
                if !sent {
                    initial.append(data[start..<end])
                    try await write(initial, to: conn)
                    initial.removeAll()
                    sent = true
                } else {
                    try await write(data.subdata(in: start..<end), to: conn)
                }
                entry.report.record(.sent)
            }
            conn.cancel()
        } catch {
            if case .http(let status) = error as? TransportStream.Failure { entry.report.record(.http(status)) }
            if sent { conn.cancel() }
            else {
                if case .requested = entry.report.value { entry.report.record(.failed) }
                sendStatus(502, on: conn)
            }
        }
    }

    @discardableResult
    private func registerEntry(_ entry: Entry) -> String {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        entriesLock.lock()
        entries[token] = entry
        entriesLock.unlock()
        return token
    }

    private func entry(for token: String) -> Entry? {
        entriesLock.lock()
        defer { entriesLock.unlock() }
        return entries[token]
    }

    // MARK: - Connection handling

    private func handleConnection(_ conn: NWConnection) {
        // On iOS 26 a write that waits for the TV never ends when the connection
        // breaks, unless it is cancelled. The TV would seem to be still reading.
        conn.stateUpdateHandler = { [weak conn] state in
            if case .failed = state { conn?.cancel() }
        }
        conn.start(queue: queue)
        readRequest(on: conn) { [weak self] request in
            guard let self = self, let request = request else { conn.cancel(); return }
            self.serve(request: request, on: conn)
        }
    }

    private struct ParsedRequest {
        let method: String
        let path: String
        let headers: [String: String]
    }

    private func readRequest(on conn: NWConnection, _ completion: @escaping (ParsedRequest?) -> Void) {
        var buffer = Data()
        func readMore() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, error in
                if let d = data, !d.isEmpty { buffer.append(d) }
                if let r = buffer.range(of: Data([0x0d, 0x0a, 0x0d, 0x0a])) {
                    let headerData = buffer[..<r.lowerBound]
                    guard let s = String(data: headerData, encoding: .utf8) else { completion(nil); return }
                    let lines = s.components(separatedBy: "\r\n")
                    guard let firstLine = lines.first else { completion(nil); return }
                    let parts = firstLine.components(separatedBy: " ")
                    guard parts.count >= 2 else { completion(nil); return }
                    var headers: [String: String] = [:]
                    for line in lines.dropFirst() {
                        if let idx = line.firstIndex(of: ":") {
                            let k = String(line[..<idx]).trimmingCharacters(in: .whitespaces).lowercased()
                            let v = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
                            headers[k] = v
                        }
                    }
                    completion(ParsedRequest(method: parts[0], path: parts[1], headers: headers))
                    return
                }
                if isComplete || error != nil || buffer.count > 65_536 {
                    completion(nil); return
                }
                readMore()
            }
        }
        readMore()
    }

    private func serve(request: ParsedRequest, on conn: NWConnection) {
        guard request.path.hasPrefix("/p/") else {
            sendStatus(404, on: conn); return
        }
        var rest = String(request.path.dropFirst(3))
        if let q = rest.firstIndex(of: "?") { rest = String(rest[..<q]) }
        if let dot = rest.firstIndex(of: ".") { rest = String(rest[..<dot]) }
        guard let entry = entry(for: rest) else {
            sendStatus(404, on: conn); return
        }
        guard ["GET", "HEAD"].contains(request.method) else { sendStatus(405, on: conn); return }
        entry.report.record(.requested)
        let isHead = request.method == "HEAD"
        Task.detached { [weak self] in
            entry.report.begin()
            defer { entry.report.end() }
            await self?.proxy(entry: entry, clientHeaders: request.headers, conn: conn, isHead: isHead)
        }
    }

    private func proxy(entry: Entry, clientHeaders: [String: String], conn: NWConnection, isHead: Bool) async {
        if let stream = entry.stream {
            await sendStream(stream, entry: entry, range: clientHeaders["range"], head: isHead, conn: conn)
            return
        }
        var req = request(for: entry)
        req.httpMethod = isHead && !entry.playlist ? "HEAD" : "GET"
        // Forward Range so AVPlayer / Range-aware DLNA receivers can seek.
        if !entry.playlist, let range = clientHeaders["range"] { req.setValue(range, forHTTPHeaderField: "Range") }
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.timeoutInterval = 30

        var sentHeaders = false
        do {
            var (bytes, response) = try await upstream.bytes(for: req)
            defer { bytes.task.cancel() }
            guard var http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let playlist = entry.playlist || http.mimeType?.lowercased().contains("mpegurl") == true
            let probe = !playlist && isHead && [400,403,405,501].contains(http.statusCode)
            // The receiver must see the length of the rewritten playlist, even on HEAD.
            // A byte-range GET also lets us probe media on CDNs that reject HEAD.
            if probe || (playlist && (req.httpMethod == "HEAD" || req.value(forHTTPHeaderField: "Range") != nil)) {
                bytes.task.cancel()
                req.httpMethod = "GET"
                req.setValue(probe ? "bytes=0-0" : nil, forHTTPHeaderField: "Range")
                (bytes, response) = try await upstream.bytes(for: req)
                guard let retry = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                http = retry
            }
            let type = http.mimeType?.lowercased() ?? ""
            if !(200...299).contains(http.statusCode) { entry.report.record(.http(http.statusCode)) }
            let rewrite = playlist && http.statusCode == 200
            var body = Data()
            if rewrite {
                for try await byte in bytes {
                    guard body.count < 8 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
                    body.append(byte)
                }
                guard body.starts(with: "#EXTM3U".utf8), String(data: body, encoding: .utf8) != nil else {
                    throw URLError(.cannotDecodeContentData)
                }
                body = rewriteManifest(data: body, manifestURL: http.url ?? entry.url,
                                       origin: entry.origin, referer: entry.referer, userAgent: entry.userAgent, report: entry.report)
            }
            let total = probe && http.statusCode == 206
                ? http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int($0) } : nil
            let mp4 = entry.url.pathExtension.lowercased() == "mp4" && (type.isEmpty || type == "application/octet-stream")
            var headers = filteredHeaders(from: http, overrideLength: rewrite ? body.count : total,
                                          overrideType: rewrite ? "application/vnd.apple.mpegurl" : (mp4 ? "video/mp4" : nil))
            if total != nil || rewrite { headers.removeAll { $0.0.lowercased() == "content-range" } }
            if rewrite { headers.removeAll { ["accept-ranges", "etag", "content-encoding", "content-md5"].contains($0.0.lowercased()) } }
            let code = total == nil ? http.statusCode : 200
            var head = "HTTP/1.1 \(code) \(httpReason(code))\r\n"
            for (key, value) in headers { head += "\(key): \(value)\r\n" }
            let ranges = http.statusCode == 206 || http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes"
            if ranges, !rewrite, (200...299).contains(code) {
                head += "contentFeatures.dlna.org: \(TransportStream.dlnaFeatures)\r\ntransferMode.dlna.org: Streaming\r\n"
            }
            head += "Connection: close\r\n\r\n"
            // Send the first bytes together with the headers. Some renderers
            // close a GET if the first response contains only the headers.
            var chunk = Data(head.utf8)
            if !isHead && !rewrite {
                // Wait for each write before pulling more data. A TV may request
                // bytes=0- for a whole film, then close and seek immediately.
                for try await byte in bytes {
                    chunk.append(byte)
                    if chunk.count >= (sentHeaders ? 65536 : 262144) {
                        sentHeaders = true
                        try await write(chunk, to: conn)
                        if (200...299).contains(code) { entry.report.record(.sent) }
                        chunk.removeAll(keepingCapacity: true)
                    }
                }
            }
            if rewrite && !isHead { chunk.append(body) }
            if !chunk.isEmpty {
                sentHeaders = true
                try await write(chunk, to: conn)
            }
            if !isHead && (200...299).contains(code) { entry.report.record(.sent) }
            conn.cancel()
        } catch {
            if !sentHeaders { entry.report.record(.failed) }
            if sentHeaders { conn.cancel() } else { sendStatus(502, on: conn) }
        }
    }

    private func write(_ data: Data, to conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    // MARK: - HLS manifest rewriting

    private func rewriteManifest(data: Data,
                                 manifestURL: URL, origin: String,
                                 referer: String?,
                                 userAgent: String?, report: Report) -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return data }
        var out = ""
        var variant = false
        text.enumerateLines { [weak self] line, _ in
            guard let self = self else { out.append(line + "\n"); return }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                out.append(line + "\n")
                return
            }
            if trimmed.hasPrefix("#") {
                if trimmed.hasPrefix("#EXT-X-STREAM-INF:") { variant = true }
                if trimmed.hasPrefix("#EXT-X-KEY")
                    || trimmed.hasPrefix("#EXT-X-MAP")
                    || trimmed.hasPrefix("#EXT-X-SESSION-KEY")
                    || trimmed.hasPrefix("#EXT-X-MEDIA")
                    || trimmed.hasPrefix("#EXT-X-I-FRAME-STREAM-INF") {
                    out.append(self.rewriteURIAttribute(in: line,
                                                        baseURL: manifestURL, origin: origin,
                                                        referer: referer,
                                                        userAgent: userAgent, report: report) + "\n")
                } else {
                    out.append(line + "\n")
                }
            } else if let resolved = URL(string: trimmed, relativeTo: manifestURL)?.absoluteURL {
                let playlist = variant || resolved.pathExtension.lowercased() == "m3u8"
                variant = false
                let token = self.registerEntry(Entry(report: report, playlist: playlist, origin: origin, url: resolved,
                                                     referer: referer,
                                                     userAgent: userAgent))
                let ext = playlist ? ".m3u8" : (resolved.pathExtension.isEmpty ? "" : "." + resolved.pathExtension)
                out.append("\(origin)/p/\(token)\(ext)\n")
            } else {
                out.append(line + "\n")
            }
        }
        return out.data(using: .utf8) ?? data
    }

    private func rewriteURIAttribute(in line: String,
                                     baseURL: URL, origin: String,
                                     referer: String?,
                                     userAgent: String?, report: Report) -> String {
        guard let range = line.range(of: #"URI="[^"]+""#, options: .regularExpression) else {
            return line
        }
        let match = String(line[range])
        let inner = String(match.dropFirst(5).dropLast(1))
        guard let resolved = URL(string: inner, relativeTo: baseURL)?.absoluteURL else {
            return line
        }
        let playlist = line.contains("#EXT-X-MEDIA:") || line.contains("#EXT-X-I-FRAME-STREAM-INF:") || resolved.pathExtension.lowercased() == "m3u8"
        let token = registerEntry(Entry(report: report, playlist: playlist, origin: origin, url: resolved, referer: referer, userAgent: userAgent))
        let ext = playlist ? ".m3u8" : (resolved.pathExtension.isEmpty ? "" : "." + resolved.pathExtension)
        let replacement = "URI=\"\(origin)/p/\(token)\(ext)\""
        return line.replacingOccurrences(of: match, with: replacement)
    }

    // MARK: - Response writing

    private func filteredHeaders(from resp: HTTPURLResponse,
                                 overrideLength: Int?,
                                 overrideType: String?) -> [(String, String)] {
        var out: [(String, String)] = []
        let drop: Set<String> = [
            "transfer-encoding", "connection", "keep-alive", "upgrade",
            "set-cookie", "set-cookie2", "te", "trailer", "proxy-authenticate", "proxy-authorization"
        ]
        for (k, v) in resp.allHeaderFields {
            guard let key = k as? String, let val = v as? String else { continue }
            let lk = key.lowercased()
            if drop.contains(lk) { continue }
            if overrideLength != nil && lk == "content-length" { continue }
            if overrideType != nil && lk == "content-type" { continue }
            out.append((key, val))
        }
        if let len = overrideLength { out.append(("Content-Length", String(len))) }
        if let t = overrideType { out.append(("Content-Type", t)) }
        return out
    }

    private func sendStatus(_ code: Int, on conn: NWConnection) {
        let msg = "HTTP/1.1 \(code) \(httpReason(code))\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        conn.send(content: msg.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel() })
    }

    private func httpReason(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 302: return "Found"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 416: return "Range Not Satisfiable"
        case 502: return "Bad Gateway"
        default: return ""
        }
    }

    // MARK: - LAN IP discovery

    // Never advertise a cellular address. Prefer the interface on the TV's subnet.
    private static func findLANIP(receiver: String?) -> String? {
        var target = in_addr()
        let hasTarget = receiver.map { inet_pton(AF_INET, $0, &target) == 1 } ?? false
        var fallback: String?
        for item in LocalNetwork.interfaces() {
            let host = String(cString: inet_ntoa(in_addr(s_addr: item.address.bigEndian)))
            if hasTarget && (item.address & item.mask) == (target.s_addr.bigEndian & item.mask) { return host }
            if fallback == nil || item.name == "en0" { fallback = host }
        }
        return fallback
    }
}

nonisolated enum LocalNetwork {
    /// The IPv4 networks this device is on over Wi-Fi or a cable, never cellular.
    static func interfaces() -> [(name: String, address: UInt32, mask: UInt32)] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, first != nil else { return [] }
        defer { freeifaddrs(first) }
        var found = [(name: String, address: UInt32, mask: UInt32)]()
        var cursor = first
        while let node = cursor {
            let item = node.pointee
            cursor = item.ifa_next
            let name = String(cString: item.ifa_name)
            guard name.hasPrefix("en"), item.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = item.ifa_addr, address.pointee.sa_family == AF_INET, let mask = item.ifa_netmask else { continue }
            found.append((name, UnsafeRawPointer(address).load(as: sockaddr_in.self).sin_addr.s_addr.bigEndian,
                          UnsafeRawPointer(mask).load(as: sockaddr_in.self).sin_addr.s_addr.bigEndian))
        }
        return found
    }
}
