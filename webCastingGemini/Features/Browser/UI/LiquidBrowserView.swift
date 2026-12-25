import SwiftUI
import Combine

struct LiquidBrowserView: View {
    enum Panel: String, Identifiable {
        case cast, library
        var id: String { rawValue }
    }

    @StateObject private var browser = BrowserViewModel()
    @ObservedObject private var dlna = CastingManager.shared
    @ObservedObject private var player = CastManager.shared
    @ObservedObject private var history = HistoryManager.shared
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @State private var home = true
    @State private var draft = ""
    @State private var panel: Panel?
    @State private var expanded = true
    @State private var showHistory = false
    @State private var invalidAddress = false
    @FocusState private var editing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var playing: Bool { dlna.isCasting || player.isCasting }
    private var page: URL? { home ? nil : URL(string: browser.currentURLString) }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 960
            let compact = geo.size.width < 650
            let smallHeight = geo.size.height < 470
            VStack(spacing: 0) {
                header(compact: compact)
                Divider()
                HStack(spacing: 0) {
                    ZStack {
                        BrowserView(viewModel: browser)
                            .opacity(home ? 0 : 1).allowsHitTesting(!home).accessibilityHidden(home)
                        if home { startPage(compact: compact) }
                        if !home, let error = browser.failure {
                            ContentUnavailableView {
                                Label(String(localized: "Couldn’t open page"), systemImage: "wifi.exclamationmark")
                            } description: { Text(error) } actions: {
                                Button(String(localized: "Try again")) { open(draft) }.buttonStyle(.borderedProminent)
                            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(LiquidTheme.background)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if browser.isLoading && !home {
                            ProgressView(value: browser.estimatedProgress).progressViewStyle(.linear)
                        }
                    }
                    if wide, let panel {
                        Divider()
                        panelView(panel).frame(width: min(400, geo.size.width * 0.35))
                            .transition(.move(edge: .trailing))
                    }
                }
                if playing {
                    PlaybackDock(expanded: $expanded, compact: compact, limited: smallHeight && editing)
                }
                if compact && !home && !editing {
                    Divider()
                    HStack {
                        navigation
                        Spacer()
                        libraryButton
                        Spacer()
                        castButton(compact: false)
                    }.padding(.horizontal, 12).padding(.vertical, 3).background(LiquidTheme.surface)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: panel)
            .sheet(item: Binding(get: { wide ? nil : panel }, set: { if !wide { panel = $0 } })) { target in
                panelView(target)
                    .presentationDetents([.large]).presentationDragIndicator(.visible)
                    .preferredColorScheme(.dark)
            }
        }
        .background(LiquidTheme.background.ignoresSafeArea())
        .preferredColorScheme(.dark).tint(LiquidTheme.accent)
        .onChange(of: browser.currentURLString) { _, value in
            if !editing && !home { draft = value }
        }
        .onChange(of: editing) { _, focused in
            if !focused && !home && !browser.isLoading && browser.failure == nil && !browser.currentURLString.isEmpty {
                draft = browser.currentURLString
            }
        }
        .onChange(of: dlna.isCasting) { _, active in
            if active { panel = nil; expanded = true }
        }
        .onChange(of: dlna.isPlaying) { _, active in
            if active { browser.actionSubject.send(.pausePageMedia) }
        }
        .onChange(of: dlna.keepsAwake) { _, active in
            UIApplication.shared.isIdleTimerDisabled = active
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { dlna.appLeft() }
            if phase == .active { dlna.appReturned() }
        }
        .onChange(of: player.isCasting) { _, active in
            if active { browser.actionSubject.send(.pausePageMedia) }
        }
        .alert(String(localized: "TV connection"), isPresented: Binding(get: { dlna.error != nil }, set: { if !$0 { dlna.error = nil } })) {
            Button(String(localized: "Got it")) { dlna.error = nil }
        } message: { Text(dlna.error ?? "") }
        .alert(String(localized: "Enter a valid URL or search term"), isPresented: $invalidAddress) { Button(String(localized: "OK")) {} }
        .background {
            Group {
                Button("") { editing = true }.keyboardShortcut("l")
                Button("") { if !home { browser.reload() } }.keyboardShortcut("r")
                Button("") { if !home { browser.goBack() } }.keyboardShortcut("[")
                Button("") { if !home { browser.goForward() } }.keyboardShortcut("]")
            }.frame(width: 0, height: 0).clipped().accessibilityHidden(true)
        }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 10) {
            if home {
                Image(systemName: "play.tv.fill").font(.title2).foregroundStyle(LiquidTheme.accent).accessibilityHidden(true)
                Text("WebCast Z").font(.system(.title3, design: .rounded, weight: .bold)).lineLimit(1)
                Spacer()
                if !browser.currentURLString.isEmpty {
                    IconButton("safari", String(localized: "Back to page")) { home = false; draft = browser.currentURLString }
                }
            } else {
                if !compact { navigation }
                AddressBar(browser: browser, draft: $draft, focused: $editing, home: false, open: open)
                if compact && editing {
                    Button(String(localized: "Cancel")) { editing = false }.buttonStyle(.plain)
                }
            }
            if home || !compact {
                libraryButton
                castButton(compact: compact)
            }
        }
        .padding(.horizontal, compact ? 12 : 20).padding(.vertical, compact ? 5 : 9)
        .background(LiquidTheme.background)
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            IconButton("chevron.left", String(localized: "Back")) { browser.goBack() }.disabled(!browser.canGoBack)
            IconButton("chevron.right", String(localized: "Forward")) { browser.goForward() }.disabled(!browser.canGoForward)
            IconButton("house", String(localized: "Home")) { browser.actionSubject.send(.pausePageMedia); editing = false; home = true; draft = ""; panel = nil }
        }
    }

    private var libraryButton: some View {
        IconButton("book", String(localized: "Bookmarks and history")) { showHistory = false; toggle(.library) }
            .keyboardShortcut("b", modifiers: [.command, .shift])
    }

    private func castButton(compact: Bool) -> some View {
        CastStatusPill(count: browser.detectedVideos.featured.count, compact: compact) { toggle(.cast) }
    }

    private func toggle(_ value: Panel) {
        editing = false
        panel = panel == value ? nil : value
    }

    private func open(_ text: String) {
        guard let url = BrowserViewModel.address(for: text) else { invalidAddress = true; return }
        editing = false
        home = false
        panel = nil
        draft = url.absoluteString
        browser.failure = nil
        browser.isLoading = true
        browser.loadURL(draft)
    }

    @ViewBuilder private func panelView(_ value: Panel) -> some View {
        Group {
            switch value {
            case .cast:
                VideoDetectionSheet(videos: browser.detectedVideos, onCast: cast, onCancel: { panel = nil })
            case .library:
                LibrarySheet(currentTitle: browser.pageTitle, currentURL: page, historySelected: $showHistory,
                             onSelect: { open($0.absoluteString) }, onClose: { panel = nil })
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(LiquidTheme.surface)
    }

    private func cast(_ video: DetectedVideo) {
        guard !dlna.busy else { return }
        var video = video
        video.startTime = browser.startTime(for: video)
        if dlna.connectedDevice != nil { dlna.cast(video, relay: dlna.useRelay) }
        else { player.castVideo(video) }
        if let url = page ?? URL(string: browser.currentURLString), url.host != nil {
            history.addToHistory(title: video.displayTitle, url: url)
        }
        expanded = true
        panel = nil
    }

    private func startPage(compact: Bool) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                Image(systemName: "play.tv.fill")
                    .font(.system(size: compact ? 50 : 65, weight: .medium))
                    .foregroundStyle(LinearGradient(colors: [.white, LiquidTheme.accent], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .shadow(color: .purple.opacity(0.5), radius: 26).accessibilityHidden(true)
                Text(String(localized: "What’s on today?")).font(.system(size: compact ? 30 : 38, weight: .bold)).padding(.top, 16)
                Text(String(localized: "Open a video page, then tap Cast.")).multilineTextAlignment(.center)
                    .font(.subheadline).foregroundStyle(LiquidTheme.muted).padding(.top, 8)
                AddressBar(browser: browser, draft: $draft, focused: $editing, home: true, open: open)
                    .padding(.top, 26)
                HStack(spacing: 12) {
                    shortcut(String(localized: "Sample video"), icon: "play.fill", color: LiquidTheme.mint) { open(AppPages.sample) }
                    ForEach(bookmarks.bookmarks.prefix(compact ? 1 : 3)) { item in
                        shortcut(item.title, icon: "bookmark.fill", color: LiquidTheme.accent) { open(item.url.absoluteString) }
                    }
                    IconButton("ellipsis", String(localized: "All bookmarks")) { showHistory = false; panel = .library }
                        .background(LiquidTheme.raised, in: Circle())
                }.padding(.top, 20)
                HStack(spacing: 22) {
                    Button(String(localized: "Help")) { open(AppPages.support) }
                    Button(String(localized: "Privacy policy")) { open(AppPages.privacy) }
                }.font(.footnote).padding(.top, 18)
                if !history.history.isEmpty {
                    HStack {
                        Text(String(localized: "Recently played")).font(.headline)
                        Spacer()
                        Button(String(localized: "View history")) { showHistory = true; panel = .library }.font(.subheadline)
                    }.padding(.top, compact ? 36 : 52).padding(.bottom, 8)
                    ForEach(history.history.prefix(4)) { item in
                        SiteRow(title: item.title, url: item.url) { open(item.url.absoluteString) }
                        Divider()
                    }
                }
            }
            .frame(maxWidth: 620).padding(.horizontal, 24)
            .padding(.top, compact ? 50 : 85).padding(.bottom, 36)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(RadialGradient(colors: [Color(red: 0.22, green: 0.16, blue: 0.43), LiquidTheme.background],
                                   center: UnitPoint(x: 0.5, y: 0.14), startRadius: 0, endRadius: compact ? 310 : 490))
    }

    private func shortcut(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.subheadline.weight(.medium)).lineLimit(1)
                .foregroundStyle(.white, color).padding(.horizontal, 16).frame(minHeight: 44)
                .panel(corner: 24)
        }.buttonStyle(.plain)
    }
}
