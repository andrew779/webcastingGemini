import SwiftUI

struct CastingDevicePicker: View {
    @ObservedObject var manager = CastingManager.shared
    @Environment(\.presentationMode) var presentationMode
    
    @State private var address = ""
    @State private var manualError: String?
    @State private var loading = false
    var body: some View {
        NavigationView {
            List {
                Section("DLNA") {
                    if manager.connectedDevice != nil {
                        Button("Disconnect and use AirPlay / local player") {
                            manager.disconnect()
                            presentationMode.wrappedValue.dismiss()
                        }
                    }
                    if let error = manager.discoveryError { Text(error).font(.caption) }
                    if !manager.isCasting {
                        TextField("http://TV-IP:port/description.xml", text: $address)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Connect via device description URL") {
                            guard let url = URL(string: address) else { return }
                            loading = true
                            Task {
                                defer { loading = false }
                                do {
                                    let device = try await DLNAService.shared.describe(url)
                                    guard presentationMode.wrappedValue.isPresented else { return }
                                    manager.connect(to: device)
                                    presentationMode.wrappedValue.dismiss()
                                } catch { manualError = error.localizedDescription }
                            }
                        }.disabled(address.isEmpty || loading)
                        if let manualError { Text(manualError).font(.caption) }
                    }
                }
                if manager.discoveredDevices.isEmpty {
                    VStack(alignment: .center, spacing: 12) {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text("Searching for TVs...")
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .listRowBackground(Color.clear)
                    .padding(.vertical, 20)
                }
                
                ForEach(manager.discoveredDevices) { device in
                    Button(action: {
                        manager.connect(to: device)
                        presentationMode.wrappedValue.dismiss()
                    }) {
                        HStack {
                            Image(systemName: getIconName(for: device))
                                .font(.title3)
                                .foregroundColor(.blue)
                                .frame(width: 30)
                            
                            VStack(alignment: .leading, spacing: 4) {
                                Text(device.name)
                                    .font(.headline)
                                Text(device.modelName)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            
                            Spacer()
                            
                            if manager.connectedDevice?.id == device.id {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .disabled(manager.isCasting || loading)
                    .foregroundColor(.primary)
                }
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(.white.opacity(0.3))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LiquidTheme.Colors.backgroundGradient.ignoresSafeArea())
            .navigationTitle("Cast to Device")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(trailing: Button("Done") {
                manager.stopScanning()
                presentationMode.wrappedValue.dismiss()
            })
            .onDisappear { manager.stopScanning() }
            .onAppear {
                manager.startScanning()
            }
        }
    }
    
    func getIconName(for device: CastDevice) -> String {
        switch device.type {
        case .chromecast: return "tv.circle.fill" // system image for TV
        case .dlna: return "tv"
        case .airplay: return "airplayvideo"
        }
    }
}
