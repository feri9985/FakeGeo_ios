import Foundation

/// Apple's Developer Disk Image, needed by iOS 17+ before location simulation works.
/// Downloaded once from the public doronz88/DeveloperDiskImage repository.
enum DiskImage {
    struct Files {
        let image: Data
        let trustCache: Data
        let manifest: Data
    }

    private static let base = "https://github.com/doronz88/DeveloperDiskImage/raw/refs/heads/main/PersonalizedImages/Xcode_iOS_DDI_Personalized/"
    private static let names = ["Image.dmg", "Image.dmg.trustcache", "BuildManifest.plist"]

    private static func folder() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let url = support.appendingPathComponent("DDI", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Blocking. Call from a background queue.
    static func load(progress: (String) -> Void) throws -> Files {
        let directory = try folder()
        for name in names {
            let destination = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: destination.path) { continue }
            progress("Downloading \(name)…")
            guard let source = URL(string: base + name) else { throw BridgeError("Bad download address.") }
            try download(source, to: destination)
        }
        return Files(image: try Data(contentsOf: directory.appendingPathComponent(names[0])),
                     trustCache: try Data(contentsOf: directory.appendingPathComponent(names[1])),
                     manifest: try Data(contentsOf: directory.appendingPathComponent(names[2])))
    }

    /// Forget the downloaded files so the next start fetches them again.
    static func delete() {
        if let directory = try? folder() { try? FileManager.default.removeItem(at: directory) }
    }

    private static func download(_ source: URL, to destination: URL) throws {
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        let task = URLSession.shared.downloadTask(with: source) { temporary, response, error in
            defer { done.signal() }
            if let error = error { failure = error; return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let temporary = temporary else {
                failure = BridgeError("Download failed (HTTP \(status)).")
                return
            }
            do {
                try FileManager.default.moveItem(at: temporary, to: destination)
            } catch {
                failure = error
            }
        }
        task.resume()
        done.wait()
        if let failure = failure { throw failure }
    }
}
