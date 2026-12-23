import SwiftUI

@main
struct BeltApp: App {
    @State private var store = Store()
    @State private var library = Library()

    init() { Stage.clearOldTakes() }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(store)
                .environment(library)
                .preferredColorScheme(.dark)
                .tint(.voice)
        }
    }
}
