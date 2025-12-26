import Foundation
import Combine
import SwiftUI

class HistoryManager: ObservableObject {
    static let shared = HistoryManager()
    
    @Published var history: [HistoryItem] = []
    
    private let kHistoryKey = "browser_history_v1"
    private let maxHistoryItems = 100
    
    init() {
        loadHistory()
    }
    
    func addToHistory(title: String, url: URL) {
        // Remove duplicate if exists (bring to top)
        if let existingIndex = history.firstIndex(where: { $0.url == url }) {
            history.remove(at: existingIndex)
        }
        
        // Create new item
        let newItem = HistoryItem(title: title, url: url, visitDate: Date())
        history.insert(newItem, at: 0)
        
        // Cap size
        if history.count > maxHistoryItems {
            history = Array(history.prefix(maxHistoryItems))
        }
        
        saveHistory()
    }
    
    func clearHistory() {
        history.removeAll()
        saveHistory()
    }
    
    func removeHistory(at offsets: IndexSet) {
        history.remove(atOffsets: offsets)
        saveHistory()
    }
    
    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: kHistoryKey)
        }
    }
    
    private func loadHistory() {
        if let data = UserDefaults.standard.data(forKey: kHistoryKey),
           let decoded = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            history = decoded
        }
    }
}
