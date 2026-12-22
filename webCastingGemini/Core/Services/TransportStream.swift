import Foundation

/// A finite MPEG-TS playlist exposed as a single seekable byte resource.
/// Offsets come from HTTP lengths, never from approximate HLS bitrates.
nonisolated struct TransportStream: Sendable {
    struct Part: Sendable {
        let url: URL
        let bytes: Range<Int>
        let time: Double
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
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let base = response.url, (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            var lines = [String]()
            var size = 0
            for try await line in bytes.lines {
                size += line.utf8.count + 1
                guard size < 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
                lines.append(line.trimmingCharacters(in: .whitespaces))
            }
            guard lines.first == "#EXTM3U" else { throw URLError(.cannotDecodeContentData) }
            let media = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }
            func resolve(_ line: String) throws -> URL {
                guard let url = URL(string: line, relativeTo: base)?.absoluteURL,
                      ["http", "https"].contains(url.scheme), url.user == nil, url.password == nil
                else { throw URLError(.badURL) }
                return url
            }
            if depth == 0, lines.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }),
               !lines.contains(where: { $0.contains("AUDIO=") }), let variant = media.first {
                request.url = try resolve(variant)
                continue
            }
            let unsupported = ["#EXT-X-KEY:", "#EXT-X-MAP:", "#EXT-X-DISCONTINUITY", "#EXT-X-BYTERANGE:", "#EXT-X-GAP", "#EXT-X-I-FRAMES-ONLY"]
            let times = lines.filter { $0.hasPrefix("#EXTINF:") }.compactMap {
                Double($0.dropFirst(8).prefix { $0 != "," })
            }
            let seconds = times.reduce(0,+)
            guard lines.contains("#EXT-X-ENDLIST"), (1...1500).contains(media.count),
                  times.count == media.count, times.allSatisfy({ $0 > 0 }), (0.01...8640000).contains(seconds),
                  !lines.contains(where: { line in unsupported.contains(where: { line.hasPrefix($0) }) })
            else { throw URLError(.unsupportedURL) }
            let urls = try media.map(resolve)
            guard urls.allSatisfy({ $0.pathExtension.lowercased() == "ts" }) else { throw URLError(.unsupportedURL) }
            let template = request
            var lengths = Array(repeating: 0, count: urls.count)
            try await withThrowingTaskGroup(of: (Int, Int).self) { group in
                func add(_ index: Int) {
                    group.addTask {
                        try Task.checkCancellation()
                        var req = template
                        req.url = urls[index]
                        req.httpMethod = "HEAD"
                        let (_, response) = try await session.data(for: req)
                        var length = (response as? HTTPURLResponse)?.statusCode == 200 ? Int(response.expectedContentLength) : -1
                        if length <= 0 {
                            req.httpMethod = "GET"
                            req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                            let (bytes, fallback) = try await session.bytes(for: req)
                            defer { bytes.task.cancel() }
                            if let http = fallback as? HTTPURLResponse {
                                if http.statusCode == 206 {
                                    length = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int($0) } ?? -1
                                } else if http.statusCode == 200 { length = Int(http.expectedContentLength) }
                            }
                        }
                        guard (188...67108864).contains(length), length % 188 == 0 else { throw URLError(.cannotDecodeContentData) }
                        return (index, length)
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
        throw URLError(.unsupportedURL)
    }
}
