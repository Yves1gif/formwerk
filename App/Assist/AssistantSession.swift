import SwiftUI

/// The design assistant of one open design: takes a sentence, builds a part, and can change it afterwards.
/// What it leaves behind are ordinary timeline steps in one undo step, so everything stays editable by hand.
@MainActor
final class AssistantSession: ObservableObject {
    enum Phase: Equatable {
        case idle
        case reading
        case sizing(PartPlan)
        case building(PartPlan)
        case done
        case failed(AssistantFailure)

        var isBusy: Bool {
            switch self {
            case .reading, .sizing, .building: true
            default: false
            }
        }
    }

    @Published private(set) var phase = Phase.idle
    @Published var text = ""
    /// The panel above the timeline (an empty design has the field on its start card instead).
    @Published var isOpen = false
    /// "New part" was chosen although the last one could still be changed.
    @Published var startsNew = false

    /// A part as the assistant left it. All versions are kept, so asking also goes on after undo and redo.
    private struct Version {
        var plan: PartPlan
        /// Real outer size of the part as built.
        var size: Vec3
        var steps: [Feature]
        /// Where the part starts when it was put next to others (left edge, mm).
        var left: Double?
    }
    @Published private var versions: [Version] = []

    private unowned let model: EditorModel
    private var task: Task<Void, Never>?
    private var reveal: Task<Void, Never>?

    init(model: EditorModel) { self.model = model }

    /// The part that can be changed by asking: the latest one whose steps nobody edited by hand (that work must not get lost).
    private var current: Version? {
        guard !startsNew, !versions.isEmpty else { return nil }
        let features = Dictionary(model.design.features.map { ($0.id, $0) }) { a, _ in a }
        return versions.last { v in v.steps.allSatisfy { features[$0.id] == $0 } }
    }
    var canChange: Bool { current != nil }
    var plan: PartPlan? { current?.plan }
    var size: Vec3 { current?.size ?? .zero }

    /// Counts up when the field should take the keyboard.
    @Published private(set) var focusTick = 0

    func open() {
        isOpen = true
        focusTick += 1
        warmUp()
    }

    func close() {
        cancel()
        isOpen = false
        startsNew = false
        if case .failed = phase { phase = .idle }
    }

    func warmUp() {
        if #available(iOS 26, macOS 26, *), AssistantAvailability.current == .ready { PartDesigner.warmUp() }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if phase.isBusy { phase = .idle }
    }

    func submit() {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !phase.isBusy else { return }
        let before = plan
        phase = .reading
        task = Task { [weak self] in
            guard let self else { return }
            do {
                guard #available(iOS 26, macOS 26, *) else { throw AssistantFailure.failed }
                var designer = PartDesigner()
                designer.onKind = { kind in
                    Task { @MainActor [weak self] in if self?.phase == .reading { self?.phase = .sizing(kind) } }
                }
                let next: PartPlan
                if let before { next = try await designer.change(before, request: request) } else { next = try await designer.plan(for: request) }
                try Task.checkCancellation()
                self.phase = .building(next)
                try await self.build(next, changing: before != nil)
                self.text = ""
                self.phase = .done
                Theme.Haptics.play(.success)
            } catch is CancellationError {
                if self.phase.isBusy { self.phase = .idle }
            } catch {
                self.phase = .failed(error as? AssistantFailure ?? .failed)
                Theme.Haptics.play(.error)
            }
        }
    }

    /// Builds a plan out of sight and, if it is sound, writes it into the design.
    func build(_ plan: PartPlan, changing: Bool) async throws {
        var plan = plan
        if plan.name.isEmpty { plan.name = String(localized: plan.title) }
        guard let part = await check(plan.design()) else { throw AssistantFailure.failed }
        try Task.checkCancellation()
        isOpen = true
        if changing, let old = current { replace(old, with: part, plan: plan) } else { insert(part, plan: plan) }
        startsNew = false
    }

    private func check(_ design: Design) async -> CheckedPart? {
        await withCheckedContinuation { c in
            model.worker.run({ CheckedPart(design) }) { c.resume(returning: $0) }
        }
    }

    // MARK: - Writing the steps

    /// A new part: at the end of the timeline, next to what is already there.
    private func insert(_ part: CheckedPart, plan: PartPlan) {
        var design = model.design
        let taken = model.output.bounds
        let left = taken.isEmpty ? nil : taken.max.x + 10
        let start = design.features.count
        var steps: [Feature] = []
        for f in part.design.features + placement(of: part, left: left) {
            var f = f
            f.name = design.nextName(for: f.kind)
            design.features.append(f)
            steps.append(f)
        }
        design.bodyStyles.merge(part.design.bodyStyles) { mine, _ in mine }
        var frame = taken
        let shift = left.map { Vec3($0 - part.bounds.min.x, 0, 0) } ?? .zero
        frame.add(Box3(min: part.bounds.min + shift, max: part.bounds.max + shift))
        model.selection = []
        play(from: start, to: design.features.count, frame: frame)
        versions.append(Version(plan: plan, size: part.main.size, steps: steps, left: left))
        model.commit(design, action: String(localized: "Design with AI"))
    }

    /// The same part, changed: its steps are swapped in place and keep their identity, so later steps of the person
    /// (a hole, a round) still find their body.
    private func replace(_ old: Version, with part: CheckedPart, plan: PartPlan) {
        var design = model.design, steps = old.steps
        guard let start = design.features.firstIndex(where: { $0.id == steps.first?.id }) else { return insert(part, plan: plan) }
        let fresh = part.design.features + placement(of: part, left: old.left)
        var same: [String: String] = [:]
        for (new, old) in zip(fresh, steps) where new.kind == old.kind { same[new.id.uuidString] = old.id.uuidString }
        let gone = Set(steps.map(\.id)), names = Dictionary(uniqueKeysWithValues: steps.map { ($0.id, $0.name) })
        design.features.removeAll { gone.contains($0.id) }
        steps = Self.renamed(fresh, same)
        for i in steps.indices {
            steps[i].name = names[steps[i].id] ?? design.nextName(for: steps[i].kind)
            design.features.insert(steps[i], at: min(start + i, design.features.count))
        }
        for (key, style) in part.design.bodyStyles {
            var mine = design.style(same[key] ?? key)
            mine.name = style.name
            design.bodyStyles[same[key] ?? key] = mine
        }
        versions.append(Version(plan: plan, size: part.main.size, steps: steps, left: old.left))
        model.fitAfterBuild()
        model.commit(design, action: String(localized: "Design with AI"))
    }

    private func placement(of part: CheckedPart, left: Double?) -> [Feature] {
        guard let left else { return [] }
        return [Feature(name: "", operation: .transform(TransformFeature(bodies: part.bodies, translation: Vec3(left - part.bounds.min.x, 0, 0))))]
    }

    /// Swaps feature ids everywhere they are mentioned (sketch references, body names).
    private static func renamed(_ features: [Feature], _ ids: [String: String]) -> [Feature] {
        guard !ids.isEmpty, let data = try? JSONEncoder().encode(features), var json = String(data: data, encoding: .utf8) else { return features }
        for (new, old) in ids { json = json.replacingOccurrences(of: new, with: old) }
        return (try? JSONDecoder().decode([Feature].self, from: Data(json.utf8))) ?? features
    }

    /// The part builds itself step by step before the person's eyes.
    private func play(from start: Int, to end: Int, frame: Box3) {
        reveal?.cancel()
        model.frame(frame)
        guard !Theme.Motion.reduceMotion, end - start > 1 else { return }
        model.revealEnd = start + 1
        reveal = Task { [weak model] in
            for step in (start + 1)...end {
                try? await Task.sleep(for: .milliseconds(step == start + 1 ? 420 : 300))
                // Someone undid it or works on: show everything at once.
                guard let model, !Task.isCancelled, model.tool == nil, model.sketch == nil, model.design.features.count == end else { break }
                model.revealEnd = step
            }
            model?.revealEnd = nil
        }
    }
}

extension PartPlan.Kind {
    var title: LocalizedStringResource {
        switch self {
        case .box: "Storage box"
        case .plate: "Plate"
        case .round: "Round part"
        case .pot: "Pot"
        case .tag: "Name tag"
        case .bracket: "Bracket"
        case .hook: "Hook"
        case .stand: "Stand"
        case .holder: "Holder"
        case .comb: "Cable holder"
        case .gear: "Gear"
        case .wedge: "Wedge"
        case .table: "Table"
        case .turned: "Turned shape"
        case .letters: "Letters"
        case .custom: "Free shape"
        }
    }
}

extension PartPlan.Figure {
    var title: LocalizedStringResource {
        switch self {
        case .rook: "Chess rook"
        case .pawn: "Chess pawn"
        case .lighthouse: "Lighthouse"
        case .rocket: "Rocket"
        case .trophy: "Trophy"
        case .candlestick: "Candlestick"
        }
    }
}

extension PartPlan {
    var title: LocalizedStringResource { figure?.title ?? kind.title }

    /// Things worth asking for next.
    var ideas: [LocalizedStringResource] {
        switch kind {
        case .box: ["10 mm higher", extra ? "Without a lid" : "With a lid", count > 1 ? "Without compartments" : "4 compartments"]
        case .plate: ["4 holes", "2 mm thicker", "Rounder corners"]
        case .tag: ["10 mm wider", "2 mm thicker"]
        case .bracket, .hook: ["10 mm wider", "2 mm thicker"]
        case .stand: ["10 mm wider", "Flatter"]
        case .comb: ["2 more cables", "Thicker cables"]
        case .gear: ["4 more teeth", "2 mm thicker"]
        case .holder: ["2 more openings", "10 mm higher"]
        case .letters: ["10 mm higher", "2 mm thicker"]
        case .round, .pot, .wedge, .table, .turned, .custom: ["10 mm higher", "Twice as wide"]
        }
    }
}
