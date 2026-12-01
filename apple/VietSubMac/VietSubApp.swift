import SwiftUI
import VietSubKit

@main
struct VietSubApp: App {
    @State private var model = AppModel()

    init() {
        // In ra stdout để script/CI kiểm tra lib đã link đúng mà không cần nhìn UI.
        print("chiaki RP \(Versions.chiakiPS5) · vietsub-core \(Versions.core)")
    }

    var body: some Scene {
        WindowGroup("VietSub") {
            HostListView()
                .environment(model)
                .task { model.startDiscovery() }
        }
        .defaultSize(width: 520, height: 380)

        WindowGroup("Remote Play", id: "stream", for: StreamSource.self) { $source in
            if let source {
                StreamView(source: source).environment(model)
            }
        }
        .defaultSize(width: 1280, height: 720)

        Settings { SubtitleSettingsView(bundledProfile: AppModel.bundledProfile) }
    }
}
