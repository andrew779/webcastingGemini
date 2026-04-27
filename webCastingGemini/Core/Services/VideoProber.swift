import Foundation
import CoreGraphics

/// Lightweight metadata pulled from the manifest / container without ever
/// playing the video. Used to distinguish ads from real content (duration is
/// usually enough — ads are seconds, real videos are minutes) and to surface
/// resolution/bitrate to the user.
struct VideoMetadata: Hashable {
    var duration: TimeInterval?   // nil = unknown / live
    var isLive: Bool = false
    var width: Int?
    var height: Int?
    var bitrate: Int?             // bits per second
}

/// Probes detected video URLs with the captured Referer/User-Agent so
/// hot-link-protected CDNs cooperate. Async; never throws — failure just
/// returns an empty `VideoMetadata`.
final class VideoProber {
    static let shared = VideoProber()

    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    func probe(_ video: DetectedVideo) async -> VideoMetadata {
        let lower = video.url.absoluteString.lowercased()
        if lower.contains(".m3u8") || video.quality == "HLS" {
            return await probeHLS(video)
        }
        if lower.contains(".mpd") || video.quality == "DASH" {
            return await probeDASH(video)
        }
        // Treat everything else as MP4-family.
        return await probeMP4(video)
    }

    // MARK: - HTTP helper

    private func get(_ url: URL,
                     referer: String?,
                     userAgent: String?,
                     range: String? = nil) async -> (Data, HTTPURLResponse)? {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        if let r = referer, !r.isEmpty { req.setValue(r, forHTTPHeaderField: "Referer") }
        if let ua = userAgent, !ua.isEmpty { req.setValue(ua, forHTTPHeaderField: "User-Agent") }
        if let range = range { req.setValue(range, forHTTPHeaderField: "Range") }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { return nil }
            return (data, http)
        } catch {
            return nil
        }
    }

    // MARK: - HLS

    private func probeHLS(_ video: DetectedVideo) async -> VideoMetadata {
        guard let (data, _) = await get(video.url, referer: video.referer, userAgent: video.userAgent),
              let text = String(data: data, encoding: .utf8) else {
            return VideoMetadata()
        }
        return await parseHLS(text: text, manifestURL: video.url, referer: video.referer, userAgent: video.userAgent)
    }

    private func parseHLS(text: String,
                          manifestURL: URL,
                          referer: String?,
                          userAgent: String?,
                          depth: Int = 0) async -> VideoMetadata {
        var meta = VideoMetadata()

        // Master playlist? Look for #EXT-X-STREAM-INF and the URI line that follows.
        if text.contains("#EXT-X-STREAM-INF") {
            var bestBandwidth = -1
            var bestVariant: String?
            var pendingAttrs: String?
            text.enumerateLines { line, _ in
                if line.hasPrefix("#EXT-X-STREAM-INF") {
                    pendingAttrs = line
                } else if let attrs = pendingAttrs, !line.hasPrefix("#"), !line.isEmpty {
                    let bw = Self.attr(attrs, key: "BANDWIDTH").flatMap { Int($0) } ?? 0
                    if bw > bestBandwidth {
                        bestBandwidth = bw
                        bestVariant = line.trimmingCharacters(in: .whitespaces)
                        if let res = Self.attr(attrs, key: "RESOLUTION") {
                            let parts = res.lowercased().split(separator: "x")
                            if parts.count == 2,
                               let w = Int(parts[0]), let h = Int(parts[1]) {
                                meta.width = w
                                meta.height = h
                            }
                        }
                        meta.bitrate = bw > 0 ? bw : nil
                    }
                    pendingAttrs = nil
                }
            }
            // Recurse into the chosen variant once.
            if depth == 0,
               let variant = bestVariant,
               let variantURL = URL(string: variant, relativeTo: manifestURL)?.absoluteURL,
               let (vData, _) = await get(variantURL, referer: referer, userAgent: userAgent),
               let vText = String(data: vData, encoding: .utf8) {
                let inner = await parseHLS(text: vText, manifestURL: variantURL, referer: referer, userAgent: userAgent, depth: depth + 1)
                meta.duration = inner.duration
                meta.isLive = inner.isLive
            }
            return meta
        }

        // Media playlist: sum #EXTINF: durations. Live = no #EXT-X-ENDLIST.
        var total: Double = 0
        var hasEndlist = false
        text.enumerateLines { line, _ in
            if line.hasPrefix("#EXTINF:") {
                let payload = line.dropFirst("#EXTINF:".count)
                let value = payload.split(separator: ",").first.map(String.init) ?? String(payload)
                if let d = Double(value.trimmingCharacters(in: .whitespaces)) { total += d }
            } else if line.hasPrefix("#EXT-X-ENDLIST") {
                hasEndlist = true
            }
        }
        if total > 0 { meta.duration = total }
        meta.isLive = !hasEndlist && total == 0  // event/live with no segments yet
        return meta
    }

    private static func attr(_ line: String, key: String) -> String? {
        // Match KEY=VALUE or KEY="QUOTED VALUE", up to next comma at the top level.
        let pattern = "\(key)=(\"[^\"]*\"|[^,\\s]+)"
        guard let r = line.range(of: pattern, options: .regularExpression) else { return nil }
        var v = String(line[r].dropFirst(key.count + 1))
        if v.hasPrefix("\"") && v.hasSuffix("\"") { v = String(v.dropFirst().dropLast()) }
        return v
    }

    // MARK: - MP4

    private func probeMP4(_ video: DetectedVideo) async -> VideoMetadata {
        var meta = VideoMetadata()

        // Try the head of the file first ("fast-start" MP4s have moov up front).
        if let (data, http) = await get(video.url,
                                        referer: video.referer,
                                        userAgent: video.userAgent,
                                        range: "bytes=0-262143") {
            if let m = parseMP4(data: data) {
                if let d = m.duration { meta.duration = d }
                if let w = m.width { meta.width = w }
                if let h = m.height { meta.height = h }
                if meta.duration != nil { return meta }
            }

            // Fall back to the tail. Use Content-Range total if we have it,
            // otherwise read Content-Length from a HEAD.
            var total = totalLength(from: http)
            if total == nil {
                total = await contentLength(of: video)
            }
            if let total = total {
                let start = max(0, total - 1_048_576)
                if let (tailData, _) = await get(video.url,
                                                 referer: video.referer,
                                                 userAgent: video.userAgent,
                                                 range: "bytes=\(start)-\(total - 1)"),
                   let m = parseMP4(data: tailData) {
                    if let d = m.duration { meta.duration = d }
                    if let w = m.width { meta.width = w }
                    if let h = m.height { meta.height = h }
                }
            }
        }
        return meta
    }

    private func totalLength(from response: HTTPURLResponse) -> Int? {
        // Content-Range: bytes 0-262143/1234567
        if let cr = response.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.firstIndex(of: "/") {
            let suffix = cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            if let total = Int(suffix) { return total }
        }
        if let len = response.value(forHTTPHeaderField: "Content-Length"),
           let total = Int(len) { return total }
        return nil
    }

    private func contentLength(of video: DetectedVideo) async -> Int? {
        var req = URLRequest(url: video.url)
        req.httpMethod = "HEAD"
        if let r = video.referer { req.setValue(r, forHTTPHeaderField: "Referer") }
        if let ua = video.userAgent { req.setValue(ua, forHTTPHeaderField: "User-Agent") }
        do {
            let (_, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse,
               let len = http.value(forHTTPHeaderField: "Content-Length") {
                return Int(len)
            }
        } catch { }
        return nil
    }

    /// Walk top-level MP4 atoms looking for `moov.mvhd` (duration / timescale)
    /// and `moov.trak.tkhd` (width / height in 16.16 fixed point).
    private func parseMP4(data: Data) -> VideoMetadata? {
        guard let moov = findAtom("moov", in: data, range: 0..<data.count) else { return nil }
        var meta = VideoMetadata()

        if let mvhd = findAtom("mvhd", in: data, range: moov) {
            meta.duration = parseMVHD(data: data, range: mvhd)
        }
        // First trak's tkhd gives the visual track dimensions for typical files.
        if let trak = findAtom("trak", in: data, range: moov),
           let tkhd = findAtom("tkhd", in: data, range: trak) {
            if let dims = parseTKHD(data: data, range: tkhd) {
                meta.width = dims.width
                meta.height = dims.height
            }
        }
        return meta
    }

    /// Returns the byte range of the *contents* of the atom (after the 8-byte
    /// header), or nil if the atom isn't fully present in `data`.
    private func findAtom(_ type: String, in data: Data, range: Range<Int>) -> Range<Int>? {
        let typeBytes = Array(type.utf8)
        guard typeBytes.count == 4 else { return nil }
        var i = range.lowerBound
        while i + 8 <= range.upperBound {
            let size32 = readUInt32BE(data, at: i)
            var headerSize = 8
            var atomSize: Int
            if size32 == 1 {
                guard i + 16 <= range.upperBound else { return nil }
                let size64 = readUInt64BE(data, at: i + 8)
                atomSize = Int(size64)
                headerSize = 16
            } else if size32 == 0 {
                atomSize = range.upperBound - i // extends to end
            } else {
                atomSize = Int(size32)
            }
            guard atomSize >= headerSize else { return nil }
            let typeMatches = (0..<4).allSatisfy { data[i + 4 + $0] == typeBytes[$0] }
            let contentStart = i + headerSize
            let contentEnd = min(i + atomSize, range.upperBound)
            if typeMatches { return contentStart..<contentEnd }
            i += atomSize
        }
        return nil
    }

    private func parseMVHD(data: Data, range: Range<Int>) -> TimeInterval? {
        guard range.count >= 4 else { return nil }
        let version = data[range.lowerBound]
        if version == 0 {
            // 1 (version) + 3 (flags) + 4 (creation) + 4 (modification) + 4 (timescale) + 4 (duration)
            guard range.count >= 20 else { return nil }
            let timescale = readUInt32BE(data, at: range.lowerBound + 12)
            let duration = readUInt32BE(data, at: range.lowerBound + 16)
            guard timescale > 0 else { return nil }
            return Double(duration) / Double(timescale)
        } else {
            // version 1: 8-byte creation/modification, 4-byte timescale, 8-byte duration
            guard range.count >= 32 else { return nil }
            let timescale = readUInt32BE(data, at: range.lowerBound + 20)
            let duration = readUInt64BE(data, at: range.lowerBound + 24)
            guard timescale > 0 else { return nil }
            return Double(duration) / Double(timescale)
        }
    }

    private func parseTKHD(data: Data, range: Range<Int>) -> (width: Int, height: Int)? {
        // tkhd ends with width (4 bytes, 16.16 fixed) + height (4 bytes, 16.16 fixed).
        guard range.count >= 8 else { return nil }
        let widthFixed = readUInt32BE(data, at: range.upperBound - 8)
        let heightFixed = readUInt32BE(data, at: range.upperBound - 4)
        let w = Int(widthFixed >> 16)
        let h = Int(heightFixed >> 16)
        guard w > 0 || h > 0 else { return nil }
        return (w, h)
    }

    private func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1])
        let b2 = UInt32(data[offset + 2])
        let b3 = UInt32(data[offset + 3])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    private func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(data[offset + i]) }
        return v
    }

    // MARK: - DASH

    private func probeDASH(_ video: DetectedVideo) async -> VideoMetadata {
        var meta = VideoMetadata()
        guard let (data, _) = await get(video.url, referer: video.referer, userAgent: video.userAgent),
              let text = String(data: data, encoding: .utf8) else {
            return meta
        }
        // Extract mediaPresentationDuration="PT1H30M5.5S"
        if let r = text.range(of: #"mediaPresentationDuration="([^"]+)""#, options: .regularExpression) {
            let match = String(text[r])
            if let qStart = match.firstIndex(of: "\""),
               let qEnd = match.lastIndex(of: "\""), qStart != qEnd {
                let iso = String(match[match.index(after: qStart)..<qEnd])
                meta.duration = parseISO8601Duration(iso)
            }
        }
        return meta
    }

    private func parseISO8601Duration(_ s: String) -> TimeInterval? {
        // PT[nH][nM][nS] — only the time part is relevant for media.
        guard s.hasPrefix("PT") else { return nil }
        let body = s.dropFirst(2)
        var total: Double = 0
        var current = ""
        for ch in body {
            if ch.isNumber || ch == "." { current.append(ch) }
            else if let v = Double(current) {
                switch ch {
                case "H": total += v * 3600
                case "M": total += v * 60
                case "S": total += v
                default: break
                }
                current = ""
            }
        }
        return total > 0 ? total : nil
    }
}

// MARK: - Display helpers

extension VideoMetadata {
    var displayDuration: String? {
        if isLive { return "Live" }
        guard let d = duration, d > 0 else { return nil }
        let total = Int(d.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    var displayResolution: String? {
        if let h = height, h > 0 { return "\(h)p" }
        return nil
    }
}
