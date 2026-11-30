import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var log = AppLog.shared
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Pairing file") {
                    Label(model.hasPairing ? "Saved" : "Not imported",
                          systemImage: model.hasPairing ? "checkmark.circle.fill" : "exclamationmark.circle")
                    Button("Import pairing file…") { importing = true }
                }
                Section("Connection") {
                    TextField("Device IP", text: $model.deviceIP)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    Button("Reset to \(AppModel.defaultIP)") { model.deviceIP = AppModel.defaultIP }
                    Button("Test connection") { model.testConnection() }
                    if let result = model.testResult {
                        Text(result).font(.footnote).textSelection(.enabled)
                    }
                    Button("Download the disk image again", role: .destructive) {
                        DiskImage.delete()
                        model.testResult = "Disk image files removed."
                    }
                    .disabled(model.isWorking)
                }
                Section("Log") {
                    Button("Copy log") { UIPasteboard.general.string = log.text }
                    Text(log.text.isEmpty ? "Nothing yet" : log.text)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
                if case .success(let url) = result { model.importPairing(from: url) }
            }
        }
    }
}
