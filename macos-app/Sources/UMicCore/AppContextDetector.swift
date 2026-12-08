import AppKit
import ApplicationServices
import Foundation

public struct AppContextDetector {
    public init() {}

    public func captureFrontmostContext() -> AppContext {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return AppContext(
                appName: "Unknown",
                bundleId: nil,
                windowTitle: nil,
                windowFrameCocoa: nil,
                detectedMode: .translate
            )
        }

        let appName = app.localizedName ?? "App"
        let bundleId = app.bundleIdentifier
        let isSelfApp = (bundleId == Bundle.main.bundleIdentifier)
        let windowInfo = isSelfApp ? nil : readFocusedWindowInfo(pid: app.processIdentifier)
        let mode = Self.inferMode(bundleId: bundleId, appName: appName, windowTitle: windowInfo?.title)

        return AppContext(
            appName: isSelfApp ? "" : appName,
            bundleId: bundleId,
            windowTitle: windowInfo?.title,
            windowFrameCocoa: windowInfo?.frameCocoa,
            detectedMode: mode
        )
    }

    /// Convert an Accessibility (CG top-left origin) window rect into AppKit (bottom-left origin) coordinates.
    public static func axRectToCocoaRect(
        axOrigin: CGPoint,
        axSize: CGSize,
        primaryScreenHeight: CGFloat
    ) -> CGRect {
        let cocoaY = primaryScreenHeight - (axOrigin.y + axSize.height)
        return CGRect(x: axOrigin.x, y: cocoaY, width: axSize.width, height: axSize.height)
    }

    /// Pick the target screen index for the HUD:
    /// 1. Screen with largest overlap with the focused app window (when valid)
    /// 2. Screen containing the mouse cursor
    /// 3. Primary screen (index 0)
    public static func pickScreenIndex(
        windowFrameCocoa: CGRect?,
        mouseLocation: CGPoint,
        screenFrames: [CGRect]
    ) -> Int? {
        guard !screenFrames.isEmpty else { return nil }

        if let winFrame = windowFrameCocoa, winFrame.width > 10, winFrame.height > 10 {
            var bestIndex: Int?
            var bestArea: CGFloat = 0
            for (idx, frame) in screenFrames.enumerated() {
                let intersection = frame.intersection(winFrame)
                if !intersection.isNull {
                    let area = intersection.width * intersection.height
                    if area > bestArea {
                        bestArea = area
                        bestIndex = idx
                    }
                }
            }
            if let bestIndex {
                return bestIndex
            }
        }

        if let mouseIdx = screenFrames.firstIndex(where: { $0.contains(mouseLocation) }) {
            return mouseIdx
        }

        return 0
    }

    public static func inferMode(
        bundleId: String?,
        appName: String,
        windowTitle: String?
    ) -> OptimizationMode {
        let bundle = (bundleId ?? "").lowercased()
        let name = appName.lowercased()
        let title = (windowTitle ?? "").lowercased()

        // 1. Browser tab inspection (PR reviews, email web clients, web chat)
        let isBrowser =
            bundle.contains("chrome") ||
            bundle.contains("safari") ||
            bundle.contains("arc") ||
            bundle.contains("firefox") ||
            bundle.contains("brave") ||
            bundle.contains("edgemac") ||
            name.contains("chrome") ||
            name.contains("safari") ||
            name.contains("arc")

        if isBrowser && !title.isEmpty {
            if title.contains("pull request") ||
                title.contains("merge request") ||
                title.contains("github") && (title.contains("pr") || title.contains("review") || title.contains("files changed") || title.contains("pull/")) ||
                title.contains("gitlab") && title.contains("merge")
            {
                return .pr
            }
            if title.contains("gmail") ||
                title.contains("outlook") ||
                title.contains("mail") ||
                title.contains("inbox") ||
                title.contains("compose")
            {
                return .email
            }
            if title.contains("slack") || title.contains("discord") || title.contains("teams") {
                return .slack
            }
        }

        // 2. Team chat apps -> Slack style
        if bundle.contains("slack") ||
            bundle.contains("discord") ||
            bundle.contains("teams") ||
            bundle.contains("lark") ||
            bundle.contains("feishu") ||
            bundle.contains("wechat") ||
            bundle.contains("telegram") ||
            name.contains("slack") ||
            name.contains("discord") ||
            name.contains("teams") ||
            name.contains("feishu") ||
            name.contains("lark")
        {
            return .slack
        }

        // 3. Native email clients -> Email style
        if bundle.contains("apple.mail") ||
            bundle.contains("outlook") ||
            bundle.contains("spark") ||
            bundle.contains("thunderbird") ||
            bundle.contains("airmail") ||
            name == "mail" ||
            name.contains("outlook")
        {
            return .email
        }

        // 4. Default (IDEs, terminals, docs, notes) -> Translate (respects user prompt.yaml)
        return .translate
    }

    private func readFocusedWindowInfo(pid: pid_t) -> (title: String?, frameCocoa: CGRect?)? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        var focusedWindow: CFTypeRef?
        let winErr = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            &focusedWindow
        )
        guard winErr == .success, let windowRef = focusedWindow else { return nil }
        let windowElement = windowRef as! AXUIElement

        var titleValue: CFTypeRef?
        let titleErr = AXUIElementCopyAttributeValue(
            windowElement,
            kAXTitleAttribute as CFString,
            &titleValue
        )
        let title = (titleErr == .success) ? (titleValue as? String) : nil

        var frameCocoa: CGRect?
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(windowElement, kAXPositionAttribute as CFString, &posRef) == .success,
           AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let posVal = posRef,
           let sizeVal = sizeRef
        {
            var axPos = CGPoint.zero
            var axSize = CGSize.zero
            if AXValueGetValue(posVal as! AXValue, .cgPoint, &axPos),
               AXValueGetValue(sizeVal as! AXValue, .cgSize, &axSize),
               let primaryHeight = NSScreen.screens.first?.frame.height
            {
                frameCocoa = Self.axRectToCocoaRect(
                    axOrigin: axPos,
                    axSize: axSize,
                    primaryScreenHeight: primaryHeight
                )
            }
        }

        return (title, frameCocoa)
    }
}
