import Foundation

final class AppLog: ObservableObject {
    static let shared = AppLog()
    @Published private(set) var lines: [String] = []

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    func add(_ message: String) {
        DispatchQueue.main.async {
            self.lines.append("\(self.formatter.string(from: Date()))  \(message)")
            if self.lines.count > 200 { self.lines.removeFirst(self.lines.count - 200) }
        }
    }

    var text: String { lines.joined(separator: "\n") }
}
