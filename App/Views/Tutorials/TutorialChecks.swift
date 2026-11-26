import Foundation

// What the tutorials look for in the editor. Every check asks for a RESULT that was added since the
// tutorial started ("a new hole step exists", "the open sketch has a closed area"), so the user can
// get there any way they like: tool rail, context bar, keyboard, or a different order.

extension TutorialContext {
    /// The steps added to the timeline since the tutorial started (switched-off steps don't count).
    @MainActor func added(_ m: EditorModel) -> [Feature] {
        m.design.features.filter { !baseline.features.contains($0.id) && !$0.suppressed }
    }

    @MainActor func count(_ kinds: [Feature.Kind], in m: EditorModel) -> Int {
        added(m).filter { kinds.contains($0.kind) }.count
    }

    /// Bodies that did not exist when the tutorial started.
    @MainActor func newBodyCount(_ m: EditorModel) -> Int {
        m.output.bodies.filter { !baseline.bodies.contains($0.id) }.count
    }

    /// The open sketch, if it belongs to this tutorial (a new one, or one made since the start).
    @MainActor func openSketch(_ m: EditorModel) -> SketchSession? {
        guard let s = m.sketch, s.isNew || !baseline.features.contains(s.featureID) else { return nil }
        return s
    }

    /// The tutorial's sketches: the open one and the finished ones.
    @MainActor func sketches(_ m: EditorModel) -> [Sketch] {
        var out = added(m).compactMap { $0.sketch?.sketch }
        if let s = openSketch(m) { out.append(s.sketch) }
        return out
    }
}

enum TutorialChecks {
    /// A new timeline step of one of these kinds exists (the tool was applied with Done).
    static func made(_ kinds: Feature.Kind...) -> TutorialCheck {
        { m, c in c.count(kinds, in: m) > 0 }
    }

    /// At least `n` new steps of these kinds.
    static func made(_ n: Int, _ kinds: Feature.Kind...) -> TutorialCheck {
        { m, c in c.count(kinds, in: m) >= n }
    }

    /// The tool is open right now, or its step already exists.
    static func using(_ tool: ToolKind, _ kinds: Feature.Kind...) -> TutorialCheck {
        { m, c in m.tool?.kind == tool || c.count(kinds, in: m) > 0 }
    }

    /// The step exists and its panel is closed again.
    static func applied(_ kinds: Feature.Kind...) -> TutorialCheck {
        { m, c in m.tool == nil && c.count(kinds, in: m) > 0 }
    }

    /// A sketch is open, or one was finished.
    static let sketchStarted: TutorialCheck = { m, c in
        c.openSketch(m) != nil || c.count([.sketch], in: m) > 0
    }

    /// The open sketch has a closed area, or a sketch was finished.
    static let closedShape: TutorialCheck = { m, c in
        !(c.openSketch(m)?.regions.isEmpty ?? true) || c.count([.sketch], in: m) > 0
    }

    /// The sketch is in the timeline and no sketch is open.
    static let sketchFinished: TutorialCheck = { m, c in
        m.sketch == nil && c.count([.sketch], in: m) > 0
    }

    /// A length, distance, radius or diameter was typed in a sketch.
    static let sizeTyped: TutorialCheck = { m, c in
        c.sketches(m).contains { sk in sk.constraints.contains { $0.kind.isDimension && $0.kind != .angle } }
    }

    /// An angle was typed in a sketch.
    static let angleTyped: TutorialCheck = { m, c in
        c.sketches(m).contains { sk in sk.constraints.contains { $0.kind == .angle } }
    }

    /// A way to get a hole: a circle in the sketch, the Hole tool, or an extrude that cuts.
    static let ringHole: TutorialCheck = { m, c in
        if c.sketches(m).contains(where: { sk in sk.curves.contains { $0.kind == .circle && !$0.construction } }) { return true }
        return c.added(m).contains { f in
            switch f.operation {
            case .hole: return true
            case .extrude(let e): return e.mode == .cut
            default: return false
            }
        }
    }

    /// A new hole step with a sunk screw head (countersink or counterbore).
    static let sunkHole: TutorialCheck = { m, c in
        c.added(m).contains { f in
            if case .hole(let h) = f.operation { return h.kind != .simple }
            return false
        }
    }

    /// At least `n` new bodies, seen in the built model or in the timeline (a box, cylinder or
    /// imported part always is a body of its own).
    static func bodies(_ n: Int) -> TutorialCheck {
        { m, c in c.newBodyCount(m) >= n || c.count([.primitive, .importBody], in: m) >= n }
    }

    /// The first solid exists: a box, a cylinder, an extrude or a revolve.
    static let firstSolid: TutorialCheck = { m, c in
        c.newBodyCount(m) >= 1 || c.count([.primitive, .extrude, .revolve, .importBody], in: m) >= 1
    }

    static let printShown: TutorialCheck = { _, c in c.printShown }

    /// The part was turned for printing (Lay flat, Auto-orient or Move) and the Print sheet is closed.
    static let laidFlat: TutorialCheck = { m, c in
        !c.printShown && c.count([.transform], in: m) > 0
    }
}
