import Foundation

struct HistoryItem: Identifiable, Codable, Hashable {
    var id = UUID()
    let title: String
    let url: URL
    let visitDate: Date
}
