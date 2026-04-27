import Foundation
import Network
import Darwin

/// In-process HTTP server that re-streams video URLs while injecting the
/// captured `Referer` / `User-Agent` headers. Many CDNs (especially Chinese
/// streaming sites like iyifan.tv) reject requests without a matching Referer
/// even when AVPlayer or a DLNA receiver tries to fetch the URL directly.
///
/// Usage:
///   let proxied = VideoProxyServer.shared.proxiedURL(for: video)
///   AVPlayer(url: proxied)            // AirPlay-friendly
///   dlna.loadMedia(url: proxied, ...) // DLNA-friendly (binds on LAN IP)
///
/// For HLS playlists we rewrite child URIs (variant playlists, segments, keys,
/// init MAPs) so every downstream request also flows through the proxy.
final class VideoProxyServer: NSObject {
    static let shared = VideoProxyServer()

    struct Entry {
        let url: URL
        let referer: String?
        let userAgent: String?
    }

    private(set) var port: UInt16 = 0
    private(set) var lanIP: String?

    private var listener: NWListener?
    private var entries: [String: Entry] = [:]
    private let entriesLock = NSLock()
    private let queue = DispatchQueue(label: "VideoProxyServer.network", qos: .userInitiated)
    private var started = false

    // MARK: - Lifecycle

    func ensureStarted() {
        objc_sync_enter(self)
        defer { objc_sync_exit(self) }
        guard !started else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    if let p = listener.port {
                        self.port = p.rawValue
                        self.lanIP = Self.findLANIP()
                        print("VideoProxyServer: ready on \(self.lanIP ?? "127.0.0.1"):\(p.rawValue)")
                    }
                case .failed(let err):
                    print("VideoProxyServer: listener failed: \(err)")
                default:
                    break
                }
            }
            listener.start(queue: queue)
            self.listener = listener
            self.started = true
        } catch {
            print("VideoProxyServer: failed to start: \(error)")
        }
    }

    /// Returns a proxied URL the player/TV can fetch, or the original URL if
    /// no headers need injecting (or the proxy failed to start).
    func proxiedURL(for video: DetectedVideo) -> URL {
        let hasReferer = (video.referer?.isEmpty == false)
        let hasUA = (video.userAgent?.isEmpty == false)
        guard hasReferer || hasUA else { return video.url }

        ensureStarted()

        // Wait briefly for the listener to bind a port.
        let deadline = Date().addingTimeInterval(2)
        while port == 0 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard port != 0 else { return video.url }

        let token = registerEntry(Entry(url: video.url, referer: video.referer, userAgent: video.userAgent))
        let host = lanIP ?? "127.0.0.1"
        let ext = video.url.pathExtension.isEmpty ? "" : "." + video.url.pathExtension
        return URL(string: "http://\(host):\(port)/p/\(token)\(ext)") ?? video.url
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
        let isHead = request.method.uppercased() == "HEAD"
        Task.detached { [weak self] in
            await self?.proxy(entry: entry, clientHeaders: request.headers, conn: conn, isHead: isHead)
        }
    }

    private func proxy(entry: Entry, clientHeaders: [String: String], conn: NWConnection, isHead: Bool) async {
        var req = URLRequest(url: entry.url)
        req.httpMethod = isHead ? "HEAD" : "GET"
        if let r = entry.referer, !r.isEmpty { req.setValue(r, forHTTPHeaderField: "Referer") }
        if let ua = entry.userAgent, !ua.isEmpty { req.setValue(ua, forHTTPHeaderField: "User-Agent") }
        // Forward Range so AVPlayer / Range-aware DLNA receivers can seek.
        if let range = clientHeaders["range"] { req.setValue(range, forHTTPHeaderField: "Range") }
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.timeoutInterval = 30

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                sendStatus(502, on: conn); return
            }

            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let isManifest = !isHead && (
                contentType.contains("mpegurl")
                || entry.url.absoluteString.lowercased().contains(".m3u8")
            )

            let outBody: Data
            let overrideType: String?
            let overrideLength: Int?
            if isManifest {
                outBody = rewriteManifest(data: data,
                                          manifestURL: entry.url,
                                          referer: entry.referer,
                                          userAgent: entry.userAgent)
                overrideType = contentType.isEmpty ? "application/vnd.apple.mpegurl" : nil
                overrideLength = outBody.count
            } else {
                outBody = isHead ? Data() : data
                overrideType = nil
                overrideLength = nil
            }

            sendResponse(status: http.statusCode,
                         headers: filteredHeaders(from: http,
                                                  overrideLength: overrideLength,
                                                  overrideType: overrideType),
                         body: outBody,
                         on: conn)
        } catch {
            print("VideoProxyServer: upstream error for \(entry.url): \(error)")
            sendStatus(502, on: conn)
        }
    }

    // MARK: - HLS manifest rewriting

    private func rewriteManifest(data: Data,
                                 manifestURL: URL,
                                 referer: String?,
                                 userAgent: String?) -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return data }
        var out = ""
        text.enumerateLines { [weak self] line, _ in
            guard let self = self else { out.append(line + "\n"); return }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                out.append(line + "\n")
                return
            }
            if trimmed.hasPrefix("#") {
                if trimmed.hasPrefix("#EXT-X-KEY")
                    || trimmed.hasPrefix("#EXT-X-MAP")
                    || trimmed.hasPrefix("#EXT-X-SESSION-KEY")
                    || trimmed.hasPrefix("#EXT-X-MEDIA")
                    || trimmed.hasPrefix("#EXT-X-I-FRAME-STREAM-INF") {
                    out.append(self.rewriteURIAttribute(in: line,
                                                        baseURL: manifestURL,
                                                        referer: referer,
                                                        userAgent: userAgent) + "\n")
                } else {
                    out.append(line + "\n")
                }
            } else if let resolved = URL(string: trimmed, relativeTo: manifestURL)?.absoluteURL {
                let token = self.registerEntry(Entry(url: resolved,
                                                     referer: referer,
                                                     userAgent: userAgent))
                let host = self.lanIP ?? "127.0.0.1"
                let ext = resolved.pathExtension.isEmpty ? "" : "." + resolved.pathExtension
                out.append("http://\(host):\(self.port)/p/\(token)\(ext)\n")
            } else {
                out.append(line + "\n")
            }
        }
        return out.data(using: .utf8) ?? data
    }

    private func rewriteURIAttribute(in line: String,
                                     baseURL: URL,
                                     referer: String?,
                                     userAgent: String?) -> String {
        guard let range = line.range(of: #"URI="[^"]+""#, options: .regularExpression) else {
            return line
        }
        let match = String(line[range])
        let inner = String(match.dropFirst(5).dropLast(1))
        guard let resolved = URL(string: inner, relativeTo: baseURL)?.absoluteURL else {
            return line
        }
        let token = registerEntry(Entry(url: resolved, referer: referer, userAgent: userAgent))
        let host = lanIP ?? "127.0.0.1"
        let ext = resolved.pathExtension.isEmpty ? "" : "." + resolved.pathExtension
        let replacement = "URI=\"http://\(host):\(port)/p/\(token)\(ext)\""
        return line.replacingOccurrences(of: match, with: replacement)
    }

    // MARK: - Response writing

    private func filteredHeaders(from resp: HTTPURLResponse,
                                 overrideLength: Int?,
                                 overrideType: String?) -> [(String, String)] {
        var out: [(String, String)] = []
        let drop: Set<String> = [
            "transfer-encoding", "connection", "keep-alive", "upgrade",
            "te", "trailer", "proxy-authenticate", "proxy-authorization"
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

    private func sendResponse(status: Int,
                              headers: [(String, String)],
                              body: Data,
                              on conn: NWConnection) {
        var head = "HTTP/1.1 \(status) \(httpReason(status))\r\n"
        for (k, v) in headers { head.append("\(k): \(v)\r\n") }
        if !headers.contains(where: { $0.0.lowercased() == "content-length" }) {
            head.append("Content-Length: \(body.count)\r\n")
        }
        head.append("Connection: close\r\n\r\n")
        var data = head.data(using: .utf8) ?? Data()
        data.append(body)
        conn.send(content: data, completion: .contentProcessed { _ in conn.cancel() })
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

    private static func findLANIP() -> String? {
        var address: String?
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return nil }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let ifa = cur.pointee
            let family = ifa.ifa_addr.pointee.sa_family
            if family == UInt8(AF_INET) {
                let name = String(cString: ifa.ifa_name)
                if name == "en0" || name == "en1" || name == "pdp_ip0" {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(ifa.ifa_addr,
                                   socklen_t(ifa.ifa_addr.pointee.sa_len),
                                   &host, socklen_t(host.count),
                                   nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: host)
                        if !ip.hasPrefix("127.") {
                            address = ip
                            break
                        }
                    }
                }
            }
            ptr = ifa.ifa_next
        }
        return address
    }
}
