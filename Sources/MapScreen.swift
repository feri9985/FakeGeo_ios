import MapKit
import SwiftUI

struct MapScreen: View {
    @EnvironmentObject private var model: AppModel
    @State private var pin: CLLocationCoordinate2D?
    @State private var camera: MapCameraPosition = .region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 25.2048, longitude: 55.2708),
        span: MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)))
    @State private var showSettings = false

    var body: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let pin = pin {
                    Marker("Pin", coordinate: pin).tint(.red)
                }
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
            }
            .onTapGesture { point in
                if let coordinate = proxy.convert(point, from: .local) { pin = coordinate }
            }
        }
        .safeAreaInset(edge: .top) { topBar }
        .safeAreaInset(edge: .bottom) { bottomCard }
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(model)
        }
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(statusText)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(statusColor)
                .lineLimit(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill")
                    .font(.title3)
                    .padding(11)
                    .background(.regularMaterial, in: Circle())
            }
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal)
    }

    private var bottomCard: some View {
        VStack(spacing: 10) {
            if let pin = pin {
                Text(String(format: "%.6f , %.6f", pin.latitude, pin.longitude))
                    .font(.callout.monospacedDigit())
                    .textSelection(.enabled)
            } else {
                Text("Tap the map to place a pin").font(.callout)
            }
            HStack(spacing: 10) {
                Button {
                    if let pin = pin { model.teleport(to: pin) }
                } label: {
                    Text("Teleport").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(pin == nil || model.isWorking)

                Button(role: .destructive) { model.stop() } label: {
                    Text("Stop").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal)
        .padding(.bottom, 24)
    }

    private var statusText: String {
        switch model.status {
        case .idle:
            return model.hasPairing ? "Real location" : "Import your pairing file (gear button)"
        case .working(let text):
            return text
        case .active:
            guard let target = model.target else { return "Fake location active" }
            return String(format: "Fake location active: %.5f , %.5f", target.latitude, target.longitude)
        case .failed(let text):
            return text
        }
    }

    private var statusColor: Color {
        switch model.status {
        case .idle: return .primary
        case .working: return .orange
        case .active: return .green
        case .failed: return .red
        }
    }
}
