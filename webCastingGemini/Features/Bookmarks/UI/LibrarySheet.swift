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
            PanelHeading(title: "资料库", close: onClose)
            Picker("资料库", selection: $historySelected) {
                Text("书签").tag(false)
                Text("播放历史").tag(true)
            }.pickerStyle(.segmented)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(LiquidTheme.muted)
                TextField("搜索片名或网站", text: $query).textFieldStyle(.plain)
                if !query.isEmpty { IconButton("xmark.circle.fill", "清除搜索") { query = "" } }
            }.padding(.horizontal, 12).frame(minHeight: 44).panel()
            if !historySelected, let url = currentURL {
                let saved = bookmarks.bookmarks.contains { $0.url == url }
                Button {
                    title = currentTitle.isEmpty ? url.host ?? "" : currentTitle
                    adding = true
                } label: {
                    Label(saved ? "已收藏此页" : "收藏当前页面", systemImage: saved ? "checkmark" : "bookmark")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.bordered).disabled(saved)
            }
            let entries = historySelected
                ? history.history.map { Bookmark(id: $0.id, title: $0.title, url: $0.url) }
                : bookmarks.bookmarks
            let results = entries.filter { match($0.title, $0.url) }
            if results.isEmpty {
                ContentUnavailableView(query.isEmpty ? (historySelected ? "暂无播放记录" : "还没有书签") : "未找到匹配项",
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
                                    Button("移除", role: .destructive) {
                                        if historySelected, let i = history.history.firstIndex(where: { $0.id == item.id }) {
                                            history.removeHistory(at: IndexSet(integer: i))
                                        } else if let i = bookmarks.bookmarks.firstIndex(where: { $0.id == item.id }) {
                                            bookmarks.removeBookmark(at: IndexSet(integer: i))
                                        }
                                    }
                                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                                .accessibilityLabel("更多操作")
                            }
                            Divider()
                        }
                    }
                }
            }
            if historySelected && !history.history.isEmpty {
                Button("清空播放历史", role: .destructive) { clear = true }
                    .confirmationDialog("清空全部播放历史？", isPresented: $clear, titleVisibility: .visible) {
                        Button("清空", role: .destructive) { history.clearHistory() }
                        Button("取消", role: .cancel) {}
                    }
            }
        }.padding(18)
        .alert("添加书签", isPresented: $adding) {
            TextField("名称", text: $title)
            Button("保存") {
                if let currentURL { bookmarks.addBookmark(title: title, url: currentURL) }
            }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        }
    }
}
