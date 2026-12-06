import AppKit

/// Detta's icon in the menu bar: the ball with its five bars, the same thing as on screen.
///
/// Drawn rather than taken from SF Symbols, so it is recognisably this app and not any
/// microphone. A template image, so macOS colours it for light and dark bars. At rest a ring
/// with the still bars; while listening a full disc with the bars cut out of it, moving with
/// the voice; while transcribing the bars ripple on their own. A failure keeps the warning
/// triangle: it has to look like something went wrong, not like Detta.
enum StatusGlyph {
    enum Look: Equatable {
        case rest
        case listening(level: Float, time: TimeInterval)
        case thinking(time: TimeInterval)
        /// The ball is put away. A ring of what is left of the wait, or a dotted one when it
        /// waits to be called back.
        case away(fraction: Double?)
    }

    private static let still: [CGFloat] = [0.32, 0.62, 0.86, 0.56, 0.32]
    private static let weights: [CGFloat] = [0.45, 0.8, 1.0, 0.7, 0.35]

    static func image(_ look: Look) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let disc = rect.insetBy(dx: 1, dy: 1)
            let heights = barHeights(look)
            let barWidth: CGFloat = 1.6, spacing: CGFloat = 1.3
            let total = barWidth * 5 + spacing * 4
            var x = rect.midX - total / 2
            let tallest: CGFloat = 9

            switch look {
            case .rest:
                let ring = NSBezierPath(ovalIn: disc.insetBy(dx: 0.6, dy: 0.6))
                ring.lineWidth = 1.2
                NSColor.black.setStroke()
                ring.stroke()
                NSColor.black.setFill()
                for height in heights {
                    let h = max(1.6, height * tallest)
                    NSBezierPath(roundedRect: NSRect(x: x, y: rect.midY - h / 2, width: barWidth, height: h),
                                 xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
                    x += barWidth + spacing
                }
            case .away(let fraction):
                // One circle, two strokes on the same line: a faint track for the whole wait
                // and over it, slightly bolder, what is left of it, running down clockwise from
                // twelve o'clock like a watch. The bars stay small and pale in the middle, so
                // the eye goes to the ring.
                let radius: CGFloat = 7
                let center = NSPoint(x: rect.midX, y: rect.midY)
                let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                                        width: radius * 2, height: radius * 2))
                track.lineWidth = 1.1
                if fraction == nil { track.setLineDash([1.5, 1.9], count: 2, phase: 0) }
                NSColor.black.withAlphaComponent(fraction == nil ? 0.75 : 0.3).setStroke()
                track.stroke()
                if let fraction, fraction > 0.004 {
                    let arc = NSBezierPath()
                    arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                                  endAngle: 90 - 360 * CGFloat(fraction), clockwise: true)
                    arc.lineWidth = 2
                    arc.lineCapStyle = .round
                    NSColor.black.setStroke()
                    arc.stroke()
                }
                let thin: CGFloat = 1.3, gap: CGFloat = 1.1
                var bx = rect.midX - (thin * 5 + gap * 4) / 2
                NSColor.black.withAlphaComponent(0.55).setFill()
                for height in heights {
                    let h = max(1.4, height * 6)
                    NSBezierPath(roundedRect: NSRect(x: bx, y: rect.midY - h / 2, width: thin, height: h),
                                 xRadius: thin / 2, yRadius: thin / 2).fill()
                    bx += thin + gap
                }
            case .listening, .thinking:
                NSColor.black.setFill()
                NSBezierPath(ovalIn: disc).fill()
                // The bars are holes in the disc.
                NSGraphicsContext.current?.compositingOperation = .clear
                for height in heights {
                    let h = max(1.6, height * tallest)
                    NSBezierPath(roundedRect: NSRect(x: x, y: rect.midY - h / 2, width: barWidth, height: h),
                                 xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
                    x += barWidth + spacing
                }
                NSGraphicsContext.current?.compositingOperation = .sourceOver
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Verba"
        return image
    }

    /// Each bar as a share of the tallest, 0…1.
    static func barHeights(_ look: Look) -> [CGFloat] {
        switch look {
        case .rest, .away:
            return still
        case .listening(let level, let time):
            let voice = CGFloat(min(1, level * 2.2))
            return (0..<5).map { index in
                let ripple = 0.12 * CGFloat((sin(time * 5.2 - Double(index) * 0.95) + 1) / 2)
                return min(1, 0.22 + ripple + voice * weights[index] * 0.78)
            }
        case .thinking(let time):
            return (0..<5).map { index in
                0.3 + 0.45 * CGFloat((sin(time * 6 - Double(index) * 0.9) + 1) / 2)
            }
        }
    }
}
