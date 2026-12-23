import Foundation

/// A finite MPEG-TS playlist exposed as a single seekable byte resource.
/// Offsets come from HTTP lengths, never from approximate HLS bitrates.
nonisolated struct TransportStream: Sendable {
    /// Tells a TV that it may request any byte range of this or an MP4 stream.
    /// Without this, LG webOS answers Seek with 501 and its remote cannot skip.
    static let dlnaFeatures = "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"

    struct Part: Sendable {
        let url: URL
        let bytes: Range<Int>
        let time: Double
    }
    /// Why an episode cannot be served as one stream. Never carries an address,
    /// because video URLs can contain access tokens.
    enum Failure: Error, Equatable {
        case http(Int), timedOut, unreachable
        case encrypted, live, discontinuous, separateAudio, tooLong, invalidSegment, unsupported

        init(_ error: Error) {
            if let failure = error as? Failure { self = failure }
            else if (error as? URLError)?.code == .timedOut { self = .timedOut }
            else { self = error is URLError ? .unreachable : .unsupported }
        }

        var mayRecover: Bool {
            switch self {
            case .http(let status): status == 408 || status == 429 || status >= 500
            case .timedOut, .unreachable: true
            default: false
            }
        }

        var reason: String {
            switch self {
            case .http(let status): String(format: String(localized: "the video source returned HTTP %d"), status)
            case .timedOut: String(localized: "the video source timed out")
            case .unreachable: String(localized: "the video source could not be reached")
            case .encrypted: String(localized: "the video is encrypted")
            case .live: String(localized: "the video is a live stream")
            case .discontinuous: String(localized: "the video has inserted sections")
            case .separateAudio: String(localized: "the audio is a separate track")
            case .tooLong: String(localized: "the video has too many segments")
            case .invalidSegment: String(localized: "a video segment is invalid")
            case .unsupported: String(localized: "the video format is not supported")
            }
        }
    }

    /// Repeats short-lived source failures. No attempt starts after 20 seconds,
    /// so an unresponsive source is still reported in reasonable time.
    static func retrying<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        let start = ContinuousClock.now
        for delay in [400, 1200] {
            do { return try await work() }
            catch {
                try Task.checkCancellation()
                guard Failure(error).mayRecover, start.duration(to: .now) < .seconds(20) else { throw error }
                try await Task.sleep(for: .milliseconds(delay))
            }
        }
        return try await work()
    }

    let parts: [Part]
    let length: Int
    let duration: Int

    func starting(at seconds: Int) -> (Self, Int) {
        let index = parts.lastIndex { $0.time <= Double(seconds) } ?? 0
        let first = parts[index]
        let offset = Int(first.time.rounded())
        let remaining = parts[index...].map { part in
            let start = part.bytes.lowerBound - first.bytes.lowerBound
            return Part(url: part.url, bytes: start..<(start + part.bytes.count), time: part.time - first.time)
        }
        return (Self(parts: remaining, length: length - first.bytes.lowerBound, duration: max(1, duration - offset)), offset)
    }

    static func range(_ header: String?, length: Int) -> Range<Int>? {
        guard let header else { return 0..<length }
        guard header.lowercased().hasPrefix("bytes=") else { return nil }
        let fields = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 2 else { return nil }
        if fields[0].isEmpty {
            guard let suffix = Int(fields[1]), suffix > 0 else { return nil }
            return max(0, length - suffix)..<length
        }
        guard let start = Int(fields[0]), start >= 0, start < length else { return nil }
        if fields[1].isEmpty { return start..<length }
        guard let last = Int(fields[1]), last >= start else { return nil }
        return start..<(min(last, length - 1) + 1)
    }

    static func prepare(_ request: URLRequest, session: URLSession,
                        progress: @escaping @MainActor @Sendable (Int) -> Void) async throws -> Self {
        var request = request
        request.timeoutInterval = 12
        // Resolve one master playlist. Do not merge external audio, encrypted
        // streams, live windows or timelines requiring a remux.
        for depth in 0...1 {
            let current = request
            let (base, lines) = try await retrying { try await playlist(current, session: session) }
            let media = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }
            func resolve(_ line: String) throws -> URL {
                guard let url = URL(string: line, relativeTo: base)?.absoluteURL,
                      ["http", "https"].contains(url.scheme), url.user == nil, url.password == nil
                else { throw Failure.unsupported }
                return url
            }
            func has(_ tags: String...) -> Bool {
                lines.contains { line in tags.contains { line.hasPrefix($0) } }
            }
            if has("#EXT-X-STREAM-INF:") {
                if lines.contains(where: { $0.contains("AUDIO=") }) { throw Failure.separateAudio }
                guard depth == 0, let variant = media.first else { throw Failure.unsupported }
                request.url = try resolve(variant)
                continue
            }
            if has("#EXT-X-KEY:") { throw Failure.encrypted }
            if has("#EXT-X-DISCONTINUITY") { throw Failure.discontinuous }
            if !lines.contains("#EXT-X-ENDLIST") { throw Failure.live }
            if media.count > 1500 { throw Failure.tooLong }
            let times = lines.filter { $0.hasPrefix("#EXTINF:") }.compactMap {
                Double($0.dropFirst(8).prefix { $0 != "," })
            }
            let seconds = times.reduce(0,+)
            guard !media.isEmpty, times.count == media.count, times.allSatisfy({ $0 > 0 }), (0.01...8640000).contains(seconds),
                  !has("#EXT-X-MAP:", "#EXT-X-BYTERANGE:", "#EXT-X-GAP", "#EXT-X-I-FRAMES-ONLY")
            else { throw Failure.unsupported }
            let urls = try media.map(resolve)
            guard urls.allSatisfy({ $0.pathExtension.lowercased() == "ts" }) else { throw Failure.unsupported }
            let template = request
            var lengths = Array(repeating: 0, count: urls.count)
            try await withThrowingTaskGroup(of: (Int, Int).self) { group in
                func add(_ index: Int) {
                    group.addTask {
                        try Task.checkCancellation()
                        var req = template
                        req.url = urls[index]
                        let segment = req
                        return (index, try await retrying { try await length(of: segment, session: session) })
                    }
                }
                let batch = min(6, urls.count)
                for i in 0..<batch { add(i) }
                var done = 0
                while let (index, length) = try await group.next() {
                    lengths[index] = length
                    done += 1
                    if done + batch <= urls.count { add(done + batch - 1) }
                    await progress(done * 100 / urls.count)
                }
            }
            var offset = 0
            var time = 0.0
            let parts = urls.indices.map { i in
                defer { offset += lengths[i]; time += times[i] }
                return Part(url: urls[i], bytes: offset..<(offset + lengths[i]), time: time)
            }
            return Self(parts: parts, length: offset, duration: Int(seconds.rounded()))
        }
        throw Failure.unsupported
    }

    private static func playlist(_ request: URLRequest, session: URLSession) async throws -> (URL, [String]) {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, let base = http.url else { throw Failure.unsupported }
        guard http.statusCode == 200 else { throw Failure.http(http.statusCode) }
        var lines = [String]()
        var size = 0
        for try await line in bytes.lines {
            size += line.utf8.count + 1
            guard size < 1024 * 1024 else { throw Failure.tooLong }
            lines.append(line.trimmingCharacters(in: .whitespaces))
        }
        guard lines.first == "#EXTM3U" else { throw Failure.unsupported }
        return (base, lines)
    }

    /// Asks for the exact size. Some sources refuse or drop HEAD, so any HEAD
    /// problem falls through to a one-byte GET, whose answer is final.
    private static func length(of request: URLRequest, session: URLSession) async throws -> Int {
        var request = request
        request.httpMethod = "HEAD"
        var length = -1
        if let (_, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 {
            length = Int(response.expectedContentLength)
        }
        try Task.checkCancellation()
        if length <= 0 {
            request.httpMethod = "GET"
            request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw Failure.unsupported }
            switch http.statusCode {
            case 206: length = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int($0) } ?? -1
            case 200: length = Int(http.expectedContentLength)
            default: throw Failure.http(http.statusCode)
            }
        }
        guard (188...67108864).contains(length), length % 188 == 0 else { throw Failure.invalidSegment }
        return length
    }
}
