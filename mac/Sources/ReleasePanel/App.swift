import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let client = Client()
    let ctrl = PanelController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        ctrl.show(RootView(client: client, ctrl: ctrl))
        client.onNewActiveTask = { [weak self] in
            self?.ctrl.expand()
            NSSound(named: "Glass")?.play()
        }
        client.onImagesReady = { [weak self] lines in self?.ctrl.say(lines) }
        client.start()
    }
}

@main
enum ReleasePanelMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // no Dock icon, no menu bar
        app.run()
        _ = delegate
    }
}
