import AppKit
import UMicCore

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = UMicAppDelegate()
    app.delegate = delegate
    app.run()
}
