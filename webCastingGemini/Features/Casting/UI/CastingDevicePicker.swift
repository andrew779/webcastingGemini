import SwiftUI

struct CastingDevicePicker: View {
    @ObservedObject private var manager = CastingManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var saved = DLNAService.shared.savedRenderer
    @State private var address = ""
    @State private var manualError: String?
    @State private var savedError: String?
    @State private var loading = false
    @State private var locating = false
    @State private var forgetting = false
    @State private var advanced = false
    @State private var delayed = false
    @State private var task: Task<Void, Never>?

    private var blocked: Bool { loading || locating || manager.isCasting }
    private var others: [CastDevice] { manager.discoveredDevices.filter { $0.id != saved?["id"] } }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeading(title: String(localized: "Choose a DLNA TV")) { dismiss() }.padding(18)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(String(localized: "Turn on your TV and connect it to the same network as this device."))
                        .font(.subheadline).foregroundStyle(LiquidTheme.muted)
                    if let name = saved?["name"] {
                        VStack(alignment: .leading, spacing: 8) {
                            Button(action: connectSaved) {
                                row(name, locating ? String(localized: "Connecting…") : String(localized: "Last connected TV"), busy: locating)
                            }.buttonStyle(.plain).disabled(blocked)
                            if let savedError { Text(savedError).font(.footnote).foregroundStyle(.orange) }
                            Button(String(localized: "Forget TV")) { forgetting = true }
                                .font(.footnote).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                    if saved == nil && others.isEmpty {
                        VStack(spacing: 12) {
                            if delayed && !manager.examining || manager.discoveryError != nil {
                                Image(systemName: "tv.slash").font(.largeTitle)
                                Text(manager.discoveryError == nil ? String(localized: "No TVs found") : String(localized: "Can’t search for TVs")).font(.headline)
                                Text(String(localized: "Check that your TV is on and on the same Wi-Fi, and that Local Network access is allowed. Some TVs can only be connected manually."))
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
                    ForEach(others) { device in
                        Button { manager.connect(to: device); dismiss() } label: { row(device.name, device.host) }
                            .buttonStyle(.plain).disabled(blocked)
                    }
                    DisclosureGroup(String(localized: "Connect manually"), isExpanded: $advanced) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(String(localized: "Enter your TV’s IP address or its full description URL.")).font(.footnote).foregroundStyle(LiquidTheme.muted)
                            TextField("192.168.1.20", text: $address)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textFieldStyle(.plain).padding(12).panel()
                            if let manualError { Text(manualError).font(.footnote).foregroundStyle(.orange) }
                            Button(loading ? String(localized: "Connecting…") : String(localized: "Connect to TV"), action: connect)
                                .buttonStyle(.bordered).disabled(blocked || address.isEmpty)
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
        .alert(String(localized: "Forget this TV?"), isPresented: $forgetting) {
            Button(String(localized: "Forget TV"), role: .destructive, action: forget)
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "To use it again, you’ll need to find it or enter its IP address."))
        }
    }

    private func row(_ name: String, _ detail: String, busy: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "tv").font(.title2).foregroundStyle(LiquidTheme.accent)
            VStack(alignment: .leading, spacing: 5) {
                Text(String(name.prefix(while: { $0 != "(" }))).font(.headline)
                Text(detail).font(.caption).foregroundStyle(LiquidTheme.muted)
            }
            Spacer()
            if busy { ProgressView() } else { Image(systemName: "chevron.right").foregroundStyle(LiquidTheme.muted) }
        }.padding(16).panel().contentShape(Rectangle())
    }

    private func forget() {
        task?.cancel()
        manager.stopScanning()
        DLNAService.shared.forgetRenderer()
        saved = nil
        savedError = nil
        address = ""
        delayed = false
        manager.startScanning()
    }

    private func connectSaved() {
        locating = true
        savedError = nil
        task = Task {
            defer { locating = false }
            do {
                let device: CastDevice
                if let found = manager.discoveredDevices.first(where: { $0.id == saved?["id"] }) { device = found }
                else { device = try await DLNAService.shared.locateSaved() }
                guard !Task.isCancelled else { return }
                manager.connect(to: device)
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                savedError = String(localized: "Can’t reach this TV. Check that it’s on and on the same network, and that Local Network access is allowed. If its IP address changed, connect manually.")
            }
        }
    }

    private func connect() {
        guard let url = DLNAService.address(address) else {
            manualError = String(localized: "Enter an IP address such as 192.168.1.20, or a full URL.")
            return
        }
        loading = true
        manualError = nil
        // Leave the app's limited number of connections to this one TV.
        manager.stopScanning()
        task = Task {
            defer { loading = false }
            do {
                let device = try await DLNAService.shared.locate(url)
                guard !Task.isCancelled else { return }
                manager.connect(to: device)
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                manualError = error.localizedDescription
                manager.startScanning()
            }
        }
    }
}
