import Foundation

struct Bookmark: Identifiable, Codable, Hashable {
    var id = UUID()
    let title: String
    let url: URL
}
