import Foundation

struct DetectedVideo: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let url: URL
    let quality: String // e.g., "1080p", "HLS"
    let isPreferred: Bool
}
