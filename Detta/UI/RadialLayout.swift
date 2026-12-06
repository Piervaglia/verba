import CoreGraphics
import Foundation

/// Where the buttons of the round menu go around the ball. Pure geometry, so `make check` can
/// try it in every corner and in the open.
///
/// The buttons sit on rings around the ball, filling the inner ring first. On each ring they
/// use only the arc that is on screen, centred on the direction of the middle of the screen:
/// in the open that is the whole circle, on an edge half of it, in a corner a quarter. When
/// a ring is full the rest go one ring further out, where the same arc has room for more.
enum RadialLayout {
    /// Diameter of one button.
    static let button: CGFloat = 44
    /// From the ball's centre to the first ring.
    static let firstRadius: CGFloat = 76
    /// From one ring to the next.
    static let ringStep: CGFloat = 56
    /// Space kept free between two buttons, and between a button and the screen's edge.
    static let gap: CGFloat = 8

    /// Centres of `count` buttons around `ball`, in the same coordinates as `screen`.
    static func centers(count: Int, around ball: CGPoint, in screen: CGRect) -> [CGPoint] {
        guard count > 0 else { return [] }
        let inward = atan2(screen.midY - ball.y, screen.midX - ball.x)
        // One fan if one fan can hold them all, widening it a little at a time: in a corner
        // that means a slightly larger fan rather than two crowded rings, and every name then
        // has open space beyond its button.
        var single = firstRadius
        while single <= firstRadius + 70 {
            var arc = freeArc(at: single, around: ball, in: screen, facing: inward)
            if arc.span > .pi { arc = (arc.middle, .pi) }
            let step = 2 * asin(min(1, (button + gap) / 2 / single))
            if arc.span >= 0, Int(arc.span / step) + 1 >= count {
                let start = arc.middle - step * CGFloat(count - 1) / 2
                return (0..<count).map { index in
                    let angle = start + step * CGFloat(index)
                    return CGPoint(x: ball.x + single * cos(angle), y: ball.y + single * sin(angle))
                }
            }
            single += 7
        }
        var placed: [CGPoint] = []
        var radius = firstRadius
        var rings = 0
        while placed.count < count, rings < 6 {
            rings += 1
            // A fan, never more than a half circle, so the buttons read as one gesture from
            // the ball towards the screen rather than a ring to go round.
            var arc = freeArc(at: radius, around: ball, in: screen, facing: inward)
            if arc.span > .pi { arc = (arc.middle, .pi) }
            // The angle that keeps two neighbours `gap` apart on this ring.
            let step = 2 * asin(min(1, (button + gap) / 2 / radius))
            let fits = arc.span < 0 ? 0 : Int(arc.span / step) + 1
            let here = min(fits, count - placed.count)
            if here > 0 {
                // Spread evenly over the arc they need, centred on the middle of what is free.
                let used = step * CGFloat(here - 1)
                let start = arc.middle - used / 2
                for index in 0..<here {
                    let angle = start + step * CGFloat(index)
                    placed.append(CGPoint(x: ball.x + radius * cos(angle), y: ball.y + radius * sin(angle)))
                }
            }
            radius += ringStep
        }
        return placed
    }

    /// Where the name of the button under the pointer goes: right beside that button, on the
    /// first side where it covers no other button and stays on screen. Tried in this order:
    /// beyond it (away from the ball), towards the middle of the screen, above, below.
    /// `size` is the name's size, measured or estimated.
    static func labelCenter(for index: Int, centers: [CGPoint], around ball: CGPoint,
                            in screen: CGRect, size: CGSize) -> CGPoint {
        let center = centers[index]
        let dx = center.x - ball.x, dy = center.y - ball.y
        let length = max(1, hypot(dx, dy))
        let ux = dx / length, uy = dy / length
        let near = button / 2 + 6
        // Every direction round the button, the one pointing away from the ball first and then
        // its neighbours: the name ends up as close to "beyond the button" as the others allow.
        let outward = atan2(uy, ux)
        let angles = (0..<36).map { CGFloat($0) * .pi / 18 }
            .sorted { abs(remainder($0 - outward, 2 * .pi)) < abs(remainder($1 - outward, 2 * .pi)) }
        let candidates = angles.map { angle in
            CGPoint(x: center.x + cos(angle) * (near + size.width / 2 * abs(cos(angle))),
                    y: center.y + sin(angle) * (near + size.height / 2 + (size.width / 2) * 0 * abs(sin(angle))))
        }
        let room = screen.insetBy(dx: 4, dy: 4)
        for candidate in candidates {
            let rect = CGRect(x: candidate.x - size.width / 2, y: candidate.y - size.height / 2,
                              width: size.width, height: size.height)
            guard room.contains(rect) else { continue }
            let clear = centers.enumerated().allSatisfy { other in
                other.offset == index || !rect.insetBy(dx: -3, dy: -3).intersects(
                    CGRect(x: other.element.x - button / 2, y: other.element.y - button / 2, width: button, height: button))
            }
            let ballClear = !rect.intersects(CGRect(x: ball.x - 19, y: ball.y - 19, width: 38, height: 38))
            if clear, ballClear { return candidate }
        }
        return candidates[0]
    }

    /// The stretch of a ring that is fully on screen, as its middle angle and its width. A
    /// negative width means none of it is.
    private static func freeArc(at radius: CGFloat, around ball: CGPoint, in screen: CGRect,
                                facing inward: CGFloat) -> (middle: CGFloat, span: CGFloat) {
        let room = screen.insetBy(dx: button / 2 + gap, dy: button / 2 + gap)
        func fits(_ angle: CGFloat) -> Bool {
            room.contains(CGPoint(x: ball.x + radius * cos(angle), y: ball.y + radius * sin(angle)))
        }
        guard fits(inward) else { return (inward, -1) }
        let probe = CGFloat.pi / 180
        var left: CGFloat = 0, right: CGFloat = 0
        while left < .pi, fits(inward + left + probe) { left += probe }
        while right < .pi, fits(inward - right - probe) { right += probe }
        if left + right >= 2 * .pi - 2 * probe { return (inward, 2 * .pi) }
        return (inward + (left - right) / 2, left + right)
    }
}
