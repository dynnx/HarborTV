import SwiftUI

@main
struct HarborTVApp: App {
    init() {
        AppWiring.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
