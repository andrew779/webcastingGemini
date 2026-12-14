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
        return player.externalPlayback ? "AirPlay" : "本机或 AirPlay"
    }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeading(title: "投屏", close: onCancel).padding(.horizontal, 18).padding(.top, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("播放设备").font(.headline)
                    VStack(spacing: 0) {
                        if let device = dlna.connectedDevice {
                            HStack {
                                Image(systemName: "tv.fill").foregroundStyle(LiquidTheme.mint)
                                VStack(alignment: .leading) {
                                    Text(destination).font(.headline).lineLimit(1)
                                    Text("DLNA · \(device.host)").font(.caption).foregroundStyle(LiquidTheme.muted)
                                }
                                Spacer()
                                Button(dlna.isCasting ? "停止并断开" : "断开") { dlna.disconnect() }
                                    .font(.subheadline).disabled(dlna.busy)
                            }.padding(14)
                        } else {
                            HStack(spacing: 10) {
                                RoutePickerView().frame(width: 44, height: 44).accessibilityLabel("选择 AirPlay 设备")
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("AirPlay").font(.headline)
                                    Text(player.airPlayOutput ?? "点左侧图标选择电视").lineLimit(2)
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
                                        Text("查找局域网电视").font(.caption).foregroundStyle(LiquidTheme.muted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(LiquidTheme.muted)
                                }.padding(8).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.panel()
                    HStack {
                        Text("页面视频").font(.headline)
                        Spacer()
                        if videos.featured.count < videos.count {
                            Button(showAll ? "隐藏短片" : "显示短片 (\(videos.count - videos.featured.count))") {
                                showAll.toggle()
                            }.font(.footnote)
                        }
                    }.padding(.top, 10)
                    if videos.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "film.stack").font(.largeTitle).foregroundStyle(LiquidTheme.accent)
                            Text("尚未发现视频").font(.headline)
                            Text("在网页中打开影片或点播放，检测到的视频会显示在这里。")
                                .font(.subheadline).foregroundStyle(LiquidTheme.muted).multilineTextAlignment(.center)
                            Button("返回浏览") { onCancel() }.buttonStyle(.bordered)
                        }.padding(22).frame(maxWidth: .infinity).panel()
                    }
                    ForEach(showAll ? videos : videos.featured) { video in
                        let first = video.id == videos.featured.first?.id
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: "film")
                                Text([video.quality, video.metadata?.displayResolution, video.metadata?.displayDuration]
                                    .compactMap { $0 }.joined(separator: "  ·  "))
                                    .font(.subheadline.monospacedDigit())
                            }.foregroundStyle(first ? LiquidTheme.mint : LiquidTheme.muted)
                            Text(video.title).font(.headline).lineLimit(3)
                            if let host = video.url.host {
                                Text(host).font(.caption).foregroundStyle(LiquidTheme.muted).lineLimit(1)
                            }
                            Button {
                                if dlna.isCasting || player.isCasting { replacement = video }
                                else { onCast(video) }
                            } label: {
                                Label("播放到\(destination)", systemImage: "play.fill")
                                    .font(.subheadline.bold()).lineLimit(2).frame(maxWidth: .infinity, minHeight: 44)
                                    .background(LiquidTheme.purple, in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain).disabled(dlna.busy)
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                            .panel(first ? LiquidTheme.accent.opacity(0.12) : LiquidTheme.raised)
                    }
                    DisclosureGroup(dlna.useRelay ? "播放设置 · 中转已开启" : "播放设置", isExpanded: $advanced) {
                        Toggle("通过本机中转", isOn: $dlna.useRelay).padding(.vertical, 8)
                        Text("默认由播放设备直接读取视频。直连失败时可开启中转，播放期间请保持本应用运行。下次播放生效。")
                            .font(.footnote).foregroundStyle(LiquidTheme.muted)
                    }.font(.subheadline).padding(.vertical, 8)
                }.padding(18)
            }
        }
        .sheet(isPresented: $devices) { CastingDevicePicker().preferredColorScheme(.dark) }
        .confirmationDialog("替换当前播放的视频？", isPresented: Binding(get: { replacement != nil },
            set: { if !$0 { replacement = nil } }), titleVisibility: .visible, presenting: replacement) { video in
            Button("切换影片") { onCast(video) }
            Button("取消", role: .cancel) {}
        }
    }
}
