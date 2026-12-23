import SwiftUI

@main
struct HALApp: App {
    private let installationContext = HALInstallationContext.live()

    init() {
        // Before anything saves Settings.json, where these words used to live.
        AddedWords.adoptWeights()
    }

    var body: some Scene {
        let isInstalled = installationContext.requirement == .none
        Window("HAL", id: "main") {
            Group {
                if isInstalled {
                    ControlCenterView()
                } else {
                    HALInstallationView(context: installationContext)
                }
            }
            .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: isInstalled ? 960 : 560, height: isInstalled ? 680 : 480)
        .windowResizability(.contentMinSize)
    }
}
