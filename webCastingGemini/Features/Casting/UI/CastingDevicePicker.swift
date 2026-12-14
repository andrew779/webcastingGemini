import SwiftUI

struct CastingDevicePicker: View {
    @ObservedObject private var manager = CastingManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var manualError: String?
    @State private var loading = false
    @State private var advanced = false
    @State private var delayed = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            PanelHeading(title: "选择 DLNA 电视") { dismiss() }.padding(18)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("请确保电视已开机，并与本机连接到同一局域网。")
                        .font(.subheadline).foregroundStyle(LiquidTheme.muted)
                    if manager.discoveredDevices.isEmpty {
                        VStack(spacing: 12) {
                            if delayed || manager.discoveryError != nil {
                                Image(systemName: "tv.slash").font(.largeTitle)
                                Text(manager.discoveryError == nil ? "暂未发现电视" : "暂时无法搜索电视").font(.headline)
                                Text("检查本地网络权限和电视的 DLNA 设置，或使用设备描述地址连接。")
                                    .font(.footnote).foregroundStyle(LiquidTheme.muted).multilineTextAlignment(.center)
                                Button("重新搜索") {
                                    manager.stopScanning()
                                    delayed = false
                                    manager.startScanning()
                                }.buttonStyle(.bordered)
                            } else {
                                ProgressView()
                                Text("正在查找电视…")
                            }
                        }.padding(26).frame(maxWidth: .infinity).panel()
                    }
                    ForEach(manager.discoveredDevices) { device in
                        Button { manager.connect(to: device); dismiss() } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "tv").font(.title2).foregroundStyle(LiquidTheme.accent)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(String(device.name.prefix(while: { $0 != "(" }))).font(.headline)
                                    Text(device.host).font(.caption).foregroundStyle(LiquidTheme.muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(LiquidTheme.muted)
                            }.padding(16).panel()
                        }.buttonStyle(.plain).disabled(loading || manager.isCasting)
                    }
                    DisclosureGroup("手动连接", isExpanded: $advanced) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("输入电视提供的完整设备描述 URL").font(.footnote).foregroundStyle(LiquidTheme.muted)
                            TextField("http://TV-IP:port/description.xml", text: $address)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textFieldStyle(.plain).padding(12).panel()
                            if let manualError { Text(manualError).font(.footnote).foregroundStyle(.orange) }
                            Button(loading ? "正在连接…" : "连接电视", action: connect)
                                .buttonStyle(.bordered).disabled(loading || address.isEmpty)
                        }.padding(.top, 12)
                    }
                }.padding(.horizontal, 20)
            }
        }.background(LiquidTheme.surface).tint(LiquidTheme.accent)
        .onAppear { manager.startScanning() }
        .task(id: delayed) {
            guard !delayed else { return }
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled { delayed = true }
        }
        .onDisappear { task?.cancel(); manager.stopScanning() }
    }

    private func connect() {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme), url.host != nil else {
            manualError = "请输入以 http:// 或 https:// 开头的完整地址。"
            return
        }
        loading = true
        manualError = nil
        task = Task {
            defer { loading = false }
            do {
                let device = try await DLNAService.shared.describe(url)
                guard !Task.isCancelled else { return }
                manager.connect(to: device)
                dismiss()
            } catch { manualError = error.localizedDescription }
        }
    }
}
