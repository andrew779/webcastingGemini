import SwiftUI

struct LibrarySheet: View {
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @ObservedObject private var history = HistoryManager.shared
    let currentTitle: String
    let currentURL: URL?
    @Binding var historySelected: Bool
    let onSelect: (URL) -> Void
    let onClose: () -> Void
    @State private var query = ""
    @State private var clear = false
    @State private var adding = false
    @State private var title = ""

    private func match(_ name: String, _ url: URL) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || url.absoluteString.localizedCaseInsensitiveContains(query)
    }

    var body: some View {
        VStack(spacing: 14) {
            PanelHeading(title: String(localized: "Library"), close: onClose)
            Picker(String(localized: "Library"), selection: $historySelected) {
                Text(String(localized: "Bookmarks")).tag(false)
                Text(String(localized: "History")).tag(true)
            }.pickerStyle(.segmented)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(LiquidTheme.muted)
                TextField(String(localized: "Search titles or sites"), text: $query).textFieldStyle(.plain)
                if !query.isEmpty { IconButton("xmark.circle.fill", String(localized: "Clear search")) { query = "" } }
            }.padding(.horizontal, 12).frame(minHeight: 44).panel()
            if !historySelected, let url = currentURL {
                let saved = bookmarks.bookmarks.contains { $0.url == url }
                Button {
                    title = currentTitle.isEmpty ? url.host ?? "" : currentTitle
                    adding = true
                } label: {
                    Label(saved ? String(localized: "Page bookmarked") : String(localized: "Bookmark this page"), systemImage: saved ? "checkmark" : "bookmark")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.bordered).disabled(saved)
            }
            let entries = historySelected
                ? history.history.map { Bookmark(id: $0.id, title: $0.title, url: $0.url) }
                : bookmarks.bookmarks
            let results = entries.filter { match($0.title, $0.url) }
            if results.isEmpty {
                ContentUnavailableView(query.isEmpty ? (historySelected ? String(localized: "No playback history") : String(localized: "No bookmarks yet")) : String(localized: "No matches"),
                                       systemImage: historySelected ? "clock" : "bookmark")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { item in
                            HStack(spacing: 4) {
                                SiteRow(title: item.title, url: item.url, symbol: historySelected ? "clock" : "bookmark") {
                                    onSelect(item.url)
                                }
                                Menu {
                                    Button(String(localized: "Remove"), role: .destructive) {
                                        if historySelected, let i = history.history.firstIndex(where: { $0.id == item.id }) {
                                            history.removeHistory(at: IndexSet(integer: i))
                                        } else if let i = bookmarks.bookmarks.firstIndex(where: { $0.id == item.id }) {
                                            bookmarks.removeBookmark(at: IndexSet(integer: i))
                                        }
                                    }
                                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                                .accessibilityLabel(String(localized: "More actions"))
                            }
                            Divider()
                        }
                    }
                }
            }
            if historySelected && !history.history.isEmpty {
                Button(String(localized: "Clear playback history"), role: .destructive) { clear = true }
                    .confirmationDialog(String(localized: "Clear all playback history?"), isPresented: $clear, titleVisibility: .visible) {
                        Button(String(localized: "Clear"), role: .destructive) { history.clearHistory() }
                        Button(String(localized: "Cancel"), role: .cancel) {}
                    }
            }
        }.padding(18)
        .alert(String(localized: "Add bookmark"), isPresented: $adding) {
            TextField(String(localized: "Name"), text: $title)
            Button(String(localized: "Save")) {
                if let currentURL { bookmarks.addBookmark(title: title, url: currentURL) }
            }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
    }
}
