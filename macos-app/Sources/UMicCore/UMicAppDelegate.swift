import AppKit
import SwiftUI

@MainActor
public final class UMicAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var coordinator: VoiceCoordinator!
    private var hudController: FloatingHUDController!

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        coordinator = VoiceCoordinator()
        hudController = FloatingHUDController(coordinator: coordinator)

        let hosting = NSHostingController(
            rootView: MenuBarView(coordinator: coordinator)
        )
        hosting.sizingOptions = .preferredContentSize

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 396, height: 520)
        popover.contentViewController = hosting
        self.popover = popover

        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem = statusItem
        updateStatusIcon(isRecording: false, isProcessing: false)

        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        coordinator.onStatusIconChange = { [weak self] recording, processing in
            self?.updateStatusIcon(isRecording: recording, isProcessing: processing)
        }

        coordinator.start()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        coordinator?.shutdown()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            coordinator.refreshPermissions()
            coordinator.refreshAudioDevices()
            coordinator.refreshModelInventory()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func updateStatusIcon(isRecording: Bool, isProcessing: Bool) {
        guard let button = statusItem.button else { return }
        let icon: MenuBarIcon
        if isRecording {
            icon = .recording
        } else if isProcessing {
            icon = .processing
        } else {
            icon = .idle
        }
        button.image = icon.makeImage()
        button.contentTintColor = isRecording ? .systemRed : nil
        button.toolTip = icon.accessibilityLabel
        button.setAccessibilityLabel(icon.accessibilityLabel)
    }
}
