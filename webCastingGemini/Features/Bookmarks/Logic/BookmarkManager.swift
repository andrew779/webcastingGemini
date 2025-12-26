import Foundation
import Combine
import SwiftUI



class BookmarkManager: ObservableObject {
    static let shared = BookmarkManager()
    
    @Published var bookmarks: [Bookmark] = []
    
    private let kBookmarksKey = "saved_bookmarks_v1"
    
    init() {
        loadBookmarks()
        // Seed if empty
        if bookmarks.isEmpty {
            addBookmark(title: "YouTube", url: URL(string: "https://www.youtube.com")!)
            addBookmark(title: "Google", url: URL(string: "https://www.google.com")!)
            addBookmark(title: "Vimeo", url: URL(string: "https://vimeo.com")!)
        }
    }
    
    func addBookmark(title: String, url: URL) {
        let newBookmark = Bookmark(title: title, url: url)
        bookmarks.append(newBookmark)
        saveBookmarks()
    }
    
    func removeBookmark(at offsets: IndexSet) {
        bookmarks.remove(atOffsets: offsets)
        saveBookmarks()
    }
    
    private func saveBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: kBookmarksKey)
        }
    }
    
    private func loadBookmarks() {
        if let data = UserDefaults.standard.data(forKey: kBookmarksKey),
           let decoded = try? JSONDecoder().decode([Bookmark].self, from: data) {
            bookmarks = decoded
        }
    }
}
