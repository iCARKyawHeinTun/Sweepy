import AppKit

/// The menu bar icon: an envelope with a broom, drawn in code so it is crisp
/// at menu bar size and follows light and dark menu bars (template image).
enum MenuBarIcon {
    static func image(paused: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            draw(alpha: paused ? 0.4 : 1)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = paused ? "Sweepy (paused)" : "Sweepy"
        return image
    }

    /// Coordinates in points, origin top left, on a 20 × 18 canvas.
    static func draw(alpha: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        NSColor.black.setFill()
        NSColor.black.setStroke()

        // Envelope: outline and flap.
        let body = NSBezierPath(roundedRect: NSRect(x: 1.2, y: 4.6, width: 11.6, height: 8.6),
                                xRadius: 1.6, yRadius: 1.6)
        body.lineWidth = 1.5
        body.stroke()
        let flap = NSBezierPath()
        flap.move(to: NSPoint(x: 1.9, y: 5.4))
        flap.line(to: NSPoint(x: 7.0, y: 9.3))
        flap.line(to: NSPoint(x: 12.1, y: 5.4))
        flap.lineWidth = 1.4
        flap.lineCapStyle = .round
        flap.lineJoinStyle = .round
        flap.stroke()

        // Broom head: a fan below the handle, leaning left.
        let head = NSBezierPath()
        head.move(to: NSPoint(x: 13.0, y: 10.6))
        head.line(to: NSPoint(x: 16.6, y: 12.4))
        head.line(to: NSPoint(x: 15.6, y: 17.6))
        head.curve(to: NSPoint(x: 10.2, y: 15.0),
                   controlPoint1: NSPoint(x: 13.4, y: 17.2),
                   controlPoint2: NSPoint(x: 11.5, y: 16.3))
        head.close()

        // Cut a thin gap around the broom so it reads apart from the envelope.
        ctx.setBlendMode(.clear)
        let gap = head.copy() as! NSBezierPath
        gap.lineWidth = 2.4
        gap.lineJoinStyle = .round
        gap.stroke()
        let handleGap = NSBezierPath()
        handleGap.move(to: NSPoint(x: 18.8, y: 1.0))
        handleGap.line(to: NSPoint(x: 14.9, y: 11.2))
        handleGap.lineWidth = 3.6
        handleGap.lineCapStyle = .round
        handleGap.stroke()
        ctx.setBlendMode(.normal)

        // Handle and head.
        let handle = NSBezierPath()
        handle.move(to: NSPoint(x: 18.8, y: 1.0))
        handle.line(to: NSPoint(x: 14.9, y: 11.2))
        handle.lineWidth = 1.6
        handle.lineCapStyle = .round
        handle.stroke()
        head.fill()

        // Bristle lines cut into the head.
        ctx.setBlendMode(.clear)
        for (top, bottom) in [(NSPoint(x: 13.6, y: 12.6), NSPoint(x: 12.0, y: 15.6)),
                              (NSPoint(x: 15.2, y: 13.3), NSPoint(x: 14.2, y: 16.6))] {
            let line = NSBezierPath()
            line.move(to: top)
            line.line(to: bottom)
            line.lineWidth = 0.7
            line.lineCapStyle = .round
            line.stroke()
        }
        ctx.setBlendMode(.normal)

        ctx.endTransparencyLayer()
        if alpha < 1 {
            // Fade the whole drawing for the paused state.
            ctx.setBlendMode(.destinationIn)
            NSColor.black.withAlphaComponent(alpha).setFill()
            NSRect(x: 0, y: 0, width: 20, height: 18).fill(using: .destinationIn)
        }
    }
}
