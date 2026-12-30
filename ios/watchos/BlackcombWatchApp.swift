import SwiftUI

@main
struct BlackcombWatchApp: App {
    var body: some Scene {
        WindowGroup {
            GlanceView(title: "Reading list", empty: "Save a page in Blackcomb on your iPhone to read it here.", tint: .teal)
        }
    }
}
