import AppKit

enum MenuBarIcon {
    case idle
    case recording
    case processing

    var accessibilityLabel: String {
        switch self {
        case .idle: return "UMic"
        case .recording: return "UMic: Recording"
        case .processing: return "UMic: Processing"
        }
    }

    func makeImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 21, height: 16), flipped: true) { _ in
            NSColor.black.set()

            let mark = NSBezierPath()
            mark.move(to: NSPoint(x: 1.75, y: 6.25))
            mark.line(to: NSPoint(x: 3.5, y: 6.25))
            mark.curve(
                to: NSPoint(x: 7, y: 11.25),
                controlPoint1: NSPoint(x: 5.8, y: 6.25),
                controlPoint2: NSPoint(x: 4.85, y: 11.25)
            )
            mark.curve(
                to: NSPoint(x: 10.5, y: 6.25),
                controlPoint1: NSPoint(x: 9.15, y: 11.25),
                controlPoint2: NSPoint(x: 8.2, y: 6.25)
            )
            mark.line(to: NSPoint(x: 19.25, y: 6.25))
            mark.move(to: NSPoint(x: 12, y: 10.25))
            mark.line(to: NSPoint(x: 19.25, y: 10.25))
            mark.lineCapStyle = .round
            mark.lineWidth = 1.9
            mark.stroke()

            switch self {
            case .idle:
                break
            case .recording:
                NSBezierPath(ovalIn: NSRect(x: 17.75, y: 0.75, width: 3, height: 3)).fill()
            case .processing:
                for x in [12.5, 15.5, 18.5] {
                    NSBezierPath(ovalIn: NSRect(x: x, y: 1.4, width: 1.7, height: 1.7)).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
