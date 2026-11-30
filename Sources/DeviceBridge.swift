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
        idevice_pairing_file_free(try makePairing(data))
    }

    static func makeProvider(ip: String, pairing data: Data) throws -> OpaquePointer {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = lockdownPort.bigEndian
        guard inet_pton(AF_INET, ip, &address.sin_addr) == 1 else {
            throw BridgeError("\"\(ip)\" is not a valid IPv4 address.")
        }

        let pairing = try makePairing(data)
        var provider: OpaquePointer?
        let error = withUnsafePointer(to: &address) { pointer in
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

    static func isDiskImageMounted(provider: OpaquePointer) throws -> Bool {
        var mounter: OpaquePointer?
        try check(image_mounter_connect(provider, &mounter), "Opening the image mounter")
        defer { image_mounter_free(mounter) }

        var list: UnsafeMutablePointer<plist_t?>?
        var count = size_t(0)
        try check(image_mounter_copy_devices(mounter, &list, &count), "Listing mounted images")
        if let list = list { idevice_plist_array_free(list, uintptr_t(count)) }
        return count > 0
    }

    private static func uniqueChipID(provider: OpaquePointer, pairing data: Data) throws -> UInt64 {
        var lockdown: OpaquePointer?
        try check(lockdownd_connect(provider, &lockdown), "Connecting to lockdownd")
        defer { lockdownd_client_free(lockdown) }

        let pairing = try makePairing(data)
        defer { idevice_pairing_file_free(pairing) }
        try check(lockdownd_start_session(lockdown, pairing), "Starting a secure session")

        var value: plist_t?
        try check(lockdownd_get_value(lockdown, "UniqueChipID", nil, &value), "Reading the chip ID")
        guard let node = value else { throw BridgeError("The iPhone did not return its chip ID.") }
        defer { plist_free(node) }
        var chip: UInt64 = 0
        plist_get_uint_val(node, &chip)
        return chip
    }

    static func mountDiskImage(provider: OpaquePointer, pairing: Data,
                               image: Data, trustCache: Data, manifest: Data) throws {
        let chip = try uniqueChipID(provider: provider, pairing: pairing)

        var mounter: OpaquePointer?
        try check(image_mounter_connect(provider, &mounter), "Opening the image mounter")
        defer { image_mounter_free(mounter) }

        let imageBytes = [UInt8](image)
        let trustBytes = [UInt8](trustCache)
        let manifestBytes = [UInt8](manifest)
        let error = image_mounter_mount_personalized_with_callback(
            mounter, provider,
            imageBytes, size_t(imageBytes.count),
            trustBytes, size_t(trustBytes.count),
            manifestBytes, size_t(manifestBytes.count),
            nil, chip,
            { _, _, _ in }, nil)
        try check(error, "Mounting the Developer Disk Image")
    }
}

/// One live connection to the location simulation service.
/// The simulated location stays only while this connection is open.
final class LocationSession {
    private var adapter: OpaquePointer?
    private var handshake: OpaquePointer?
    private var server: OpaquePointer?
    private var simulation: OpaquePointer?

    init(provider: OpaquePointer) throws {
        // If a step throws, deinit does not run for a half-built object, so clean up here.
        do {
            try open(provider: provider)
        } catch {
            close()
            throw error
        }
    }

    private func open(provider: OpaquePointer) throws {
        var proxy: OpaquePointer?
        try check(core_device_proxy_connect(provider, &proxy), "Opening CoreDeviceProxy")

        var port: UInt16 = 0
        let portError = core_device_proxy_get_server_rsd_port(proxy, &port)
        if portError != nil { core_device_proxy_free(proxy) }
        try check(portError, "Reading the service port")

        // This call takes ownership of the proxy.
        try check(core_device_proxy_create_tcp_adapter(proxy, &adapter), "Creating the tunnel")

        var stream: OpaquePointer?
        try check(adapter_connect(adapter, port, &stream), "Connecting through the tunnel")
        // This call takes ownership of the stream.
        try check(rsd_handshake_new(stream, &handshake), "Service handshake")
        try check(remote_server_connect_rsd(adapter, handshake, &server), "Opening the developer service")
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
        if let handle = handshake { rsd_handshake_free(handle); handshake = nil }
        if let handle = adapter { adapter_free(handle); adapter = nil }
    }

    deinit { close() }
}
