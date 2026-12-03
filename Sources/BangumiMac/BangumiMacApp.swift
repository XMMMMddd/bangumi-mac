import SwiftUI

@main
struct BangumiMacApp: App {
    var body: some Scene {
        WindowGroup("Bangumi Mac") {
            Text("Bangumi Mac")
                .font(.title)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .defaultSize(width: 800, height: 520)
    }
}
