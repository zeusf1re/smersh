import AVFoundation
import SwiftUI
import UIKit

@main
struct SmershIOSApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .tint(Theme.accent)
        }
    }
}
