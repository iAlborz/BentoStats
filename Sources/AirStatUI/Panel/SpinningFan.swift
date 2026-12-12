import SwiftUI
import AppKit
import QuartzCore

/// A fan's blades, curved, turning at a pace set by how fast the real fan is running,
/// still when the fan is stopped.
///
/// The blades themselves never turn fast: a fast turn at the display's frame rate is a
/// jump from frame to frame, and near a blade's width per frame they seem to stand still
/// or turn backwards. They drift, and how fast the fan is going is in how far each blade
/// smears behind it and, from 30%, in speed lines that do turn fast, being long smooth
/// arcs that do not jump.
///
/// The blades turn anticlockwise. A Mac's two fans are drawn as each other's reflection:
/// the second one's blades curve the other way, and it turns clockwise.
///
/// Drawn at whatever size it is given, in the proportions of MacBook mode's fan.
struct SpinningFan: View {
    /// 0...1, idle to flat out.
    let fraction: Double
    let isSpinning: Bool
    var isMirrored = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The pace, in sixths, so a fan that wavers by a few RPM keeps its pace.
    private var pace: Double {
        (min(max(fraction, 0), 1) * 6).rounded() / 6
    }

    /// How many speed lines show: none below 30% of full speed, one there, and one more
    /// for each further step of the way, all of them flat out.
    private var streaks: Int {
        let speed = min(max(fraction, 0), 1)
        guard speed >= 0.3 else { return 0 }
        let steps = Double(FanRotorView.streaks.count - 1)
        return 1 + Int(((speed - 0.3) / 0.7 * steps).rounded())
    }

    var body: some View {
        let turns = isSpinning && !reduceMotion
        FanRotor(pace: turns ? pace : nil, streaks: turns ? streaks : 0, isMirrored: isMirrored)
    }
}

private struct FanRotor: NSViewRepresentable {
    /// Idle to flat out, 0...1; nil when the fan is still.
    let pace: Double?
    let streaks: Int
    let isMirrored: Bool

    func makeNSView(context: Context) -> FanRotorView { FanRotorView() }

    func updateNSView(_ view: FanRotorView, context: Context) {
        view.show(pace: pace, streaks: streaks, isMirrored: isMirrored)
    }
}

/// The rotor as two pictures Core Animation turns: the blades with their smear, and the
/// speed lines.
///
/// It was a stack of SwiftUI shapes turned by a SwiftUI animation, which is stepped on
/// the main thread: every time the panel took in a new sample, some 8 ms of work on a
/// display that draws a frame every 8.3, the fan missed a frame. A `CAAnimation` runs in
/// the window server, whatever the app is doing, at the display's own rate. And two
/// bitmaps are two textures to turn, where the shapes were eighteen layers, each with a
/// backing store the size of the fan.
final class FanRotorView: NSView {
    /// The reflection, for a Mac's second fan: it turns the pictures and their turning round.
    private let rotor = CALayer()
    private let blades = CALayer()
    private let lines = CALayer()

    private var pace: Double?
    private var streakCount = 0
    private var isMirrored = false
    /// The size the pictures were last drawn for, in pixels.
    private var drawnPixels = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        rotor.addSublayer(blades)
        rotor.addSublayer(lines)
        layer?.addSublayer(rotor)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    /// A picture, not a control: the pointer is the card's under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(pace: Double?, streaks: Int, isMirrored: Bool) {
        let paceChanged = pace != self.pace
        let streaksChanged = streaks != streakCount
        self.pace = pace
        streakCount = streaks
        if isMirrored != self.isMirrored {
            self.isMirrored = isMirrored
            needsLayout = true
        }
        // Before the first layout there is no size to draw at; `layout` does all of this.
        guard drawnPixels > 0 else { return }
        if paceChanged { draw(blades, fading: true, bladesPicture) }
        if streaksChanged { draw(lines, fading: true, linesPicture) }
        // An animation can be dropped while the window is away, so one that should be
        // running and is not is started again.
        if paceChanged || (pace != nil && blades.animation(forKey: Self.spin) == nil) { turn() }
    }

    override func layout() {
        super.layout()
        arrange()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        arrange()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, drawnPixels > 0 { turn() }
    }

    private var side: CGFloat { min(bounds.width, bounds.height) }
    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func arrange() {
        guard side > 0 else { return }
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rotor.bounds = square
        rotor.position = centre
        rotor.transform = isMirrored ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        for layer in [blades, lines] {
            layer.bounds = square
            layer.position = CGPoint(x: side / 2, y: side / 2)
            layer.contentsScale = scale
        }
        CATransaction.commit()
        let pixels = Int((side * scale).rounded(.up))
        guard pixels != drawnPixels else { return }
        drawnPixels = pixels
        draw(blades, fading: false, bladesPicture)
        draw(lines, fading: false, linesPicture)
        turn()
    }

    // MARK: Turning

    private static let spin = "spin"

    /// Seconds per turn: the blades' slow, from 4.5 at idle to 2 flat out, a few degrees
    /// a frame at most; the speed lines' fast, from 1.8 to 0.4.
    private func turn() {
        turn(blades, period: pace.map { 4.5 - 2.5 * $0 })
        turn(lines, period: pace.map { 1.8 - 1.4 * $0 })
    }

    /// Carries on from the angle the layer has reached, so a change of pace is a change
    /// of pace and not a jump back to where it started.
    private func turn(_ layer: CALayer, period: Double?) {
        let key = "transform.rotation.z"
        let reached = (layer.presentation() ?? layer).value(forKeyPath: key) as? Double ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: Self.spin)
        layer.setValue(reached.truncatingRemainder(dividingBy: 2 * .pi), forKeyPath: key)
        CATransaction.commit()
        guard let period, window != nil else { return }
        let animation = CABasicAnimation(keyPath: key)
        // Anticlockwise, which in a layer's coordinates, y up, is the positive way round.
        animation.byValue = 2 * Double.pi
        animation.duration = period
        animation.repeatCount = .infinity
        layer.add(animation, forKey: Self.spin)
    }

    // MARK: Pictures

    /// A new picture fades in over the old, so a fan that wavers across a step does not
    /// blink a speed line on and off.
    private func draw(_ layer: CALayer, fading: Bool, _ picture: (CGContext, CGFloat) -> Void) {
        guard drawnPixels > 0,
              let context = CGContext(data: nil, width: drawnPixels, height: drawnPixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // SwiftUI's coordinates, y down, in points: these are the shapes it used to draw.
        let pixelsPerPoint = CGFloat(drawnPixels) / side
        context.translateBy(x: 0, y: CGFloat(drawnPixels))
        context.scaleBy(x: pixelsPerPoint, y: -pixelsPerPoint)
        picture(context, side)
        if fading {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.4
            layer.add(fade, forKey: "contents")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = context.makeImage()
        CATransaction.commit()
    }

    /// The blades were drawn for a fan this many points across; everything is in
    /// proportion to it.
    private static let designSide: CGFloat = 114
    private static let bladeCount = 23
    /// Copies of the blades trailing each one, fading: a third of the way to the next
    /// blade at idle, all the way flat out, where the blades run together into a blur.
    private static let trails = 10

    private func bladesPicture(_ context: CGContext, _ side: CGFloat) {
        let unit = side / Self.designSide
        let centre = CGPoint(x: side / 2, y: side / 2)
        let path = Self.bladesPath(side: side)
        if let pace {
            let smear = 2 * Double.pi / Double(Self.bladeCount) * min(0.35 + 0.65 * pace, 1)
            for trail in 1...Self.trails {
                let along = Double(trail) / Double(Self.trails)
                context.saveGState()
                context.translateBy(x: centre.x, y: centre.y)
                context.rotate(by: smear * along)
                context.translateBy(x: -centre.x, y: -centre.y)
                context.addPath(path)
                context.setFillColor(CGColor(gray: 1, alpha: 0.38 * (1 - along) * 0.6))
                context.fillPath()
                context.restoreGState()
            }
        }
        context.addPath(path)
        context.setFillColor(CGColor(gray: 1, alpha: 0.38))
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.15))
        context.setLineWidth(0.5 * unit)
        context.strokePath()
        // The hub, which is round and so looks the same however far it has turned.
        let hub = CGRect(x: centre.x - 17 * unit, y: centre.y - 17 * unit, width: 34 * unit, height: 34 * unit)
        context.setFillColor(CGColor(gray: 0.35, alpha: 1))
        context.fillEllipse(in: hub)
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.25))
        context.setLineWidth(unit)
        context.strokeEllipse(in: hub.insetBy(dx: unit / 2, dy: unit / 2))
    }

    private static func bladesPath(side: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let centre = CGPoint(x: side / 2, y: side / 2)
        let outer = side / 2
        let inner = 18 * side / designSide
        for index in 0..<bladeCount {
            let a = Double(index) / Double(bladeCount) * 2 * .pi
            let sweep = 0.38
            func point(_ radius: CGFloat, _ angle: Double) -> CGPoint {
                CGPoint(x: centre.x + radius * CGFloat(cos(angle)), y: centre.y + radius * CGFloat(sin(angle)))
            }
            path.move(to: point(inner, a))
            path.addQuadCurve(to: point(outer, a + sweep), control: point(outer * 0.62, a + sweep * 0.15))
            path.addLine(to: point(outer, a + sweep + 0.07))
            path.addQuadCurve(to: point(inner, a + 0.1), control: point(outer * 0.6, a + sweep * 0.3))
            path.closeSubpath()
        }
        return path
    }

    /// A speed line: an arc round the fan's middle, bright where it leads and faint at its
    /// tail, as a cartoon draws something spinning fast. `radius` is of the fan's own;
    /// the angles are degrees clockwise from three o'clock.
    struct Streak {
        let radius: CGFloat
        let start: Double
        let sweep: Double
    }

    /// At different radii and lengths, in the order they appear: each next one where the
    /// ones before leave the most room.
    static let streaks = [Streak(radius: 0.9, start: 15, sweep: 95),
                          Streak(radius: 0.72, start: 195, sweep: 80),
                          Streak(radius: 0.82, start: 105, sweep: 85),
                          Streak(radius: 0.64, start: 285, sweep: 70),
                          Streak(radius: 0.95, start: 240, sweep: 75),
                          Streak(radius: 0.58, start: 60, sweep: 65)]

    private func linesPicture(_ context: CGContext, _ side: CGFloat) {
        let unit = side / Self.designSide
        let centre = CGPoint(x: side / 2, y: side / 2)
        let width = 2.5 * unit
        // Each line is short strokes end to end, each a little fainter than the last.
        // Copied rather than painted over, so where two overlap they do not add up.
        context.setBlendMode(.copy)
        context.setLineWidth(width)
        context.setLineCap(.butt)
        let pieces = 48
        for streak in Self.streaks.prefix(streakCount) {
            let radius = side / 2 * streak.radius
            func point(_ degrees: Double) -> CGPoint {
                let angle = degrees * .pi / 180
                return CGPoint(x: centre.x + radius * CGFloat(cos(angle)), y: centre.y + radius * CGFloat(sin(angle)))
            }
            for piece in (0..<pieces).reversed() {
                let from = streak.start + streak.sweep * Double(piece) / Double(pieces)
                let to = streak.start + streak.sweep * (Double(piece) + 1.2) / Double(pieces)
                context.move(to: point(from))
                context.addLine(to: point(to))
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.85 * (1 - Double(piece) / Double(pieces))))
                context.strokePath()
            }
            // Its leading end is round.
            let tip = point(streak.start)
            context.setFillColor(CGColor(gray: 1, alpha: 0.85))
            context.fillEllipse(in: CGRect(x: tip.x - width / 2, y: tip.y - width / 2, width: width, height: width))
        }
    }
}
