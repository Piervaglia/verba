import CoreGraphics
import Foundation
import QuartzCore

/// What the light around the screen looks like and how it follows the voice, apart from any
/// window. `EdgeGlow` puts it on screen and moves it every frame; a harness renders the very
/// same layers to a picture; `make check` tests the rest.
///
/// One light: a thin band of warm colour round the screen, soft on its inner edge, that grows
/// a little thicker and brighter while the voice is loud and settles back as it falls, with the
/// colours drifting along the edges faster while it speaks. A fine grain lies over it, so it
/// reads as a material catching the light rather than a gradient painted on glass.
///
/// Its shape is worked out point by point for each screen, not stretched from a small picture
/// as it was. Two things needed that. The menu bar: a band hugging the very top of the screen
/// lay entirely inside the menu bar, and the window under it was left with a bare forehead;
/// now the top edge carries the light across the menu bar and on down to the window. And the
/// corners: the edges are joined the way light adds up, so where two meet the corner fills
/// and rounds instead of being cut to a shape.
enum EdgeGlowArt {
    /// How a light fades from the edge of the screen inwards.
    struct Profile: Equatable {
        /// How far in it reaches, in points.
        var width: CGFloat
        /// How strong it is right at the edge, 0 to 1.
        var peak: CGFloat
        /// How fast it falls away: higher holds it tight to the edge.
        var power: CGFloat
    }

    /// How strong a light is at a given distance from the edge, in points.
    static func alpha(at distance: CGFloat, _ profile: Profile) -> CGFloat {
        guard distance < profile.width else { return 0 }
        let t = max(0, distance) / profile.width
        return profile.peak * pow(1 - t, profile.power)
    }

    // MARK: - The look, as the user sets it

    /// What the user can change. Each is the position of a slider, 0 to 1, and is turned into
    /// a real quantity by `between`.
    ///
    /// The middle of every slider is where he settled after trying them: with the earlier
    /// ranges most of his choices were at one end, which left no room to go further. So the
    /// standard look is every slider in the middle, and each end goes about as far again
    /// either way.
    struct Look: Equatable {
        var warmth: Double
        var strength: Double
        var size: Double
        var grain: Double
        var liveliness: Double
        var fadeIn: Double
        var noiseGate: Double

        static let standard = Look(warmth: 0.5, strength: 0.5, size: 0.5, grain: 0.5, liveliness: 0.5, fadeIn: 0.5, noiseGate: 0.5)

        static let keys = (warmth: "edgeLightWarmth", strength: "edgeLightStrength", size: "edgeLightSize",
                           grain: "edgeLightGrain", liveliness: "edgeLightLiveliness", fadeIn: "edgeLightFadeIn",
                           noiseGate: "edgeLightNoiseGate")
        static var allKeys: [String] {
            [keys.warmth, keys.strength, keys.size, keys.grain, keys.liveliness, keys.fadeIn, keys.noiseGate]
        }
        /// The first two versions' keys, on a different scale. Cleared, not carried over.
        static let oldKeys = ["glowWarmth", "glowStrength", "glowSize", "glowGrain", "glowLiveliness", "glowFadeIn", "glowSoftness"]

        static func load(_ defaults: UserDefaults = .standard) -> Look {
            func value(_ key: String) -> Double {
                guard let stored = defaults.object(forKey: key) as? Double else { return 0.5 }
                return min(max(stored, 0), 1)
            }
            return Look(warmth: value(keys.warmth), strength: value(keys.strength), size: value(keys.size),
                        grain: value(keys.grain), liveliness: value(keys.liveliness), fadeIn: value(keys.fadeIn),
                        noiseGate: value(keys.noiseGate))
        }

        func save(_ defaults: UserDefaults = .standard) {
            defaults.set(warmth, forKey: Self.keys.warmth)
            defaults.set(strength, forKey: Self.keys.strength)
            defaults.set(size, forKey: Self.keys.size)
            defaults.set(grain, forKey: Self.keys.grain)
            defaults.set(liveliness, forKey: Self.keys.liveliness)
            defaults.set(fadeIn, forKey: Self.keys.fadeIn)
            defaults.set(noiseGate, forKey: Self.keys.noiseGate)
        }

        static func reset(_ defaults: UserDefaults = .standard) {
            for key in allKeys + oldKeys { defaults.removeObject(forKey: key) }
        }

        /// A slider's position turned into a quantity: `low` at one end, `middle` in the
        /// middle, `high` at the other, in a straight line from each to the next.
        static func between(_ position: Double, _ low: Double, _ middle: Double, _ high: Double) -> Double {
            let t = min(1, max(0, position))
            return t < 0.5 ? low + (middle - low) * t / 0.5 : middle + (high - middle) * (t - 0.5) / 0.5
        }

        /// How bright the light is at its brightest.
        var brightness: Double { Self.between(strength, 0.12, 0.355, 0.8) }
        /// How far in the band reaches at rest, in points. The voice takes it further.
        var width: CGFloat { CGFloat(Self.between(size, 10, 25.6, 42)) }
        /// How strongly the grain shows.
        var texture: Double { Self.between(grain, 0, 0.75, 1) }
        /// How much the voice moves it. Past 1, more than a voice alone would.
        var lively: Double { Self.between(liveliness, 0, 0.91, 1.35) }
        /// Seconds it takes to come up.
        var comesIn: Double { Self.between(fadeIn, 0.35, 1.07, 2.2) }
        /// How far above the room's own noise a sound must be to count as the voice, in decibels.
        var gate: Double { Self.between(noiseGate, 5, 11, 19) }

        var band: Profile { Profile(width: width, peak: 1, power: 1.35) }
    }

    // MARK: - Following the voice

    /// Turns the loudness of each chunk of sound into how much the voice is speaking right now,
    /// 0 to 1, whatever the microphone and however far from it.
    ///
    /// Measured against the voice itself, not against a fixed scale: this Mac's microphone
    /// puts ordinary speech at four thousandths of full scale. So it keeps two levels as it
    /// goes, in decibels.
    ///
    /// The floor is the room. It settles where the quietest fifth of the sound lies, rising
    /// slowly and falling faster. The first version dropped at once to the quietest moment
    /// it heard, and a washing machine, which dips between thumps, then sat well above that
    /// floor and was taken for a voice. Only a sound `gate` decibels above the floor counts.
    ///
    /// The peak is the loudest lately: it jumps up at once and sinks slowly, and stays well
    /// above the gate so a quiet room is not mistaken for a loud voice.
    struct VoiceFollower: Equatable {
        var floor: Double = -62
        var peak: Double = -38
        var gate: Double = 11

        mutating func step(rms: Double, dt: Double) -> Double {
            let level = 20 * log10(max(rms, 0.000_001))
            // Tracks the 20th percentile: up by a fifth of the pace, down by four fifths.
            let pace = 24.0
            floor += (level > floor ? 0.2 : -0.8) * pace * dt
            floor = min(floor, level + 30)
            let threshold = floor + gate
            peak = max(level, peak - 5 * dt, threshold + 14)
            return min(1, max(0, (level - threshold) / (peak - threshold)))
        }
    }

    /// How the light follows: it catches a syllable within a few hundredths of a second and
    /// lets go of it over a few tenths, which is the difference between following a voice and
    /// flickering with it.
    ///
    /// Two smoothings, one after the other. One alone had to choose: quick enough not to lag
    /// and it jumped half its range in a single frame, which read as a flash; smooth enough
    /// not to jump and it lagged. Two in a row rise along a curve, slowly for the first frame,
    /// fast in the middle, gently into place, the way something with weight moves: no lag that
    /// can be felt, and no step that can be seen. Exponential, so the same at any frame rate.
    struct Envelope: Equatable {
        private var first = 0.0
        private(set) var value = 0.0

        static let rise = 0.026
        static let fall = 0.13

        mutating func step(toward target: Double, dt: Double) -> Double {
            first = Self.ease(first, target, dt)
            value = Self.ease(value, first, dt)
            return value
        }

        private static func ease(_ current: Double, _ target: Double, _ dt: Double) -> Double {
            current + (target - current) * (1 - exp(-dt / (target > current ? rise : fall)))
        }
    }

    /// How the light comes up: quick to be there, slow to settle, so it is present from the
    /// first word and still arrives softly. 0 to 1 over the time set.
    static func arrival(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return 1 - pow(1 - x, 2.6)
    }

    /// How it goes: eased at both ends.
    static func departure(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return 1 - x * x * (3 - 2 * x)
    }

    /// What the voice does to the light.
    struct Motion: Equatable {
        /// How bright the band is, 0 to 1, before the brightness set by the user.
        var opacity: Float
        /// How much of the wider band shows, 0 at rest to 1 at full voice.
        var swell: Float
        /// How fast the colours drift round the screen, in turns a second.
        var turns: Double
    }

    static func motion(voice: Double, lively: Double, reduceMotion: Bool) -> Motion {
        let lively = reduceMotion ? 0 : lively
        let voice = min(1, max(0, voice))
        func mix(_ still: Double, _ moving: Double) -> Double { min(1, max(0, still * (1 - lively) + moving * lively)) }
        return Motion(opacity: Float(mix(0.75, 0.42 + 0.58 * voice)),
                      swell: Float(mix(0, voice)),
                      turns: reduceMotion ? 0 : max(0.05, 0.1 * (1 - lively) + (0.07 + 0.28 * voice) * lively))
    }

    // MARK: - Colours

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// The band's colours at their yellowest and at their most orange, stop for stop: one
    /// light whose warmth drifts, with a paler stretch travelling with it. The last colour is
    /// the first, or the ring would show a seam where it closes.
    private static let yellowRing: [[CGFloat]] = [
        [1.00, 0.82, 0.10, 1], [1.00, 0.72, 0.06, 0.85], [1.00, 0.88, 0.40, 0.95], [1.00, 0.94, 0.70, 1],
        [1.00, 0.82, 0.10, 0.80], [1.00, 0.74, 0.08, 0.90], [1.00, 0.82, 0.10, 1],
    ]
    private static let orangeRing: [[CGFloat]] = [
        [1.00, 0.56, 0.10, 1], [0.98, 0.44, 0.06, 0.85], [1.00, 0.70, 0.36, 0.95], [1.00, 0.84, 0.64, 1],
        [1.00, 0.56, 0.10, 0.80], [0.99, 0.48, 0.08, 0.90], [1.00, 0.56, 0.10, 1],
    ]

    private static func blend(_ a: [CGFloat], _ b: [CGFloat], _ t: Double) -> CGColor {
        let t = CGFloat(min(1, max(0, t)))
        return color(a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t)
    }

    /// The ring in the chosen colour: the yellow-to-orange blend, turned round the wheel.
    static func ring(warmth: Double, accent: Accent = .current) -> [CGColor] {
        let turn = accent.hueTurn, scale = accent.saturationScale
        return zip(yellowRing, orangeRing).map { Accent.turn(blend($0, $1, warmth), by: turn, saturation: scale) }
    }

    // MARK: - The shape

    /// The furthest the voice takes the band, in times its resting width.
    static let maxReach: CGFloat = 1.9

    /// How the top edge treats the menu bar: the light runs across it fading only a little,
    /// as far as this share of the band's width, and then fades on down into the window below
    /// as the other edges do. So the bar is lit and so is the top of the window under it.
    static let acrossMenuBar: CGFloat = 0.23

    /// How lit a point of the screen is, `x` across and `y` down from the top-left corner, in
    /// points, for a screen `size` with a menu bar `menuBar` tall.
    ///
    /// Each edge lights the point by its distance from it; the four are joined as light adds
    /// up, each filling what the others leave dark. So a corner, where two edges are close,
    /// is fuller and rounder than either edge alone, rather than cut along a diagonal.
    static func light(x: CGFloat, y: CGFloat, size: CGSize, menuBar: CGFloat, profile: Profile) -> CGFloat {
        let top = y < menuBar
            ? y / max(menuBar, 1) * profile.width * acrossMenuBar
            : profile.width * acrossMenuBar + (y - menuBar)
        let edges = [x, size.width - x, size.height - y, top]
        var dark: CGFloat = 1
        for distance in edges { dark *= 1 - alpha(at: distance, profile) }
        return 1 - dark
    }

    /// The light of a whole screen as a mask, one pixel a point: soft enough not to need more,
    /// and a quarter of the memory. White is "let the light through".
    static func mask(size: CGSize, menuBar: CGFloat, profile: Profile) -> CGImage? {
        let width = Int(ceil(size.width)), height = Int(ceil(size.height))
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data
        else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        // The fade looked up rather than worked out: a whole screen is a million and a half
        // points, and each needs it four times.
        let steps = 16
        let table = (0...Int(ceil(profile.width)) * steps).map { alpha(at: CGFloat($0) / CGFloat(steps), profile) }
        func fade(_ distance: CGFloat) -> CGFloat {
            let index = Int(distance * CGFloat(steps))
            return index < table.count ? table[max(0, index)] : 0
        }
        let reach = profile.width + menuBar + 1
        for row in 0..<height {
            let y = CGFloat(row) + 0.5
            // The first row in memory is the top of the picture, and of the screen.
            let line = row * width * 4
            let fromTop = y < menuBar ? y / max(menuBar, 1) * profile.width * acrossMenuBar
                                      : profile.width * acrossMenuBar + (y - menuBar)
            let topDark = 1 - fade(fromTop), bottomDark = 1 - fade(size.height - y)
            let rowLit = fromTop < profile.width || size.height - y < profile.width
            for column in 0..<width {
                let x = CGFloat(column) + 0.5
                guard rowLit || x < reach || size.width - x < reach else { continue }
                let dark = topDark * bottomDark * (1 - fade(x)) * (1 - fade(size.width - x))
                let value = UInt8(min(255, max(0, (1 - dark) * 255 + 0.5)))
                let at = line + column * 4
                pixels[at] = value; pixels[at + 1] = value; pixels[at + 2] = value; pixels[at + 3] = value
            }
        }
        return context.makeImage()
    }

    /// Grain: a field of specks, some lighter and some darker than the light under them, one
    /// point each. Laid over the band and cut to it, it gives the light a surface. Random but
    /// the same every time, so the texture is a property of the light and not a new noise at
    /// every dictation.
    static func grain(size: CGSize) -> CGImage? {
        let width = Int(ceil(size.width)), height = Int(ceil(size.height))
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data
        else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var seed: UInt64 = 0x4445_5454_4752_4E00
        for index in 0..<(width * height) {
            // xorshift: cheap, and the same specks on every run.
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            let value = Double(seed % 1000) / 1000
            let light = value > 0.5
            // Lighter specks outweigh darker ones: dark ones over a dark window muddied the
            // light towards khaki, light ones only ever make it sparkle.
            let alpha = light ? (value - 0.5) * 2 * 0.8 : (0.5 - value) * 2 * 0.28
            let a = UInt8(alpha * 255)
            // Premultiplied: a light speck is warm white, a dark one black.
            pixels[index * 4] = light ? a : 0
            pixels[index * 4 + 1] = light ? UInt8(Double(a) * 0.95) : 0
            pixels[index * 4 + 2] = light ? UInt8(Double(a) * 0.86) : 0
            pixels[index * 4 + 3] = a
        }
        return context.makeImage()
    }

    private static var cache: [String: CGImage] = [:]
    private static let cacheLock = NSLock()

    private static func cached(_ key: String, _ make: () -> CGImage?) -> CGImage? {
        if let kept = cacheLock.withLock({ cache[key] }) { return kept }
        guard let made = make() else { return nil }
        cacheLock.withLock {
            // A slider dragged makes a new picture at every step; only the last few matter.
            if cache.count > 12 { cache.removeAll() }
            cache[key] = made
        }
        return made
    }

    /// The same pictures every time: made once per look and screen, not per dictation.
    static func cachedMask(size: CGSize, menuBar: CGFloat, profile: Profile) -> CGImage? {
        cached("mask \(size.width) \(size.height) \(menuBar) \(profile.width) \(profile.power)") {
            mask(size: size, menuBar: menuBar, profile: profile)
        }
    }

    static func cachedGrain(for size: CGSize) -> CGImage? {
        let padded = CGSize(width: size.width + 2 * CGFloat(grainShiftRange), height: size.height + 2 * CGFloat(grainShiftRange))
        return cached("grain \(padded.width) \(padded.height)") { grain(size: padded) }
    }

    /// The two masks a look needs on a screen: the band at rest, and at full voice.
    static func masks(size: CGSize, menuBar: CGFloat, look: Look) -> (rest: CGImage, full: CGImage)? {
        var wide = look.band
        wide.width *= maxReach
        guard let rest = cachedMask(size: size, menuBar: menuBar, profile: look.band),
              let full = cachedMask(size: size, menuBar: menuBar, profile: wide) else { return nil }
        return (rest, full)
    }

    /// How far the grain is shifted about, in whole points.
    static let grainShiftRange = 24

    // MARK: - The layers

    /// The layers for one screen of a given size, in points.
    final class Layers {
        let root = CALayer()
        /// The band: everything in it shows only through its mask.
        let band = CALayer()
        let ring = CAGradientLayer()
        let grain = CALayer()
        /// The mask is the band at rest with the band at full voice over it, faded in as far
        /// as the voice goes: the light widens by filling outwards, with no step in between.
        let mask = CALayer()
        let rest = CALayer()
        let full = CALayer()
        private let size: CGSize
        private let menuBar: CGFloat

        init?(size: CGSize, scale: CGFloat, menuBar: CGFloat, look: Look) {
            self.size = size
            self.menuBar = menuBar
            let bounds = CGRect(origin: .zero, size: size)
            for layer in [root, band, mask, rest, full] {
                layer.frame = bounds
                layer.contentsScale = 1
            }
            root.contentsScale = scale

            // A square big enough to cover the screen at any angle, turning about the centre
            // of the screen: a conic gradient seen through the band reads as colour drifting
            // along the edges. Drawn at half a point a pixel: a gradient this smooth looks
            // the same, and a full-resolution one held fifty megabytes in the window server.
            let diagonal = ceil(hypot(size.width, size.height))
            ring.type = .conic
            ring.startPoint = CGPoint(x: 0.5, y: 0.5)
            ring.endPoint = CGPoint(x: 0.5, y: 0)
            ring.bounds = CGRect(x: 0, y: 0, width: diagonal, height: diagonal)
            ring.position = CGPoint(x: bounds.midX, y: bounds.midY)
            ring.contentsScale = 0.5

            // One point a speck, kept sharp when drawn at the screen's resolution.
            let pad = CGFloat(EdgeGlowArt.grainShiftRange)
            grain.frame = bounds.insetBy(dx: -pad, dy: -pad)
            grain.contents = EdgeGlowArt.cachedGrain(for: size)
            grain.contentsScale = 1
            grain.magnificationFilter = .nearest

            mask.addSublayer(rest)
            mask.addSublayer(full)
            full.opacity = 0
            band.addSublayer(ring)
            band.addSublayer(grain)
            band.mask = mask
            root.addSublayer(band)
            root.opacity = 0
            guard apply(look) else { return nil }
        }

        /// Colours, shape and texture from a look, in place: a slider moved while the light is
        /// on screen changes it at once, without new windows.
        @discardableResult
        func apply(_ look: Look) -> Bool {
            guard let masks = EdgeGlowArt.masks(size: size, menuBar: menuBar, look: look) else { return false }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let colors = EdgeGlowArt.ring(warmth: look.warmth)
            ring.colors = colors
            ring.locations = (0..<colors.count).map { NSNumber(value: Double($0) / Double(colors.count - 1)) }
            rest.contents = masks.rest
            full.contents = masks.full
            grain.opacity = Float(look.texture)
            CATransaction.commit()
            return true
        }

        /// One frame: how bright overall, how bright the band, how far it has swollen, the
        /// colours at which angle, the grain where. Set without animation: this is called
        /// every frame, and each frame is its own.
        func frame(presence: Float, opacity: Float, swell: Float, angle: CGFloat, grainShift: CGPoint) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            root.opacity = presence
            band.opacity = opacity
            full.opacity = swell
            ring.setAffineTransform(CGAffineTransform(rotationAngle: angle))
            grain.position = CGPoint(x: size.width / 2 + grainShift.x, y: size.height / 2 + grainShift.y)
            CATransaction.commit()
        }
    }
}
