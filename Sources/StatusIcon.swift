import AppKit

enum StatusIcon {
    // Precompose the glyph and background so menu-bar vibrancy cannot tint both black.
    static func make(connected: Bool, active: Bool, label: String) -> NSImage? {
        guard connected || active else {
            let icon = NSImage(systemSymbolName: "mic.slash", accessibilityDescription: label)
            icon?.isTemplate = true
            return icon
        }
        let icon = NSImage(size: NSSize(width: 19, height: 19), flipped: false) { bounds in
            let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            let fill = active
                ? NSColor(srgbRed: 0.83, green: 0.09, blue: 0.16, alpha: 1)
                : NSColor(srgbRed: 0.04, green: 0.34, blue: 0.81, alpha: 1)
            fill.setFill()
            circle.fill()
            NSColor.white.withAlphaComponent(0.85).setStroke()
            circle.lineWidth = 0.8
            circle.stroke()
            NSColor.white.set()
            let capsule = NSBezierPath(roundedRect: NSRect(x: 7.5, y: 8, width: 4, height: 7.5),
                                       xRadius: 2, yRadius: 2)
            if active { capsule.fill() }
            else { capsule.lineWidth = 1.3; capsule.stroke() }
            let stand = NSBezierPath()
            stand.lineWidth = 1.4
            stand.lineCapStyle = .round
            stand.move(to: NSPoint(x: 5, y: 10))
            stand.curve(to: NSPoint(x: 14, y: 10), controlPoint1: NSPoint(x: 5, y: 4),
                        controlPoint2: NSPoint(x: 14, y: 4))
            stand.move(to: NSPoint(x: 9.5, y: 5.5))
            stand.line(to: NSPoint(x: 9.5, y: 3.5))
            stand.stroke()
            return true
        }
        icon.isTemplate = false
        icon.accessibilityDescription = label
        return icon
    }
}
