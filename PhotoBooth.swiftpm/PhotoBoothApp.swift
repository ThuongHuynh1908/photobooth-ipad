import SwiftUI

@main
struct PhotoBoothApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(app)
                .environmentObject(app.store)
                .environmentObject(app.camera)
                .environmentObject(app.tether)
                .environmentObject(app.gallery)
                .preferredColorScheme(.dark)
        }
    }
}
