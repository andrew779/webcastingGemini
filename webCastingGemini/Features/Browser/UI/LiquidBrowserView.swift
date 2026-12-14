import Combine
import SwiftUI
import WebKit
import AVKit

struct LiquidBrowserView: View {
    @ObservedObject private var dlna = CastingManager.shared
    @StateObject private var viewModel = BrowserViewModel()
    @StateObject private var castManager = CastManager.shared
    @State private var urlInput: String = ""
    @State private var isVideoSheetPresented: Bool = false
    @State private var isBookmarksSheetPresented: Bool = false
    

    var body: some View {
        ZStack(alignment: .bottom) {
            // Background
            LiquidTheme.Colors.backgroundGradient
                .ignoresSafeArea()
            
            // 1. Web Content Layer
            BrowserView(viewModel: viewModel)
                .background(.clear) // Ensure webview is transparent-ish if needed or just sits on top
                .ignoresSafeArea()
            
            // 0. "Hidden" Video Player (Foreground Layer)
            // MUST be on TOP of the WebView to be considered "visible" by the Mac window server.
            // We use 1x1 pixel and low opacity to make it practically invisible to the user.
            if let player = castManager.player {
                HiddenPlayerView(player: player)
                    .frame(width: 50, height: 50) 
                    .opacity(1.0)
                    .allowsHitTesting(false) // Pass-through touches to WebView
            }
            
            // 2. Navigation Layer (Floating Capsule)
            VStack {
                // Optional: Progress Bar at top
                if viewModel.isLoading {
                    ProgressView(value: viewModel.estimatedProgress)
                        .progressViewStyle(.linear)
                        .tint(.blue)
                        .frame(height: 2)
                }
                
                Spacer()
                    .allowsHitTesting(false) // Critical: Let touches pass through the empty space
                
                // Now Playing Controls
                if dlna.isCasting {
                    DLNAControlBar()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.bottom, 8)
                } else if castManager.isCasting {
                    NowPlayingBar(castManager: castManager)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.bottom, 8)
                }
                
                // Floating Cast Pill
                Group {
                    CastStatusPill {
                        isVideoSheetPresented = true
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.bottom, -10) // Hug the bar
                }
                
                FloatingCapsule(
                    urlText: $urlInput,
                    isVideoDetected: .constant(!viewModel.detectedVideos.isEmpty),
                    canGoBack: viewModel.canGoBack,
                    canGoForward: viewModel.canGoForward,
                    onEditingChanged: { isEditing in isUserTyping = isEditing },
                    onBack: { viewModel.goBack() },
                    onForward: { viewModel.goForward() },
                    onReload: { viewModel.reload() },
                    onBookmarks: { isBookmarksSheetPresented = true },
                    onCast: { /* No-op, moved to Pill */ }
                )
                // Sync URL Input with WebView events
                .onChange(of: viewModel.currentURLString) { _, newValue in
                    if !isUserTyping { urlInput = newValue }
                }
                .onSubmit {
                    viewModel.loadURL(urlInput)
                }
            }
            .ignoresSafeArea(.keyboard)
            .onChange(of: dlna.isCasting) { _, active in
                if active { isVideoSheetPresented = false }
            }
            .onChange(of: dlna.isPlaying) { _, playing in
                if playing { viewModel.actionSubject.send(.pausePageMedia) }
            }
            .onChange(of: castManager.externalPlayback) { _, external in
                if external { viewModel.actionSubject.send(.pausePageMedia) }
            }
            .alert("DLNA", isPresented: Binding(get: { dlna.error != nil }, set: { if !$0 { dlna.error = nil } })) {
                Button("OK") { dlna.error = nil }
            } message: { Text(dlna.error ?? "") }
            
            // 3. Sheet Layer
            if isVideoSheetPresented {
                // Catch interactions outside sheet
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .onTapGesture { isVideoSheetPresented = false }
                    .transition(.opacity)
                
                VideoDetectionSheet(
                    videos: viewModel.detectedVideos,
                    onCast: { video in
                        // Use the explicitly selected renderer, otherwise AVPlayer.
                        if dlna.connectedDevice != nil {
                            dlna.cast(video, relay: dlna.useRelay)
                        } else {
                            CastManager.shared.castVideo(video)
                        }
                        
                        // Save to History (Watch History)
                        if let pageURL = URL(string: viewModel.currentURLString) {
                            HistoryManager.shared.addToHistory(title: viewModel.pageTitle, url: pageURL)
                        }
                        
                        isVideoSheetPresented = false
                    },
                    onCancel: { isVideoSheetPresented = false }
                )
                .transition(.move(edge: .bottom))
                .zIndex(2)
            }
            
            // 4. Bookmarks Sheet layer
            if isBookmarksSheetPresented {
               Color.black.opacity(0.3)
                   .ignoresSafeArea()
                   .onTapGesture { isBookmarksSheetPresented = false }
                   .transition(.opacity)
                
                LibrarySheet(
                    currentTitle: viewModel.pageTitle.isEmpty ? "Current Page" : viewModel.pageTitle,
                    currentURL: URL(string: viewModel.currentURLString),
                    onSelect: { url in
                        viewModel.loadURL(url.absoluteString)
                        isBookmarksSheetPresented = false
                    },
                    onClose: { isBookmarksSheetPresented = false }
                )
                .transition(.move(edge: .bottom))
                .zIndex(3)
            }
        }
        .animation(.spring(), value: isVideoSheetPresented)
        .animation(.spring(), value: isBookmarksSheetPresented)
        .animation(.default, value: viewModel.isLoading)
        .onAppear {
            urlInput = viewModel.currentURLString
        }
        .background(keyboardShortcuts)
    }
    
    
    
    // Helper to prevent overwriting user typing
    @State private var isUserTyping: Bool = false
    
    var keyboardShortcuts: some View {
        Group {
            Button(action: { viewModel.reload() }) { EmptyView() }
                .keyboardShortcut("r", modifiers: .command)
            Button(action: { viewModel.goBack() }) { EmptyView() }
                .keyboardShortcut("[", modifiers: .command)
            Button(action: { viewModel.goForward() }) { EmptyView() }
                .keyboardShortcut("]", modifiers: .command)
        }
    }
}

#Preview {
    LiquidBrowserView()
}
