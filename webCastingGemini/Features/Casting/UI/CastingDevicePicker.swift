import SwiftUI

struct CastingDevicePicker: View {
    @ObservedObject private var manager = CastingManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var saved = DLNAService.shared.savedRenderer
    @State private var address = ""
    @State private var manualError: String?
    @State private var loading = false
    @State private var advanced = false
    @State private var delayed = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            PanelHeading(title: String(localized: "Choose a DLNA TV")) { dismiss() }.padding(18)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(String(localized: "Turn on your TV and connect it to the same network as this device."))
                        .font(.subheadline).foregroundStyle(LiquidTheme.muted)
                    if let name = saved?["name"] {
                        HStack {
                            Label(name, systemImage: "clock.arrow.circlepath").lineLimit(1)
                            Spacer()
                            Button(String(localized: "Forget TV")) {
                                manager.stopScanning()
                                DLNAService.shared.forgetRenderer()
                                saved = nil
                                address = ""
                                manager.startScanning()
                            }
                        }.font(.footnote)
                    }
                    if manager.discoveredDevices.isEmpty {
                        VStack(spacing: 12) {
                            if delayed || (saved == nil && manager.discoveryError != nil) {
                                Image(systemName: "tv.slash").font(.largeTitle)
                                Text(manager.discoveryError == nil ? String(localized: "No TVs found") : String(localized: "Can’t search for TVs")).font(.headline)
                                Text(String(localized: "Automatic search may be unavailable. Connect manually once to save this TV. Check Local Network access if it does not appear next time."))
                                    .font(.footnote).foregroundStyle(LiquidTheme.muted).multilineTextAlignment(.center)
                                Button(String(localized: "Search again")) {
                                    manager.stopScanning()
                                    delayed = false
                                    manager.startScanning()
                                }.buttonStyle(.bordered)
                            } else {
                                ProgressView()
                                Text(String(localized: "Searching for TVs…"))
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
                    DisclosureGroup(String(localized: "Connect manually"), isExpanded: $advanced) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(String(localized: "Enter the full device description URL from your TV.")).font(.footnote).foregroundStyle(LiquidTheme.muted)
                            TextField("http://TV-IP:port/description.xml", text: $address)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textFieldStyle(.plain).padding(12).panel()
                            if let manualError { Text(manualError).font(.footnote).foregroundStyle(.orange) }
                            Button(loading ? String(localized: "Connecting…") : String(localized: "Connect to TV"), action: connect)
                                .buttonStyle(.bordered).disabled(loading || address.isEmpty)
                        }.padding(.top, 12)
                    }
                }.padding(.horizontal, 20)
            }
        }.background(LiquidTheme.surface).tint(LiquidTheme.accent)
        .onAppear { address = saved?["url"] ?? ""; manager.startScanning() }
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
            manualError = String(localized: "Enter the full URL starting with http:// or https://.")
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
