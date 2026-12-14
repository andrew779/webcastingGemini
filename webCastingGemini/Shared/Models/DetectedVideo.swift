import Foundation

struct DetectedVideo: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let url: URL
    let quality: String // e.g., "1080p", "HLS"
    let isPreferred: Bool
    let referer: String?
    let userAgent: String?
    var primary = false
    var metadata: VideoMetadata?

    init(title: String,
         url: URL,
         quality: String,
         isPreferred: Bool,
         referer: String? = nil,
         userAgent: String? = nil,
         metadata: VideoMetadata? = nil) {
        self.title = title
        self.url = url
        self.quality = quality
        self.isPreferred = isPreferred
        self.referer = referer
        self.userAgent = userAgent
        self.metadata = metadata
    }
}

extension Array where Element == DetectedVideo {
    var featured: Self {
        guard contains(where: { ($0.metadata?.duration ?? 0) >= 60 }) else { return self }
        return filter { $0.primary || ($0.metadata?.duration ?? .infinity) > 2 }
    }
}
