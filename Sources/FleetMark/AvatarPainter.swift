import CoreGraphics
import Foundation

/// **The soft matte look of an avatar, painted with CoreGraphics** (the demo's `paintBody` and `draw`): the body as a
/// closed Catmull-Rom curve through its outline points, filled with a vertical gradient from its colour mixed 6% to
/// white to its colour mixed 12% to black; inside it, a soft shade at the lower edges and a soft light at the upper
/// edges (each the shadow of the shape's outside, cut to the shape), a soft white spot at the upper left, and a fine
/// grain from 48 pt. No outline, no shadow under it, no tile. Then the eyes: a dark oval each with one small white
/// light from 40 pt, an upper lid in the body's colour, or a curve while they are closed.
///
/// Both apps paint with this, the Mac's layers and the iPhone's, into a bitmap of their own whose drawing space is the
/// square's points with y going down (`context(side:scale:)`).
public enum AvatarPainter {
    /// **How many bodies were painted**, by every caller: a view test reads it, to see that a new state of another
    /// agent paints no avatar again.
    public static let paints = Counter()

    public final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        public var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        func add() { lock.lock(); value += 1; lock.unlock() }
    }

    /// A bitmap for a square of `side` points at `scale` pixels per point, with its drawing space in points and y going
    /// down, clear.
    public static func context(side: Double, scale: Double) -> CGContext? { context(width: side, height: side, scale: scale) }

    /// A bitmap of `width` by `height` points, as `context(side:scale:)`.
    public static func context(width: Double, height: Double, scale: Double) -> CGContext? {
        let wide = max(1, Int((width * scale).rounded())), pixels = max(1, Int((height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: wide, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(pixels))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        context.interpolationQuality = .high
        return context
    }

    /// The body's outline: a closed Catmull-Rom curve through the points.
    public static func path(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath(), n = points.count
        guard n > 2 else { return path }
        for i in 0..<n {
            let p0 = points[(i + n - 1) % n], p1 = points[i], p2 = points[(i + 1) % n], p3 = points[(i + 2) % n]
            if i == 0 { path.move(to: p1) }
            path.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                          control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        path.closeSubpath()
        return path
    }

    /// **The body of a pose**, in the context's points. `scale` is the context's pixels per point, for the shadows,
    /// which CoreGraphics measures in pixels. `moved`: with the work motion (a still picture); a layer that moves the
    /// whole avatar paints it without.
    public static func paintBody(_ pose: AvatarPose, in context: CGContext, scale: Double, moved: Bool = false) {
        paints.add()
        let size = pose.size
        context.saveGState()
        defer { context.restoreGState() }
        if moved { context.concatenate(pose.transform) }
        let path = path(pose.outline), box = pose.bounds
        guard box.width > 0, box.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let fill = CGGradient(colorsSpace: space, colors: [pose.top.cgColor(), pose.bottom.cgColor()] as CFArray,
                                    locations: [0, 1]) else { return }
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(fill, start: CGPoint(x: 0, y: box.minY), end: CGPoint(x: 0, y: box.maxY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // The soft shade at the lower edges and the soft light along the upper edges: the shadow of everything outside
        // the shape, cut to the shape. A shadow's offset and blur are in the bitmap's pixels, where y goes up.
        let outside = CGMutablePath()
        outside.addRect(CGRect(x: -size, y: -size, width: 3 * size, height: 3 * size))
        outside.addPath(path)
        let pixels = scale
        for (colour, blur, dx, dy) in [(AvatarColour.black.cgColor(alpha: 0.34), 0.11, 0.02, 0.06),
                                       (AvatarColour.white.cgColor(alpha: 0.2), 0.07, -0.015, -0.035)] {
            context.saveGState()
            context.setShadow(offset: CGSize(width: size * dx * pixels, height: -size * dy * pixels),
                              blur: size * blur * pixels * shadowBlur, color: colour)
            context.setFillColor(AvatarColour.black.cgColor())
            context.addPath(outside)
            context.fillPath(using: .evenOdd)
            context.restoreGState()
        }
        // The soft white spot at the upper left.
        let spot = CGPoint(x: box.minX + box.width * 0.33, y: box.minY + box.height * 0.24)
        if let light = CGGradient(colorsSpace: space, colors: [AvatarColour.white.cgColor(alpha: 0.1),
                                                               AvatarColour.white.cgColor(alpha: 0)] as CFArray,
                                  locations: [0, 1]) {
            context.drawRadialGradient(light, startCenter: spot, startRadius: 0, endCenter: spot,
                                       endRadius: max(box.width, box.height) * 0.6, options: [])
        }
        // The fine grain of the matte surface, from 48 pt.
        if size >= 48, let grain {
            context.setAlpha(0.06)
            context.setBlendMode(.overlay)
            context.draw(grain, in: CGRect(x: 0, y: 0, width: 96, height: 96), byTiling: true)
        }
    }

    /// **CoreGraphics' blur for a canvas's**: a canvas's `shadowBlur` is twice the Gaussian's deviation, and
    /// CoreGraphics' blur gives the same softness at this share of it (measured beside the demo in Chrome).
    static let shadowBlur = 1.0

    /// **The eyes of a pose**, in the context's points. `moved`: with the work motion, as `paintBody`.
    public static func paintEyes(_ pose: AvatarPose, in context: CGContext, moved: Bool = false) {
        context.saveGState()
        defer { context.restoreGState() }
        if moved { context.concatenate(pose.transform) }
        let ink = AvatarColour.ink.cgColor()
        for eye in pose.eyes {
            context.saveGState()
            context.translateBy(x: eye.centre.x, y: eye.centre.y)
            context.rotate(by: eye.turn)
            let rx = eye.width
            if let closed = eye.closed {
                let a = rx * 0.95
                context.beginPath()
                if closed == .happy {
                    context.move(to: CGPoint(x: -a, y: a * 0.25))
                    context.addQuadCurve(to: CGPoint(x: a, y: a * 0.25), control: CGPoint(x: 0, y: -a * 0.9))
                } else {
                    context.move(to: CGPoint(x: -a, y: -a * 0.1))
                    context.addQuadCurve(to: CGPoint(x: a, y: -a * 0.1), control: CGPoint(x: 0, y: a * 0.75))
                }
                context.setStrokeColor(ink)
                context.setLineWidth(max(rx * 0.42, 1.1))
                context.setLineCap(.round)
                context.strokePath()
                context.restoreGState()
                continue
            }
            // a little longer along the way it moves fast, with the same area
            context.rotate(by: eye.stretchAngle)
            context.scaleBy(x: 1 + eye.stretch, y: 1 / (1 + eye.stretch))
            context.rotate(by: -eye.stretchAngle)
            let ry = eye.height, oval = CGRect(x: -rx, y: -ry, width: 2 * rx, height: 2 * ry)
            context.setFillColor(ink)
            context.fillEllipse(in: oval)
            context.addEllipse(in: oval)
            context.clip()
            if eye.light {
                context.setFillColor(AvatarColour.white.cgColor(alpha: 0.92))
                context.fillEllipse(in: CGRect(x: -rx * 0.32 - rx * 0.28, y: -ry * 0.38 - rx * 0.28, width: rx * 0.56,
                                               height: rx * 0.56))
            }
            if eye.lid > 0.01 {
                context.rotate(by: eye.lidSlope)
                context.setFillColor(eye.lidColour.cgColor())
                context.fill(CGRect(x: -rx * 2, y: -ry - rx * 2, width: rx * 4, height: rx * 2 + eye.lid * 2 * ry))
            }
            context.restoreGState()
        }
    }

    /// **A still picture of a pose**: its body and its eyes with its work motion, at `scale` pixels per point.
    public static func image(_ pose: AvatarPose, scale: Double) -> CGImage? {
        guard let context = context(side: pose.size, scale: scale) else { return nil }
        paintBody(pose, in: context, scale: scale, moved: true)
        paintEyes(pose, in: context, moved: true)
        return context.makeImage()
    }

    /// The grain: 96 by 96 greys from 110 to 200, from the demo's random numbers with the seed 7.
    static let grain: CGImage? = {
        var random = AvatarRandom(seed: 7)
        var bytes = [UInt8](repeating: 255, count: 96 * 96 * 4)
        for pixel in 0..<(96 * 96) {
            let grey = UInt8((110 + random.next() * 90).rounded(.toNearestOrEven))
            bytes[pixel * 4] = grey; bytes[pixel * 4 + 1] = grey; bytes[pixel * 4 + 2] = grey
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: 96, height: 96, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 96 * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()
}
