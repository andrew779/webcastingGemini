import SwiftUI

struct LibrarySheet: View {
    @ObservedObject var bookmarkManager = BookmarkManager.shared
    @ObservedObject var historyManager = HistoryManager.shared
    
    var currentTitle: String?
    var currentURL: URL?
    var onSelect: (URL) -> Void
    var onClose: () -> Void
    
    @State private var selectedTab = 0 // 0: Bookmarks, 1: History
    @State private var isAddingBookmark: Bool = false
    @State private var customBookmarkTitle: String = ""
    
    var body: some View {
        VStack(spacing: 0) {
            // Header Section
            VStack(spacing: 12) {
                // Title & Close
                HStack {
                    Text("Library")
                        .font(LiquidTheme.Fonts.heroTitle)
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                }
                
                // Segmented Control
                Picker("Tab", selection: $selectedTab) {
                    Text("Bookmarks").tag(0)
                    Text("History").tag(1)
                }
                .pickerStyle(.segmented)
                
                // Add Bookmark UI (Only on Bookmarks Tab)
                if selectedTab == 0, let url = currentURL, let title = currentTitle {
                   addBookmarkSection(url: url, title: title)
                }
            }
            .padding()
            .background(LiquidTheme.sheetMaterial)
            
            // List Content
            if selectedTab == 0 {
                bookmarksList
            } else {
                historyList
            }
        }
        .background(LiquidTheme.sheetMaterial)
        .presentationDetents([.medium, .large])
    }
    
    // MARK: - Subviews
    
    @ViewBuilder
    func addBookmarkSection(url: URL, title: String) -> some View {
        if isAddingBookmark {
            HStack {
                TextField("Name", text: $customBookmarkTitle)
                    .textFieldStyle(.roundedBorder)
                    .font(LiquidTheme.Fonts.navText)
                
                Button("Save") {
                    bookmarkManager.addBookmark(title: customBookmarkTitle, url: url)
                    isAddingBookmark = false
                }
                .fontWeight(.bold)
                .foregroundStyle(.blue)
            }
            .padding(.top, 4)
        } else {
            Button(action: {
                customBookmarkTitle = title
                isAddingBookmark = true
            }) {
                HStack {
                    Image(systemName: "plus.circle.fill")
                    Text("Bookmark Current Page")
                }
                .font(LiquidTheme.Fonts.navText)
                .padding(8)
                .background(Color.blue.opacity(0.1))
                .clipShape(Capsule())
            }
            .padding(.top, 4)
        }
    }
    
    var bookmarksList: some View {
        List {
            ForEach(bookmarkManager.bookmarks) { bookmark in
                Button(action: { onSelect(bookmark.url) }) {
                    HStack(spacing: 16) {
                        iconView(title: bookmark.title, color: .blue)
                        
                        VStack(alignment: .leading) {
                            Text(bookmark.title)
                                .font(LiquidTheme.Fonts.navText)
                                .foregroundStyle(.primary)
                            Text(bookmark.url.host ?? "link")
                                .font(LiquidTheme.Fonts.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .onDelete(perform: bookmarkManager.removeBookmark)
        }
        .listStyle(.plain)
    }
    
    var historyList: some View {
        List {
            // Check if empty
            if historyManager.history.isEmpty {
                Text("No history yet")
                    .foregroundStyle(.secondary)
                    .padding()
            }
            
            ForEach(historyManager.history) { item in
                Button(action: { onSelect(item.url) }) {
                    HStack(spacing: 16) {
                        iconView(title: item.title, color: .gray)
                        
                        VStack(alignment: .leading) {
                            Text(item.title)
                                .font(LiquidTheme.Fonts.navText)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(item.url.absoluteString) // Show full URL or Host
                                .font(LiquidTheme.Fonts.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .onDelete(perform: historyManager.removeHistory)
            
            if !historyManager.history.isEmpty {
                Button("Clear History", role: .destructive) {
                    historyManager.clearHistory()
                }
            }
        }
        .listStyle(.plain)
    }
    
    func iconView(title: String, color: Color) -> some View {
        ZStack {
            if let firstChar = title.first {
                Text(String(firstChar).uppercased())
                    .font(.headline)
                    .foregroundStyle(.white)
            } else {
                Image(systemName: "globe")
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 40, height: 40)
        .background(color.gradient)
        .clipShape(Circle())
    }
}

#Preview {
    LibrarySheet(onSelect: { _ in }, onClose: {})
}
