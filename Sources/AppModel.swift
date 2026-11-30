import CoreLocation
import Foundation

final class AppModel: ObservableObject {
    enum Status: Equatable {
        case idle
        case working(String)
        case active
        case failed(String)
    }

    // Published state: change it on the main thread only.
    @Published var status: Status = .idle
    @Published var target: CLLocationCoordinate2D?
    @Published var hasPairing = false
    @Published var testResult: String?
    @Published var deviceIP: String {
        didSet { UserDefaults.standard.set(deviceIP, forKey: "deviceIP") }
    }

    var isWorking: Bool {
        if case .working = status { return true }
        return false
    }

    private let queue = DispatchQueue(label: "fakegeo.device")
    private let keepAlive = KeepAlive()
    // Used on `queue` only.
    private var session: LocationSession?
    private var wanted: CLLocationCoordinate2D?
    private var timer: DispatchSourceTimer?

    static let defaultIP = "10.7.0.1"

    init() {
        deviceIP = UserDefaults.standard.string(forKey: "deviceIP") ?? Self.defaultIP
        hasPairing = FileManager.default.fileExists(atPath: Self.pairingURL.path)
    }

    func askPermissions() { keepAlive.requestPermission() }

    // MARK: Pairing file

    private static var pairingURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pairingFile.plist")
    }

    func importPairing(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            try DeviceBridge.validatePairing(data)
            try data.write(to: Self.pairingURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            hasPairing = true
            testResult = "Pairing file saved."
            AppLog.shared.add("Pairing file imported.")
        } catch {
            testResult = error.localizedDescription
            AppLog.shared.add("Import failed: \(error.localizedDescription)")
        }
    }

    // MARK: Actions

    func teleport(to coordinate: CLLocationCoordinate2D) {
        target = coordinate
        status = .working("Connecting…")
        keepAlive.start()
        let ip = deviceIP.trimmingCharacters(in: .whitespaces)
        queue.async {
            self.wanted = coordinate
            // Keep resending only after a first success; a failed start waits for the user.
            if self.apply(ip: ip) {
                self.startTimer(ip: ip)
            } else {
                self.timer?.cancel()
                self.timer = nil
                self.wanted = nil
                DispatchQueue.main.async { self.keepAlive.stop() }
            }
        }
    }

    func stop() {
        status = .working("Stopping…")
        let ip = deviceIP.trimmingCharacters(in: .whitespaces)
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.wanted = nil
            do {
                if self.session == nil { self.session = try self.openSession(ip: ip) }
                try self.session?.clear()
                AppLog.shared.add("Stopped. Real location restored.")
                self.publish(.idle)
            } catch {
                AppLog.shared.add("Stop: \(error.localizedDescription)")
                self.publish(.failed("Could not confirm the stop. Restart the iPhone if the location stays fake. \(error.localizedDescription)"))
            }
            self.session?.close()
            self.session = nil
            DispatchQueue.main.async { self.keepAlive.stop() }
        }
    }

    func testConnection() {
        testResult = "Testing…"
        let ip = deviceIP.trimmingCharacters(in: .whitespaces)
        queue.async {
            let message: String
            do {
                let data = try self.pairingData()
                try DeviceBridge.checkReachable(ip: ip)
                let tunnel = try DeviceBridge.openTunnel(ip: ip, pairing: data)
                defer { tunnel.close() }
                let mounted = try DeviceBridge.isDiskImageMounted(tunnel)
                message = "Connected. Developer Disk Image: \(mounted ? "mounted" : "not mounted yet (done on first Teleport)")."
            } catch {
                message = error.localizedDescription
            }
            AppLog.shared.add(message)
            DispatchQueue.main.async { self.testResult = message }
        }
    }

    // MARK: Device work (on `queue`)

    private func publish(_ newStatus: Status) {
        DispatchQueue.main.async { self.status = newStatus }
    }

    private func pairingData() throws -> Data {
        guard let data = try? Data(contentsOf: Self.pairingURL) else {
            throw BridgeError("Import your pairing file first (gear button).")
        }
        return data
    }

    private func openSession(ip: String) throws -> LocationSession {
        let data = try pairingData()
        try DeviceBridge.checkReachable(ip: ip)
        publish(.working("Opening the tunnel…"))
        var tunnel = try DeviceBridge.openTunnel(ip: ip, pairing: data)

        if try !DeviceBridge.isDiskImageMounted(tunnel) {
            publish(.working("Preparing the Developer Disk Image…"))
            let files = try DiskImage.load { text in
                AppLog.shared.add(text)
                self.publish(.working(text))
            }
            publish(.working("Mounting the Developer Disk Image…"))
            try DeviceBridge.mountDiskImage(tunnel, image: files.image,
                                            trustCache: files.trustCache, manifest: files.manifest)
            AppLog.shared.add("Developer Disk Image mounted.")
            // The new developer services appear only in a fresh tunnel.
            tunnel.close()
            tunnel = try DeviceBridge.openTunnel(ip: ip, pairing: data)
        }
        publish(.working("Opening location service…"))
        return try LocationSession(tunnel: tunnel)
    }

    /// Sends the wanted location; reconnects once if the old connection has died.
    @discardableResult
    private func apply(ip: String) -> Bool {
        guard let coordinate = wanted else { return false }
        var lastError: Error?
        for _ in 0..<2 {
            do {
                let isNew = session == nil
                if isNew { session = try openSession(ip: ip) }
                try session?.set(latitude: coordinate.latitude, longitude: coordinate.longitude)
                if isNew { AppLog.shared.add("Location set.") }
                publish(.active)
                return true
            } catch {
                lastError = error
                session?.close()
                session = nil
            }
        }
        let text = lastError?.localizedDescription ?? "Unknown error"
        AppLog.shared.add(text)
        publish(.failed(text))
        return false
    }

    private func startTimer(ip: String) {
        timer?.cancel()
        let newTimer = DispatchSource.makeTimerSource(queue: queue)
        newTimer.schedule(deadline: .now() + 4, repeating: 4)
        newTimer.setEventHandler { [weak self] in self?.apply(ip: ip) }
        newTimer.resume()
        timer = newTimer
    }
}
