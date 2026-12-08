import AppKit
import ApplicationServices
import Carbon
import Foundation

public final class PasteService {
    private struct ClipboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]
    }

    public init() {}

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    public static func openAccessibilitySettings() {
        openSystemSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    public static func openMicrophoneSettings() {
        openSystemSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    private static func openSystemSettingsPane(_ urlString: String) {
        if let url = URL(string: urlString),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil
        {
            NSWorkspace.shared.open(url)
            return
        }
        let settingsAppURL = URL(fileURLWithPath: "/System/Applications/System Settings.app")
        if FileManager.default.fileExists(atPath: settingsAppURL.path) {
            NSWorkspace.shared.open(settingsAppURL)
        }
    }

    public func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// Writes `text` to the pasteboard, simulates Cmd+V into the active app if Accessibility
    /// is granted, and optionally restores the user's previous clipboard contents afterward.
    /// Returns `true` if a synthetic Cmd+V paste was dispatched, `false` if only copied.
    public func deliverText(
        _ text: String,
        autoPaste: Bool,
        restoreClipboard: Bool
    ) -> Bool {
        guard autoPaste, Self.isAccessibilityTrusted(prompt: false) else {
            copyToClipboard(text)
            return false
        }

        let pb = NSPasteboard.general
        let snapshot = restoreClipboard ? captureSnapshot(from: pb) : nil

        pb.clearContents()
        pb.setString(text, forType: .string)
        let changeCountAfterWrite = pb.changeCount

        // Give pasteboard a brief moment to propagate before simulating Cmd+V
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            Self.postCommandV()

            if let snapshot {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                    // Only restore if nothing else wrote to the clipboard in the meantime
                    if pb.changeCount == changeCountAfterWrite {
                        self.restoreSnapshot(snapshot, to: pb)
                    }
                }
            }
        }

        return true
    }

    private func captureSnapshot(from pb: NSPasteboard) -> ClipboardSnapshot {
        var captured: [[NSPasteboard.PasteboardType: Data]] = []
        for item in pb.pasteboardItems ?? [] {
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            if !dict.isEmpty {
                captured.append(dict)
            }
        }
        return ClipboardSnapshot(items: captured)
    }

    private func restoreSnapshot(_ snapshot: ClipboardSnapshot, to pb: NSPasteboard) {
        guard !snapshot.items.isEmpty else { return }
        pb.clearContents()
        var pbItems: [NSPasteboardItem] = []
        for dict in snapshot.items {
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            pbItems.append(item)
        }
        pb.writeObjects(pbItems)
    }

    private static func postCommandV() {
        let vKeyCode: CGKeyCode = CGKeyCode(kVK_ANSI_V)
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
