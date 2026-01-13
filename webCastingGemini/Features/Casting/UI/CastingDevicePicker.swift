import SwiftUI

struct CastingDevicePicker: View {
    @ObservedObject var manager = CastingManager.shared
    @Environment(\.presentationMode) var presentationMode
    
    var body: some View {
        NavigationView {
            List {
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
