import SwiftUI

/// The start screen's show: a sketch draws itself on a blueprint floor, a glowing point prints it up layer by
/// layer, the finished part turns slowly in studio light, then the next one begins.
///
/// Drawn with a SwiftUI `Canvas` and a few lines of projection maths instead of the 3D engine: the start screen
/// must appear at once, before Metal and the geometry kernel are warm, and it must never be the thing that fails.
/// Everything is a pure function of time, so any moment can be rendered as a still picture (see the lookbook).
enum LaunchShow {
    static let blueprint = Color(red: 0.72, green: 0.84, blue: 1.0)
    static let hot = Color(red: 1.0, green: 0.56, blue: 0.18)

    // MARK: Timing (seconds within one part)

    static let period = 9.6
    static let sketchEnd = 1.9
    static let printStart = 2.1
    static let printEnd = 5.0
    static let leave = 8.9
    /// A moment worth a still picture: the part is finished and nicely turned.
    static let still = 6.4

    static func ease(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t * t * (3 - 2 * t)
    }

    static func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double { ease((t - a) / (b - a)) }

    // MARK: Parts

    struct Part {
        var outline: [CGPoint]
        var holes: [[CGPoint]]
        var height: Double
        var layers: Int
        /// Size shown while sketching, measured across the outline.
        var width: Double
        var label: String
    }

    static let parts: [Part] = [gear, coaster, bracket, plate]

    private static let gear: Part = {
        let teeth = 16, root = 40.0, tip = 50.0
        var p: [CGPoint] = []
        for i in 0..<teeth {
            let a = Double(i) / Double(teeth) * 2 * .pi, w = 2 * .pi / Double(teeth)
            // One tooth: up the flank, a softened tip, down, and a round valley.
            for (f, r) in [(0.0, root), (0.13, root + 0.6), (0.24, tip - 1.4), (0.29, tip), (0.51, tip), (0.56, tip - 1.4), (0.67, root + 0.6), (0.80, root)] {
                p.append(CGPoint(x: cos(a + f * w) * r, y: sin(a + f * w) * r))
            }
        }
        var holes = [circle(0, 0, 9, 40)]
        for k in 0..<6 {
            let a = Double(k) / 6 * 2 * .pi + 0.26
            holes.append(circle(cos(a) * 25, sin(a) * 25, 7, 28))
        }
        return Part(outline: p, holes: holes, height: 17, layers: 12, width: 100, label: "⌀ 100")
    }()

    private static let coaster: Part = {
        var holes: [[CGPoint]] = []
        let pitch = 17.5
        for q in -2...2 {
            for r in -2...2 where abs(q + r) <= 2 {
                let x = pitch * (Double(q) + Double(r) / 2), y = pitch * Double(r) * 0.8660254
                holes.append(rounded(regular(6, radius: 8.6, turn: .pi / 6, at: CGPoint(x: x, y: y)), radius: 1.6, steps: 2))
            }
        }
        return Part(outline: rounded(regular(6, radius: 56, turn: 0, at: .zero), radius: 9, steps: 7),
                    holes: holes, height: 11, layers: 8, width: 112, label: "112")
    }()

    private static let bracket: Part = {
        let l: [CGPoint] = [CGPoint(x: -44, y: -44), CGPoint(x: 46, y: -44), CGPoint(x: 46, y: -14), CGPoint(x: -14, y: -14),
                            CGPoint(x: -14, y: 46), CGPoint(x: -44, y: 46)]
        let radii: [Double] = [15, 13, 13, 20, 13, 13]
        return Part(outline: rounded(l, radii: radii, steps: 8),
                    holes: [circle(31, -29, 6, 30), circle(-29, 31, 6, 30), circle(-27, -27, 8, 32)],
                    height: 24, layers: 15, width: 90, label: "90")
    }()

    private static let plate: Part = {
        let r = [CGPoint(x: -56, y: -34), CGPoint(x: 56, y: -34), CGPoint(x: 56, y: 34), CGPoint(x: -56, y: 34)]
        let slot = [CGPoint(x: -26, y: -11), CGPoint(x: 26, y: -11), CGPoint(x: 26, y: 11), CGPoint(x: -26, y: 11)]
        var holes = [rounded(slot, radius: 10.5, steps: 9)]
        for (x, y) in [(-43.0, -21.0), (43, -21), (43, 21), (-43, 21)] { holes.append(circle(x, y, 5.5, 26)) }
        return Part(outline: rounded(r, radius: 15, steps: 8), holes: holes, height: 16, layers: 11, width: 112, label: "112 × 68")
    }()

    private static func circle(_ x: Double, _ y: Double, _ r: Double, _ n: Int) -> [CGPoint] {
        (0..<n).map { CGPoint(x: x + cos(Double($0) / Double(n) * 2 * .pi) * r, y: y + sin(Double($0) / Double(n) * 2 * .pi) * r) }
    }

    private static func regular(_ n: Int, radius: Double, turn: Double, at c: CGPoint) -> [CGPoint] {
        (0..<n).map { CGPoint(x: c.x + cos(Double($0) / Double(n) * 2 * .pi + turn) * radius, y: c.y + sin(Double($0) / Double(n) * 2 * .pi + turn) * radius) }
    }

    private static func rounded(_ p: [CGPoint], radius: Double, steps: Int) -> [CGPoint] {
        rounded(p, radii: [Double](repeating: radius, count: p.count), steps: steps)
    }

    /// Replaces every corner of a counter-clockwise polygon with an arc.
    private static func rounded(_ p: [CGPoint], radii: [Double], steps: Int) -> [CGPoint] {
        var out: [CGPoint] = []
        for i in p.indices {
            let a = p[(i + p.count - 1) % p.count], b = p[i], c = p[(i + 1) % p.count]
            var u = CGPoint(x: a.x - b.x, y: a.y - b.y), v = CGPoint(x: c.x - b.x, y: c.y - b.y)
            let lu = hypot(u.x, u.y), lv = hypot(v.x, v.y)
            u = CGPoint(x: u.x / lu, y: u.y / lu); v = CGPoint(x: v.x / lv, y: v.y / lv)
            let half = acos(min(max(u.x * v.x + u.y * v.y, -1), 1)) / 2
            let t = min(radii[i] / tan(half), min(lu, lv) * 0.49), r = t * tan(half)
            let m = CGPoint(x: u.x + v.x, y: u.y + v.y), lm = hypot(m.x, m.y)
            let centre = CGPoint(x: b.x + m.x / lm * r / sin(half), y: b.y + m.y / lm * r / sin(half))
            let s = CGPoint(x: b.x + u.x * t, y: b.y + u.y * t), e = CGPoint(x: b.x + v.x * t, y: b.y + v.y * t)
            let a0 = atan2(s.y - centre.y, s.x - centre.x)
            var sweep = atan2(e.y - centre.y, e.x - centre.x) - a0
            while sweep > .pi { sweep -= 2 * .pi }
            while sweep < -.pi { sweep += 2 * .pi }
            for k in 0...steps {
                let q = a0 + sweep * Double(k) / Double(steps)
                out.append(CGPoint(x: centre.x + cos(q) * r, y: centre.y + sin(q) * r))
            }
        }
        return out
    }

    // MARK: Camera

    /// A slow turntable camera. It starts almost straight above the drawing and sinks to a studio angle as the part grows.
    struct Eye {
        var yaw: Double, pitch: Double, scale: Double, centre: CGPoint, lift: Double
        private let cy, sy, cp, sp: Double
        static let distance = 330.0

        init(yaw: Double, pitch: Double, scale: Double, centre: CGPoint, lift: Double) {
            self.yaw = yaw; self.pitch = pitch; self.scale = scale; self.centre = centre; self.lift = lift
            cy = cos(yaw); sy = sin(yaw); cp = cos(pitch); sp = sin(pitch)
        }

        func point(_ p: CGPoint, _ z: Double) -> CGPoint {
            let x = p.x * cy - p.y * sy, y = p.x * sy + p.y * cy, h = z - lift
            let up = y * sp + h * cp, away = y * cp - h * sp
            let k = scale * Eye.distance / (Eye.distance + away)
            return CGPoint(x: centre.x + x * k, y: centre.y - up * k)
        }

        /// How far a point of the ground plane is from the viewer (for drawing far things first).
        func depth(_ p: CGPoint) -> Double { p.x * sy + p.y * cy }
        /// A wall's outward normal, turned into the camera's frame (x: right, y: away).
        func turn(_ n: CGPoint) -> CGPoint { CGPoint(x: n.x * cy - n.y * sy, y: n.x * sy + n.y * cy) }
    }

    // MARK: Drawing

    /// Draws the moment `time` (seconds since the show began) into `size`.
    static func draw(_ context: GraphicsContext, size: CGSize, time: Double, floor: Bool = true) {
        let t = max(time, 0)
        let index = Int(t / period)
        let part = parts[index % parts.count]
        let s = t - Double(index) * period
        let appear = ramp(s, 0, 0.5), leaving = ramp(s, leave, period)
        let visible = appear * (1 - leaving)
        let raised = ramp(s, printStart, printEnd)
        let settle = ramp(s, 0.3, printEnd)
        let eye = Eye(yaw: 0.55 + t * 0.17,
                      pitch: 1.18 - 0.60 * settle,
                      scale: min(size.width, size.height * 1.25) / 172 * (0.94 + 0.06 * settle + 0.05 * leaving),
                      centre: CGPoint(x: size.width / 2, y: size.height * 0.54),
                      lift: part.height * 0.5 * raised)

        if floor { drawFloor(context, eye: eye, size: size) }
        guard visible > 0.001 else { return }
        var ctx = context
        ctx.opacity = visible

        let line = max(size.width / 420, 0.9)
        let height = printedHeight(part, raised)
        if height > 0 { drawShadow(ctx, part, eye, height: height, size: size) }
        drawSketch(ctx, part, eye, s: s, raised: raised, line: line)
        if height > 0 { drawBody(ctx, part, eye, height: height, s: s, raised: raised, line: line) }
        drawLabel(ctx, part, eye, s: s, size: size, line: line)
    }

    /// The part grows layer by layer, each one easing into the next instead of a plain ramp.
    private static func printedHeight(_ part: Part, _ raised: Double) -> Double {
        let l = raised * Double(part.layers), whole = l.rounded(.down)
        return min((whole + ease(l - whole)) / Double(part.layers), 1) * part.height
    }

    /// The blueprint floor: fine lines that fade out around the part.
    private static func drawFloor(_ context: GraphicsContext, eye: Eye, size: CGSize) {
        let step = 20.0, n = 11, cut = 16
        var bins = [Path](repeating: Path(), count: 6)
        func add(_ a: CGPoint, _ b: CGPoint) {
            for k in 0..<cut {
                let u = Double(k) / Double(cut), v = Double(k + 1) / Double(cut)
                let p = CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u)
                let q = CGPoint(x: a.x + (b.x - a.x) * v, y: a.y + (b.y - a.y) * v)
                let r = hypot((p.x + q.x) / 2, (p.y + q.y) / 2) / (Double(n) * step)
                let level = Int((1 - r) * 6)
                guard level > 0 else { continue }
                bins[min(level, 5)].move(to: eye.point(p, 0))
                bins[min(level, 5)].addLine(to: eye.point(q, 0))
            }
        }
        let e = Double(n) * step
        for i in -n...n {
            let c = Double(i) * step
            add(CGPoint(x: c, y: -e), CGPoint(x: c, y: e))
            add(CGPoint(x: -e, y: c), CGPoint(x: e, y: c))
        }
        for (i, p) in bins.enumerated() where i > 0 {
            context.stroke(p, with: .color(blueprint.opacity(0.045 * Double(i))), lineWidth: max(size.width / 900, 0.5))
        }
    }

    private static func path(_ pts: [CGPoint], _ eye: Eye, _ z: Double, closed: Bool = true) -> Path {
        var p = Path()
        for (i, q) in pts.enumerated() { i == 0 ? p.move(to: eye.point(q, z)) : p.addLine(to: eye.point(q, z)) }
        if closed { p.closeSubpath() }
        return p
    }

    private static func drawShadow(_ context: GraphicsContext, _ part: Part, _ eye: Eye, height: Double, size: CGSize) {
        let grow = height / part.height
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: size.width * (0.012 + 0.016 * grow)))
            // The light comes from the upper left, so the shadow falls to the lower right of the screen.
            let away = CGPoint(x: height * 0.55, y: -height * 0.35), c = cos(-eye.yaw), s = sin(-eye.yaw)
            let d = CGPoint(x: away.x * c - away.y * s, y: away.x * s + away.y * c)
            layer.fill(path(part.outline.map { CGPoint(x: $0.x * 1.03 + d.x, y: $0.y * 1.03 + d.y) }, eye, 0),
                       with: .color(Color(red: 0.01, green: 0.05, blue: 0.20).opacity(0.55 * grow)))
        }
    }

    /// The drawing on the floor: every curve traces itself, with a bright tip.
    private static func drawSketch(_ context: GraphicsContext, _ part: Part, _ eye: Eye, s: Double, raised: Double, line: Double) {
        let fade = 1 - 0.75 * raised
        for (i, loop) in ([part.outline] + part.holes).enumerated() {
            let delay = i == 0 ? 0.1 : 0.55 + 0.5 * Double(i) / Double(part.holes.count + 1)
            let done = ramp(s, delay, i == 0 ? 1.45 : delay + 0.75)
            guard done > 0 else { continue }
            let whole = path(loop, eye, 0)
            let drawn = done >= 1 ? whole : whole.trimmedPath(from: 0, to: done)
            context.stroke(drawn, with: .color(blueprint.opacity(0.95 * fade)), style: StrokeStyle(lineWidth: line * 1.3, lineCap: .round, lineJoin: .round))
            if done < 1, let tip = drawn.currentPoint { glow(context, at: tip, radius: line * 7, strength: 0.9) }
        }
    }

    private static func drawBody(_ context: GraphicsContext, _ part: Part, _ eye: Eye, height: Double, s: Double, raised: Double, line: Double) {
        let printing = raised < 1
        let cooling = printing ? 1.0 : 1 - ramp(s, printEnd, printEnd + 0.9)
        let closing = ramp(s, printEnd - 0.5, printEnd + 0.35)   // the top layer closes over the infill
        let top = path(part.outline, eye, height)
        var face = top
        for h in part.holes { face.addPath(path(h, eye, height)) }

        walls(context, part.outline, eye, height: height, part: part, inward: false, line: line)
        // Inside the openings: the floor, then the far walls. After the outer walls, or a tooth at the back would show through.
        for h in part.holes {
            var inner = context
            inner.clip(to: path(h, eye, height))
            inner.fill(path(h, eye, height), with: .color(Color(red: 0.07, green: 0.18, blue: 0.50)))
            walls(inner, h, eye, height: height, part: part, inward: true, line: line)
        }

        // Top face: soft light sweeping over it while the part turns.
        let box = top.boundingRect
        let sweep = 0.5 + 0.35 * sin(eye.yaw * 1.4)
        let lit = Gradient(stops: [.init(color: Color(red: 0.80, green: 0.88, blue: 1.0), location: 0),
                                   .init(color: .white, location: sweep),
                                   .init(color: Color(red: 0.72, green: 0.83, blue: 0.99), location: 1)])
        context.fill(face, with: .linearGradient(lit, startPoint: CGPoint(x: box.minX, y: box.minY), endPoint: CGPoint(x: box.maxX, y: box.maxY)),
                     style: FillStyle(eoFill: true))
        if closing < 1 {
            // Not closed yet: the inside shows its infill.
            var inside = context
            inside.opacity *= 1 - closing
            inside.fill(face, with: .color(Color(red: 0.24, green: 0.41, blue: 0.80)), style: FillStyle(eoFill: true))
            inside.clip(to: face, style: FillStyle(eoFill: true))
            var infill = Path()
            for k in stride(from: -90.0, through: 90, by: 9) {
                infill.move(to: eye.point(CGPoint(x: k - 60, y: -60), height)); infill.addLine(to: eye.point(CGPoint(x: k + 60, y: 60), height))
                infill.move(to: eye.point(CGPoint(x: k + 60, y: -60), height)); infill.addLine(to: eye.point(CGPoint(x: k - 60, y: 60), height))
            }
            inside.stroke(infill, with: .color(.white.opacity(0.38)), lineWidth: line * 1.1)
        }
        context.stroke(face, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: line * 0.8, lineJoin: .round))

        guard cooling > 0 else { return }
        // The fresh layer glows and cools down; the light point runs round the contour, a few laps in all.
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: line * 5))
            layer.stroke(face, with: .color(hot.opacity(0.55 * cooling)), lineWidth: line * 5)
        }
        context.stroke(face, with: .color(hot.opacity(0.85 * cooling)), style: StrokeStyle(lineWidth: line * 1.4, lineJoin: .round))
        if printing {
            let lap = (raised * 5).truncatingRemainder(dividingBy: 1), tail = 0.16
            for (from, to) in lap >= tail ? [(lap - tail, lap)] : [(0, lap), (1 - tail + lap, 1)] {
                context.stroke(top.trimmedPath(from: from, to: to), with: .color(Color(red: 1, green: 0.90, blue: 0.70)),
                               style: StrokeStyle(lineWidth: line * 2.2, lineCap: .round, lineJoin: .round))
            }
            if let p = top.trimmedPath(from: 0, to: max(lap, 0.001)).currentPoint { glow(context, at: p, radius: line * 15, strength: 1, warm: true) }
        }
    }

    /// Upright walls that face the viewer, far ones first, each shaded by its direction, with fine layer lines.
    private static func walls(_ context: GraphicsContext, _ loop: [CGPoint], _ eye: Eye, height: Double, part: Part, inward: Bool, line: Double) {
        struct Wall { var a: CGPoint, b: CGPoint, light: Double, depth: Double }
        var list: [Wall] = []
        for i in loop.indices {
            let a = loop[i], b = loop[(i + 1) % loop.count]
            let len = hypot(b.x - a.x, b.y - a.y)
            guard len > 1e-6 else { continue }
            // Loops run counter-clockwise: the outward normal points right of the direction.
            var n = CGPoint(x: (b.y - a.y) / len, y: -(b.x - a.x) / len)
            if inward { n = CGPoint(x: -n.x, y: -n.y) }
            let v = eye.turn(n)
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            // Facing the viewer? With perspective the direction to the eye changes a little across the part.
            let m = eye.turn(mid)
            guard v.x * (0 - m.x) + v.y * (-Eye.distance * cos(eye.pitch) - m.y) > 0 else { continue }
            let key = max(0, v.x * -0.62 + v.y * -0.50), rim = max(0, v.x * 0.9) * 0.22
            list.append(Wall(a: a, b: b, light: min(0.16 + key * 1.02 + rim, 1), depth: eye.depth(mid)))
        }
        list.sort { $0.depth > $1.depth }
        let dark = (0.13, 0.27, 0.66), bright = (0.83, 0.91, 1.0)
        let grid = part.height / Double(part.layers)
        for w in list {
            var q = Path()
            let a0 = eye.point(w.a, 0), b0 = eye.point(w.b, 0), b1 = eye.point(w.b, height), a1 = eye.point(w.a, height)
            q.move(to: a0); q.addLine(to: b0); q.addLine(to: b1); q.addLine(to: a1); q.closeSubpath()
            func tone(_ l: Double) -> Color {
                Color(red: dark.0 + (bright.0 - dark.0) * l, green: dark.1 + (bright.1 - dark.1) * l, blue: dark.2 + (bright.2 - dark.2) * l)
            }
            let shading = GraphicsContext.Shading.linearGradient(Gradient(colors: [tone(w.light), tone(w.light * 0.62)]), startPoint: a1, endPoint: a0)
            context.fill(q, with: shading)
            context.stroke(q, with: shading, lineWidth: 0.7)   // closes the hairline gaps between neighbours
            var lines = Path()
            var z = grid
            while z < height - 0.05 {
                lines.move(to: eye.point(w.a, z)); lines.addLine(to: eye.point(w.b, z))
                z += grid
            }
            context.stroke(lines, with: .color(Color(red: 0.05, green: 0.14, blue: 0.42).opacity(0.13)), lineWidth: line * 0.55)
        }
    }

    /// The dimension under the drawing, like in the app.
    private static func drawLabel(_ context: GraphicsContext, _ part: Part, _ eye: Eye, s: Double, size: CGSize, line: Double) {
        let show = ramp(s, 1.0, 1.5) * (1 - ramp(s, printStart, printStart + 0.6))
        guard show > 0 else { return }
        var ctx = context
        ctx.opacity *= show
        // Along the camera's horizontal, so the text never turns away.
        let c = cos(-eye.yaw), si = sin(-eye.yaw)
        func ground(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * c - y * si, y: x * si + y * c) }
        let half = part.outline.map { abs(eye.turn($0).x) }.max() ?? 50, y = -(part.outline.map { -eye.turn($0).y }.max() ?? 50) - 13
        let reach = half * ramp(s, 1.0, 1.7)
        let a = eye.point(ground(-reach, y), 0), b = eye.point(ground(reach, y), 0), m = eye.point(ground(0, y), 0)
        var p = Path()
        p.move(to: a); p.addLine(to: b)
        for e in [a, b] { p.move(to: CGPoint(x: e.x, y: e.y - line * 4)); p.addLine(to: CGPoint(x: e.x, y: e.y + line * 4)) }
        ctx.stroke(p, with: .color(blueprint.opacity(0.8)), lineWidth: line * 0.9)
        let text = ctx.resolve(Text(verbatim: part.label).font(.system(size: max(size.width / 26, 9), weight: .semibold, design: .monospaced)).foregroundStyle(.white))
        let box = text.measure(in: size), pad = box.height * 0.35
        let chip = CGRect(x: m.x - box.width / 2 - pad * 1.4, y: m.y - box.height / 2 - pad * 0.5, width: box.width + pad * 2.8, height: box.height + pad)
        ctx.fill(Path(roundedRect: chip, cornerRadius: chip.height / 2), with: .color(Color(red: 0.10, green: 0.27, blue: 0.68)))
        ctx.draw(text, at: m)
    }

    private static func glow(_ context: GraphicsContext, at p: CGPoint, radius: Double, strength: Double, warm: Bool = false) {
        let outer = warm ? hot : blueprint
        context.fill(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)),
                     with: .radialGradient(Gradient(stops: [.init(color: .white.opacity(strength), location: 0), .init(color: outer.opacity(0.65 * strength), location: 0.16),
                                                            .init(color: outer.opacity(0.18 * strength), location: 0.45), .init(color: outer.opacity(0), location: 1)]),
                                           center: p, startRadius: 0, endRadius: radius))
    }
}

/// The moving part itself. With Reduce Motion it stands still, finished.
struct LaunchShowView: View {
    /// Fixed moment for still pictures; nil = play.
    var time: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var start = Date.now
    /// Off screen (a design is open on top) nothing needs to move.
    @State private var hidden = false

    var body: some View {
        Group {
            if let time {
                Canvas { c, size in LaunchShow.draw(c, size: size, time: time) }
            } else if reduceMotion {
                Canvas { c, size in LaunchShow.draw(c, size: size, time: LaunchShow.still) }
            } else {
                SwiftUI.TimelineView(.animation(minimumInterval: ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 / 30 : 1 / 60, paused: hidden || scenePhase == .background)) { line in
                    Canvas { c, size in LaunchShow.draw(c, size: size, time: line.date.timeIntervalSince(start)) }
                }
            }
        }
        .onAppear { hidden = false }
        .onDisappear { hidden = true }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// Deep Werk Blue with slow, barely visible currents of light.
struct LaunchBackdrop: View {
    var time: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var hidden = false

    var body: some View {
        gradient
            .onAppear { hidden = false }
            .onDisappear { hidden = true }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var gradient: some View {
        if let time {
            field(time)
        } else if reduceMotion {
            field(3)
        } else {
            SwiftUI.TimelineView(.animation(minimumInterval: 1 / 20, paused: hidden || scenePhase == .background)) { line in
                field(line.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000))
            }
        }
    }

    @ViewBuilder
    private func field(_ t: Double) -> some View {
        if #available(iOS 18, macOS 15, *) {
            let a = Float(sin(t * 0.23)) * 0.10, b = Float(cos(t * 0.19)) * 0.09, c = Float(sin(t * 0.31 + 1.4)) * 0.08
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5 + a, 0], [1, 0],
                [0, 0.45 + b], [0.5 + c, 0.42 + a], [1, 0.52 - b],
                [0, 1], [0.5 - b, 1], [1, 1],
            ], colors: [
                Color(red: 0.07, green: 0.19, blue: 0.52), Color(red: 0.13, green: 0.36, blue: 0.84), Color(red: 0.06, green: 0.16, blue: 0.47),
                Color(red: 0.10, green: 0.29, blue: 0.73), Color(red: 0.23, green: 0.51, blue: 0.97), Color(red: 0.09, green: 0.27, blue: 0.70),
                Color(red: 0.04, green: 0.11, blue: 0.34), Color(red: 0.06, green: 0.18, blue: 0.52), Color(red: 0.03, green: 0.09, blue: 0.30),
            ])
        } else {
            LinearGradient(colors: [Color(red: 0.18, green: 0.455, blue: 0.941), Color(red: 0.06, green: 0.17, blue: 0.48)], startPoint: .top, endPoint: .bottom)
        }
    }
}
