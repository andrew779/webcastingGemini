import SwiftUI

struct VideoDetectionSheet: View {
    @ObservedObject private var dlna = CastingManager.shared
    @ObservedObject private var player = CastManager.shared
    let videos: [DetectedVideo]
    let onCast: (DetectedVideo) -> Void
    let onCancel: () -> Void
    @State private var devices = false
    @State private var showAll = false
    @State private var advanced = false
    @State private var replacement: DetectedVideo?

    private var destination: String {
        if let name = dlna.connectedDevice?.name { return String(name.prefix(while: { $0 != "(" })) }
        if let name = player.airPlayOutput { return name }
        return player.externalPlayback ? "AirPlay" : String(localized: "this device or AirPlay")
    }

    var body: some View {
        let featured = videos.featured
        let extra = videos.count - featured.count
        VStack(spacing: 0) {
            PanelHeading(title: String(localized: "Cast"), close: onCancel).padding(.horizontal, 18).padding(.top, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(String(localized: "Play on")).font(.headline)
                    VStack(spacing: 0) {
                        if let device = dlna.connectedDevice {
                            HStack {
                                Image(systemName: "tv.fill").foregroundStyle(LiquidTheme.mint)
                                VStack(alignment: .leading) {
                                    Text(destination).font(.headline).lineLimit(1)
                                    Text("DLNA · \(device.host)").font(.caption).foregroundStyle(LiquidTheme.muted)
                                }
                                Spacer()
                                Button(dlna.isCasting ? String(localized: "Stop and disconnect") : String(localized: "Disconnect")) { dlna.disconnect() }
                                    .font(.subheadline).disabled(dlna.busy)
                            }.padding(14)
                        } else {
                            HStack(spacing: 10) {
                                RoutePickerView().frame(width: 44, height: 44).accessibilityLabel(String(localized: "Choose an AirPlay device"))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("AirPlay").font(.headline)
                                    Text(player.airPlayOutput ?? String(localized: "Tap the icon to choose a TV")).lineLimit(2)
                                        .font(.caption).foregroundStyle(LiquidTheme.muted)
                                }
                                Spacer()
                            }.padding(8)
                            Divider()
                            Button { devices = true } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "tv").frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("DLNA").font(.headline)
                                        Text(String(localized: "Find a TV on your network")).font(.caption).foregroundStyle(LiquidTheme.muted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(LiquidTheme.muted)
                                }.padding(8).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.panel()
                    HStack {
                        Text(String(localized: "Videos on this page")).font(.headline)
                        Spacer()
                        if extra > 0 {
                            Button(showAll ? String(localized: "Hide others") : String(localized: "Other sources (\(extra))")) {
                                showAll.toggle()
                            }.font(.footnote)
                        }
                    }.padding(.top, 10)
                    if videos.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "film.stack").font(.largeTitle).foregroundStyle(LiquidTheme.accent)
                            Text(String(localized: "No videos found yet")).font(.headline)
                            Text(String(localized: "Open a video on the page or press play. Detected videos will appear here."))
                                .font(.subheadline).foregroundStyle(LiquidTheme.muted).multilineTextAlignment(.center)
                            Button(String(localized: "Back to browser")) { onCancel() }.buttonStyle(.bordered)
                        }.padding(22).frame(maxWidth: .infinity).panel()
                    }
                    if !videos.isEmpty && featured.isEmpty && !showAll {
                        Text(String(localized: "Only clips or possible ads found. Start the episode on the page or check Other sources."))
                            .font(.subheadline).foregroundStyle(LiquidTheme.muted)
                    }
                    ForEach(showAll ? videos : featured) { video in
                        let first = video.id == featured.first?.id
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: "film")
                                Text([video.quality, video.metadata?.displayResolution, video.timeLabel]
                                    .compactMap { $0 }.joined(separator: "  ·  "))
                                    .font(.subheadline.monospacedDigit())
                            }.foregroundStyle(first ? LiquidTheme.mint : LiquidTheme.muted)
                            HStack {
                                if !video.episode.isEmpty && !video.likelyAd {
                                    Text(video.episode).font(.headline).foregroundStyle(LiquidTheme.mint)
                                }
                                Text(video.sourceLabel).font(.caption).foregroundStyle(LiquidTheme.muted)
                            }
                            Text(video.title).font(.headline).lineLimit(3)
                            if let host = video.url.host {
                                Text(AppPages.isSampleMedia(video.url) ? String(localized: "Sample source") : host).font(.caption).foregroundStyle(LiquidTheme.muted).lineLimit(1)
                            }
                            Button {
                                if dlna.isCasting || player.isCasting { replacement = video }
                                else { onCast(video) }
                            } label: {
                                Label(String(localized: "Play on \(destination)"), systemImage: "play.fill")
                                    .font(.subheadline.bold()).lineLimit(2).frame(maxWidth: .infinity, minHeight: 44)
                                    .background(LiquidTheme.purple, in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain).disabled(dlna.busy)
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                            .panel(first ? LiquidTheme.accent.opacity(0.12) : LiquidTheme.raised)
                    }
                    DisclosureGroup(dlna.useRelay ? String(localized: "Playback settings · Relay on") : String(localized: "Playback settings"), isExpanded: $advanced) {
                        Toggle(String(localized: "Relay through this device"), isOn: $dlna.useRelay).padding(.vertical, 8)
                        Text(String(localized: "Playback devices normally load videos directly. If that fails, enable relay and keep this app open. Changes apply to the next video."))
                            .font(.footnote).foregroundStyle(LiquidTheme.muted)
                    }.font(.subheadline).padding(.vertical, 8)
                }.padding(18)
            }
        }
        .onChange(of: videos.map(\.id)) { _, ids in
            if let replacement, !ids.contains(replacement.id) { self.replacement = nil }
        }
        .sheet(isPresented: $devices) { CastingDevicePicker().preferredColorScheme(.dark) }
        .confirmationDialog(String(localized: "Replace the current video?"), isPresented: Binding(get: { replacement != nil },
            set: { if !$0 { replacement = nil } }), titleVisibility: .visible, presenting: replacement) { video in
            Button(String(localized: "Switch video")) { onCast(video) }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
    }
}
