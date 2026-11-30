import SwiftUI

@main
struct FakeGeoApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            MapScreen()
                .environmentObject(model)
                .onAppear { model.askPermissions() }
        }
    }
}
