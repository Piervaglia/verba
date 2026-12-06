import CoreGraphics
import Foundation

/// Where the floating control sits, and where it may be dropped.
///
/// Geometry only, no window in sight, so `make check` covers it: the places it snaps to, which
/// one a drop is nearest, and which way the control grows when it has more to say than a bead
/// can hold. All in screen coordinates, origin at the bottom left, as AppKit has them.
enum ControlPlacement {
    /// The fixed places the control clicks into when dropped near one.
    enum Snap: String, CaseIterable {
        case bottomRight, bottomCenter, bottomLeft, middleRight, middleLeft, topRight, topCenter, topLeft

        var title: String {
            switch self {
            case .bottomRight: return "In basso a destra"
            case .bottomCenter: return "In basso al centro"
            case .bottomLeft: return "In basso a sinistra"
            case .middleRight: return "A destra"
            case .middleLeft: return "A sinistra"
            case .topRight: return "In alto a destra"
            case .topCenter: return "In alto al centro"
            case .topLeft: return "In alto a sinistra"
            }
        }
    }

    enum Side: Equatable { case left, center, right }

    /// Where it lives: one of the fixed places, or wherever it was dropped, kept as fractions
    /// of the screen so that a change of resolution does not strand it.
    enum Position: Equatable {
        case snapped(Snap)
        case free(x: CGFloat, y: CGFloat)

        /// Bottom right, clear of the corner: out of the way of what is being written, which
        /// is usually in the middle, and of the Dock, which `visibleFrame` already excludes.
        static let standard = Position.snapped(.bottomRight)

        var stored: String {
            switch self {
            case .snapped(let snap): return "snap:\(snap.rawValue)"
            case .free(let x, let y): return String(format: "free:%.4f,%.4f", x, y)
            }
        }

        init?(stored: String) {
            if stored.hasPrefix("snap:"), let snap = Snap(rawValue: String(stored.dropFirst(5))) {
                self = .snapped(snap)
                return
            }
            let parts = stored.hasPrefix("free:") ? stored.dropFirst(5).split(separator: ",").compactMap { Double($0) } : []
            guard parts.count == 2 else { return nil }
            self = .free(x: CGFloat(parts[0]), y: CGFloat(parts[1]))
        }
    }

    /// From the edge of the usable screen to the edge of the bead.
    static let margin: CGFloat = 26
    /// A drop this close to a fixed place lands on it. Was twice this, and then nothing could
    /// be left near a corner without falling into it.
    static let snapRadius: CGFloat = 36

    /// The centre of the bead at a fixed place.
    static func anchor(_ snap: Snap, in visible: CGRect, bead: CGSize) -> CGPoint {
        let left = visible.minX + margin + bead.width / 2
        let right = visible.maxX - margin - bead.width / 2
        let bottom = visible.minY + margin + bead.height / 2
        let top = visible.maxY - margin - bead.height / 2
        switch snap {
        case .bottomRight: return CGPoint(x: right, y: bottom)
        case .bottomCenter: return CGPoint(x: visible.midX, y: bottom)
        case .bottomLeft: return CGPoint(x: left, y: bottom)
        case .middleRight: return CGPoint(x: right, y: visible.midY)
        case .middleLeft: return CGPoint(x: left, y: visible.midY)
        case .topRight: return CGPoint(x: right, y: top)
        case .topCenter: return CGPoint(x: visible.midX, y: top)
        case .topLeft: return CGPoint(x: left, y: top)
        }
    }

    /// The centre of the bead for a stored position, kept inside the screen.
    static func anchor(_ position: Position, in visible: CGRect, bead: CGSize) -> CGPoint {
        switch position {
        case .snapped(let snap):
            return anchor(snap, in: visible, bead: bead)
        case .free(let x, let y):
            return clamped(CGPoint(x: visible.minX + x * visible.width, y: visible.minY + y * visible.height),
                           in: visible, bead: bead)
        }
    }

    /// The nearest of the given fixed places to a point, and how far away it is. Nil when
    /// there are none to choose from.
    static func nearest(to point: CGPoint, in visible: CGRect, bead: CGSize,
                        among snaps: [Snap] = Snap.allCases) -> (snap: Snap, distance: CGFloat)? {
        snaps
            .map { snap -> (snap: Snap, distance: CGFloat) in
                let target = anchor(snap, in: visible, bead: bead)
                return (snap, hypot(target.x - point.x, target.y - point.y))
            }
            .min { $0.distance < $1.distance }
    }

    /// What a drop with the bead's centre at `center` becomes: the fixed place if one of
    /// those on offer is near enough, otherwise that very spot.
    static func position(forDrop center: CGPoint, in visible: CGRect, bead: CGSize,
                         among snaps: [Snap] = Snap.allCases) -> Position {
        if let close = nearest(to: center, in: visible, bead: bead, among: snaps), close.distance <= snapRadius {
            return .snapped(close.snap)
        }
        let inside = clamped(center, in: visible, bead: bead)
        guard visible.width > 0, visible.height > 0 else { return .standard }
        return .free(x: (inside.x - visible.minX) / visible.width, y: (inside.y - visible.minY) / visible.height)
    }

    /// Which third of the screen a point is in, which decides the way the control grows.
    static func side(of anchor: CGPoint, in visible: CGRect) -> Side {
        if anchor.x < visible.minX + visible.width / 3 { return .left }
        if anchor.x > visible.maxX - visible.width / 3 { return .right }
        return .center
    }

    /// The window's frame for a given content, with the bead's centre at `anchor` when the
    /// content is just the bead. Wider content grows towards the inside of the screen, so a
    /// control parked on the right edge opens to the left instead of off the screen, and the
    /// bars it shows at rest never jump sideways when it opens.
    static func frame(anchor: CGPoint, content: CGSize, bead: CGSize, in visible: CGRect) -> CGRect {
        let x: CGFloat
        switch side(of: anchor, in: visible) {
        case .left: x = anchor.x - bead.width / 2
        case .right: x = anchor.x + bead.width / 2 - content.width
        case .center: x = anchor.x - content.width / 2
        }
        var frame = CGRect(x: x, y: anchor.y - content.height / 2, width: content.width, height: content.height)
        let edge: CGFloat = 4
        frame.origin.x = min(max(frame.minX, visible.minX + edge), max(visible.minX + edge, visible.maxX - edge - frame.width))
        frame.origin.y = min(max(frame.minY, visible.minY + edge), max(visible.minY + edge, visible.maxY - edge - frame.height))
        return frame
    }

    private static func clamped(_ point: CGPoint, in visible: CGRect, bead: CGSize) -> CGPoint {
        let halfWidth = bead.width / 2 + 4, halfHeight = bead.height / 2 + 4
        return CGPoint(
            x: min(max(point.x, visible.minX + halfWidth), max(visible.minX + halfWidth, visible.maxX - halfWidth)),
            y: min(max(point.y, visible.minY + halfHeight), max(visible.minY + halfHeight, visible.maxY - halfHeight))
        )
    }
}
