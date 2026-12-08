import AppKit
import Foundation

public final class HotkeyManager {
    private static let rightOptionKeyCode: UInt16 = 61
    private static let fnKeyCode: UInt16 = 63
    private static let spaceKeyCode: UInt16 = 49
    private static let escapeKeyCode: UInt16 = 53

    public var trigger: HotkeyTrigger = .rightOptionHold
    public var onStartRequested: (() -> Void)?
    public var onStopRequested: (() -> Void)?
    public var onCancelRequested: (() -> Void)?
    public var isCurrentlyRecording: (() -> Bool)?

    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?

    private var holdKeyIsDown = false
    private var holdStartedAt: Date?

    public init(trigger: HotkeyTrigger = .rightOptionHold) {
        self.trigger = trigger
    }

    deinit {
        stop()
    }

    public func start() {
        stop()

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.handleKeyDown(event) == true {
                return nil
            }
            return event
        }
    }

    public func stop() {
        if let m = globalFlagsMonitor { NSEvent.removeMonitor(m) }
        if let m = localFlagsMonitor { NSEvent.removeMonitor(m) }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m) }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m) }
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        globalKeyMonitor = nil
        localKeyMonitor = nil
        holdKeyIsDown = false
        holdStartedAt = nil
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        switch trigger {
        case .rightOptionHold:
            guard event.keyCode == Self.rightOptionKeyCode else { return }
            let optionPressed = flags.contains(.option)
            let otherModifiersPressed = !flags.subtracting([.option, .capsLock]).isEmpty

            if optionPressed && !otherModifiersPressed && !holdKeyIsDown {
                holdKeyIsDown = true
                holdStartedAt = Date()
                DispatchQueue.main.async { [weak self] in
                    self?.onStartRequested?()
                }
            } else if !optionPressed && holdKeyIsDown {
                holdKeyIsDown = false
                let elapsed = Date().timeIntervalSince(holdStartedAt ?? Date())
                holdStartedAt = nil
                DispatchQueue.main.async { [weak self] in
                    if elapsed < 0.25 {
                        self?.onCancelRequested?()
                    } else {
                        self?.onStopRequested?()
                    }
                }
            }

        case .fnHold:
            guard event.keyCode == Self.fnKeyCode else { return }
            let fnPressed = flags.contains(.function)
            let otherModifiersPressed = !flags.subtracting([.function, .capsLock]).isEmpty

            if fnPressed && !otherModifiersPressed && !holdKeyIsDown {
                holdKeyIsDown = true
                holdStartedAt = Date()
                DispatchQueue.main.async { [weak self] in
                    self?.onStartRequested?()
                }
            } else if !fnPressed && holdKeyIsDown {
                holdKeyIsDown = false
                let elapsed = Date().timeIntervalSince(holdStartedAt ?? Date())
                holdStartedAt = nil
                DispatchQueue.main.async { [weak self] in
                    if elapsed < 0.25 {
                        self?.onCancelRequested?()
                    } else {
                        self?.onStopRequested?()
                    }
                }
            }

        case .optionSpaceToggle:
            break
        }
    }

    /// Returns true if the local event was consumed.
    @discardableResult
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let recording = isCurrentlyRecording?() ?? false

        // Escape cancels active recording
        if recording && event.keyCode == Self.escapeKeyCode {
            holdKeyIsDown = false
            holdStartedAt = nil
            DispatchQueue.main.async { [weak self] in
                self?.onCancelRequested?()
            }
            return true
        }

        // If user holds Right Option or Fn and presses another key, treat as normal shortcut chord -> cancel recording
        if holdKeyIsDown {
            holdKeyIsDown = false
            holdStartedAt = nil
            DispatchQueue.main.async { [weak self] in
                self?.onCancelRequested?()
            }
            return false
        }

        // Option + Space toggle mode
        if trigger == .optionSpaceToggle && event.keyCode == Self.spaceKeyCode {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .option {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.isCurrentlyRecording?() == true {
                        self.onStopRequested?()
                    } else {
                        self.onStartRequested?()
                    }
                }
                return true
            }
        }

        return false
    }
}
