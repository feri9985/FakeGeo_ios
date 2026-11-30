import Foundation
import Network

struct BridgeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Turns a library error into a Swift error (and frees it).
private func check(_ error: UnsafeMutablePointer<IdeviceFfiError>?, _ step: String) throws {
    guard let error = error else { return }
    var detail = "unknown error"
    if let text = error.pointee.message { detail = String(cString: text) }
    let code = error.pointee.code
    idevice_error_free(error)
    throw BridgeError("\(step) failed [\(code)]: \(detail)")
}

/// Talks to this iPhone's own developer services through the LocalDevVPN loopback address.
/// All calls block, so use them from one background queue only.
enum DeviceBridge {
    static let lockdownPort: UInt16 = 62078
    static let remotePairingPort: UInt16 = 49152

    /// Fails fast with a readable message when the VPN is off.
    static func checkReachable(ip: String, timeout: TimeInterval = 5) throws {
        guard let port = NWEndpoint.Port(rawValue: lockdownPort) else { return }
        let connection = NWConnection(host: NWEndpoint.Host(ip), port: port, using: .tcp)
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var ready = false
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                lock.lock(); ready = true; lock.unlock()
                done.signal()
            case .failed:
                done.signal()
            default:
                break
            }
        }
        connection.start(queue: DispatchQueue.global(qos: .userInitiated))
        _ = done.wait(timeout: .now() + timeout)
        lock.lock(); let ok = ready; lock.unlock()
        connection.stateUpdateHandler = nil
        connection.cancel()
        if !ok {
            throw BridgeError("Cannot reach \(ip). Turn on Wi-Fi and LocalDevVPN, and allow Local Network access for FakeGeo.")
        }
    }

    static func makePairing(_ data: Data) throws -> OpaquePointer {
        var pairing: OpaquePointer?
        let bytes = [UInt8](data)
        try check(idevice_pairing_file_from_bytes(bytes, uintptr_t(bytes.count), &pairing), "Reading the pairing file")
        guard let result = pairing else { throw BridgeError("The pairing file could not be read.") }
        return result
    }

    static func validatePairing(_ data: Data) throws {
        if let remote = try? makeRemotePairing(data) {
            rp_pairing_file_free(remote)
            return
        }
        idevice_pairing_file_free(try makePairing(data))
    }

    private static func makeRemotePairing(_ data: Data) throws -> OpaquePointer {
        var pairing: OpaquePointer?
        let bytes = [UInt8](data)
        try check(rp_pairing_file_from_bytes(bytes, uintptr_t(bytes.count), &pairing), "Reading the remote pairing keys")
        guard let result = pairing else { throw BridgeError("The pairing file has no remote pairing keys.") }
        return result
    }

    private static func address(ip: String, port: UInt16) throws -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &address.sin_addr) == 1 else {
            throw BridgeError("\"\(ip)\" is not a valid IPv4 address.")
        }
        return address
    }

    // MARK: Tunnel

    /// Opens the developer tunnel. Tries remote pairing first (iOS 17.4+),
    /// then the older lockdown route, and reports both errors if neither works.
    static func openTunnel(ip: String, pairing data: Data) throws -> Tunnel {
        let remoteFailure: String
        do {
            let tunnel = try openRemoteTunnel(ip: ip, pairing: data)
            AppLog.shared.add("Tunnel open (remote pairing).")
            return tunnel
        } catch {
            remoteFailure = error.localizedDescription
            AppLog.shared.add("Remote pairing: \(remoteFailure)")
        }
        do {
            let tunnel = try openLockdownTunnel(ip: ip, pairing: data)
            AppLog.shared.add("Tunnel open (lockdown).")
            return tunnel
        } catch {
            AppLog.shared.add("Lockdown: \(error.localizedDescription)")
            throw BridgeError("No tunnel. Remote pairing: \(remoteFailure) | Lockdown: \(error.localizedDescription)")
        }
    }

    private static func openRemoteTunnel(ip: String, pairing data: Data) throws -> Tunnel {
        var target = try address(ip: ip, port: remotePairingPort)
        let pairing = try makeRemotePairing(data)
        defer { rp_pairing_file_free(pairing) }

        var adapter: OpaquePointer?
        var handshake: OpaquePointer?
        let error = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                tunnel_create_rppairing(generic, socklen_t(MemoryLayout<sockaddr_in>.size), "FakeGeo",
                                        pairing, nil, nil, &adapter, &handshake)
            }
        }
        let tunnel = Tunnel(adapter: adapter, handshake: handshake)
        try check(error, "Opening the tunnel")
        return tunnel
    }

    private static func openLockdownTunnel(ip: String, pairing data: Data) throws -> Tunnel {
        let provider = try makeProvider(ip: ip, pairing: data)
        defer { idevice_provider_free(provider) }

        var proxy: OpaquePointer?
        try check(core_device_proxy_connect(provider, &proxy), "Opening CoreDeviceProxy")

        var port: UInt16 = 0
        let portError = core_device_proxy_get_server_rsd_port(proxy, &port)
        if portError != nil { core_device_proxy_free(proxy) }
        try check(portError, "Reading the service port")

        // This call takes ownership of the proxy.
        let tunnel = Tunnel(adapter: nil, handshake: nil)
        try check(core_device_proxy_create_tcp_adapter(proxy, &tunnel.adapter), "Creating the tunnel")

        var stream: OpaquePointer?
        try check(adapter_connect(tunnel.adapter, port, &stream), "Connecting through the tunnel")
        // This call takes ownership of the stream.
        try check(rsd_handshake_new(stream, &tunnel.handshake), "Service handshake")
        return tunnel
    }

    static func makeProvider(ip: String, pairing data: Data) throws -> OpaquePointer {
        var target = try address(ip: ip, port: lockdownPort)

        let pairing = try makePairing(data)
        var provider: OpaquePointer?
        let error = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                idevice_tcp_provider_new(generic, pairing, "FakeGeo", &provider)
            }
        }
        // The provider takes ownership of the pairing file only when it succeeds.
        if error != nil { idevice_pairing_file_free(pairing) }
        try check(error, "Creating the connection")
        guard let result = provider else { throw BridgeError("Creating the connection failed.") }
        return result
    }

    // MARK: Developer Disk Image

    static func isDiskImageMounted(_ tunnel: Tunnel) throws -> Bool {
        var mounter: OpaquePointer?
        try check(image_mounter_connect_rsd(tunnel.adapter, tunnel.handshake, &mounter), "Opening the image mounter")
        defer { image_mounter_free(mounter) }

        var list: UnsafeMutablePointer<plist_t?>?
        var count = size_t(0)
        try check(image_mounter_copy_devices(mounter, &list, &count), "Listing mounted images")
        if let list = list { idevice_plist_array_free(list, uintptr_t(count)) }
        return count > 0
    }

    private static func uniqueChipID(_ tunnel: Tunnel) throws -> UInt64 {
        var lockdown: OpaquePointer?
        try check(lockdownd_connect_rsd(tunnel.adapter, tunnel.handshake, &lockdown), "Connecting to lockdownd")
        defer { lockdownd_client_free(lockdown) }

        var value: plist_t?
        try check(lockdownd_get_value(lockdown, "UniqueChipID", nil, &value), "Reading the chip ID")
        guard let node = value else { throw BridgeError("The iPhone did not return its chip ID.") }
        defer { plist_free(node) }
        var chip: UInt64 = 0
        plist_get_uint_val(node, &chip)
        return chip
    }

    static func mountDiskImage(_ tunnel: Tunnel, image: Data, trustCache: Data, manifest: Data) throws {
        let chip = try uniqueChipID(tunnel)

        var mounter: OpaquePointer?
        try check(image_mounter_connect_rsd(tunnel.adapter, tunnel.handshake, &mounter), "Opening the image mounter")
        defer { image_mounter_free(mounter) }

        let imageBytes = [UInt8](image)
        let trustBytes = [UInt8](trustCache)
        let manifestBytes = [UInt8](manifest)
        let error = image_mounter_mount_personalized_with_callback_rsd(
            mounter, tunnel.adapter, tunnel.handshake,
            imageBytes, size_t(imageBytes.count),
            trustBytes, size_t(trustBytes.count),
            manifestBytes, size_t(manifestBytes.count),
            nil, chip,
            { _, _, _ in }, nil)
        try check(error, "Mounting the Developer Disk Image")
    }
}

/// The developer tunnel to this iPhone and the list of services behind it.
final class Tunnel {
    fileprivate(set) var adapter: OpaquePointer?
    fileprivate(set) var handshake: OpaquePointer?

    fileprivate init(adapter: OpaquePointer?, handshake: OpaquePointer?) {
        self.adapter = adapter
        self.handshake = handshake
    }

    func close() {
        if let handle = handshake { rsd_handshake_free(handle); handshake = nil }
        if let handle = adapter { adapter_free(handle); adapter = nil }
    }

    deinit { close() }
}

/// One live connection to the location simulation service.
/// The simulated location stays only while this connection is open.
final class LocationSession {
    private let tunnel: Tunnel
    private var server: OpaquePointer?
    private var simulation: OpaquePointer?

    init(tunnel: Tunnel) throws {
        self.tunnel = tunnel
        // If a step throws after this point, deinit still runs and cleans up.
        try check(remote_server_connect_rsd(tunnel.adapter, tunnel.handshake, &server), "Opening the developer service")
        try check(location_simulation_new(server, &simulation), "Opening location simulation")
    }

    func set(latitude: Double, longitude: Double) throws {
        try check(location_simulation_set(simulation, latitude, longitude), "Setting the location")
    }

    func clear() throws {
        try check(location_simulation_clear(simulation), "Clearing the location")
    }

    func close() {
        if let handle = simulation { location_simulation_free(handle); simulation = nil }
        if let handle = server { remote_server_free(handle); server = nil }
        tunnel.close()
    }

    deinit { close() }
}
