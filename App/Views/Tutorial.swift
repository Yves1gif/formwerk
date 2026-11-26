import SwiftUI

// The "learn by doing" tutorials: a small coach card that follows what you really do and moves on
// by itself. Every tutorial is a guided build of a real part and can be left at any step.
//
// - this file: the engine (`Tutorial`, `TutorialStepSpec`, `TutorialRun`) and the coach card;
// - `Tutorials/TutorialChecks.swift`: the result checks ("there is a new extrude", "two new bodies");
// - `Tutorials/TutorialCatalog.swift`: the five tutorials and their steps;
// - `Tutorials/TutorialPicker.swift`: the sheet to choose one.

// MARK: - Engine

/// Decides whether a step is done. It looks at the RESULT in the editor (a feature exists, a sketch
/// is closed), never at single taps, so people can take their own route.
typealias TutorialCheck = @MainActor @Sendable (EditorModel, TutorialContext) -> Bool

/// What a check may know besides the editor itself.
struct TutorialContext: Sendable {
    /// The Print sheet is open.
    var printShown: Bool
    /// What was already in the design when the tutorial started (see `TutorialBaseline`).
    var baseline: TutorialBaseline
}

/// The design at the start of a tutorial. Only what is added afterwards counts, so a tutorial also
/// works in a design that already has parts in it.
struct TutorialBaseline: Equatable, Sendable {
    var features: Set<UUID> = []
    var bodies: Set<String> = []

    /// Nothing existed before: every feature counts.
    static let empty = TutorialBaseline()

    init() {}

    @MainActor init(_ model: EditorModel) {
        features = Set(model.design.features.map(\.id))
        bodies = Set(model.output.bodies.map(\.id))
    }
}

/// Which button to look for, as small chips under the text ("Modify › Hole"). The titles are the
/// same catalog keys the buttons use, so they match what the user sees in their language.
struct TutorialHint: Sendable {
    struct Item: Sendable {
        let title: LocalizedStringResource
        let icon: String
    }
    let path: [Item]

    init(_ title: LocalizedStringResource, _ icon: String) {
        path = [Item(title: title, icon: icon)]
    }

    /// A button inside a menu of the tool rail.
    init(_ menu: LocalizedStringResource, _ menuIcon: String, _ title: LocalizedStringResource, _ icon: String) {
        path = [Item(title: menu, icon: menuIcon), Item(title: title, icon: icon)]
    }
}

struct TutorialStepSpec: Identifiable, Sendable {
    let id: String
    let title: LocalizedStringResource
    let text: LocalizedStringResource
    let icon: String
    let hint: TutorialHint?
    /// A step that is good to learn but not needed for the part (typing a dimension, a countersink).
    /// The coach does not wait for it once the user has already done a later step.
    let passable: Bool
    let isDone: TutorialCheck

    init(_ id: String, title: LocalizedStringResource, text: LocalizedStringResource, icon: String,
         hint: TutorialHint? = nil, passable: Bool = false, isDone: @escaping TutorialCheck) {
        self.id = id
        self.title = title
        self.text = text
        self.icon = icon
        self.hint = hint
        self.passable = passable
        self.isDone = isDone
    }
}

struct Tutorial: Identifiable, Equatable, Sendable {
    let id: String
    let title: LocalizedStringResource
    /// One line for the picker.
    let summary: LocalizedStringResource
    let icon: String
    let minutes: Int
    let steps: [TutorialStepSpec]
    /// Shown on the coach card after the last step.
    let doneTitle: LocalizedStringResource
    let doneText: LocalizedStringResource

    static func == (a: Tutorial, b: Tutorial) -> Bool { a.id == b.id }

    static func find(_ id: String) -> Tutorial? { all.first { $0.id == id } }

    /// The next tutorial worth doing after this one: the next one in order that is not done yet.
    func next(done: Set<String>) -> Tutorial? {
        let all = Tutorial.all
        guard let i = all.firstIndex(of: self) else { return nil }
        let later = all[(i + 1)...] + all[..<i]
        return later.first { !done.contains($0.id) }
    }
}

/// A tutorial in progress. `index == tutorial.steps.count` means the closing card is showing.
struct TutorialRun: Equatable, Sendable {
    var tutorial: Tutorial
    var index: Int = 0
    var baseline: TutorialBaseline = .empty

    var isFinished: Bool { index >= tutorial.steps.count }
    var step: TutorialStepSpec? { isFinished ? nil : tutorial.steps[index] }

    /// Starts a tutorial in the current design. Whatever is in it already does not count.
    @MainActor static func start(_ tutorial: Tutorial, in model: EditorModel) -> TutorialRun {
        TutorialRun(tutorial: tutorial, index: 0, baseline: TutorialBaseline(model))
    }

    /// Moves past every step that is already done (the user knew the next move), and past
    /// `passable` steps when a later step is done.
    @MainActor mutating func advance(_ model: EditorModel, printShown: Bool) {
        let context = TutorialContext(printShown: printShown, baseline: baseline)
        let steps = tutorial.steps
        while index < steps.count {
            if steps[index].isDone(model, context) { index += 1; continue }
            guard steps[index].passable else { break }
            var jumped = false
            var j = index + 1
            while j < steps.count {
                if steps[j].isDone(model, context) { index = j + 1; jumped = true; break }
                if !steps[j].passable { break }
                j += 1
            }
            if !jumped { break }
        }
    }
}

/// Which tutorials are finished, kept in UserDefaults as one string so `@AppStorage` can watch it.
enum TutorialProgress {
    static let key = "tutorialsDone"

    static func ids(_ raw: String) -> Set<String> {
        Set(raw.split(separator: ",").map(String.init))
    }

    static func adding(_ id: String, to raw: String) -> String {
        var set = ids(raw)
        set.insert(id)
        return set.sorted().joined(separator: ",")
    }
}

// MARK: - Coach card

struct TutorialCoach: View {
    @ObservedObject var model: EditorModel
    @Binding var run: TutorialRun?
    let printShown: Bool
    /// Called by "Next tutorial". nil = the next tutorial starts right here, in the same design.
    /// Set it to start the tutorial somewhere else (e.g. in a new document) and set `run` yourself.
    var onNext: ((Tutorial) -> Void)?
    private let offersNext: Bool
    @AppStorage("tutorialDone") private var tutorialDone = false
    @AppStorage(TutorialProgress.key) private var doneRaw = ""

    init(model: EditorModel, run: Binding<TutorialRun?>, printShown: Bool, onNext: ((Tutorial) -> Void)? = nil) {
        _model = ObservedObject(wrappedValue: model)
        _run = run
        self.printShown = printShown
        self.onNext = onNext
        offersNext = true
    }

    var body: some View {
        if let r = run {
            let tutorial = r.tutorial
            let step = r.step
            let total = tutorial.steps.count
            let finished = step == nil
            let tint = finished ? Theme.ready : Theme.blue
            HStack(alignment: .top, spacing: Theme.Space.m) {
                Image(systemName: step?.icon ?? "checkmark.seal.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolBounce(on: finished)
                    .frame(width: 44, height: 44)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    if finished {
                        Text(tutorial.title)
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    } else {
                        // "Keychain with your name · Step 3 of 8", then one short bar per step.
                        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                            Text("\(Text(tutorial.title)) · \(Text("Step \(r.index + 1) of \(total)"))")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                                .numericTransition(Double(r.index))
                            progress(current: r.index, total: total)
                        }
                    }
                    // The instruction slides in as the next piece (a cross-fade with Reduce Motion).
                    VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                        Text(step?.title ?? tutorial.doneTitle).font(Theme.title(Theme.panelTitleSize, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text(step?.text ?? tutorial.doneText).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let hint = step?.hint {
                            hintRow(hint).padding(.top, Theme.Space.xxs)
                        }
                    }
                    .id("\(tutorial.id)#\(r.index)")
                    .transition(Theme.Motion.push(from: .trailing))
                    // Buttons under the text: long translations ("Anleitung überspringen") no longer squeeze it.
                    HStack(spacing: Theme.Space.xs) {
                        if finished {
                            Spacer(minLength: 0)
                            if let next = nextTutorial(after: tutorial) {
                                Button("Finish") { finish() }.buttonStyle(PillButtonStyle())
                                Button("Next tutorial") { startNext(next) }.buttonStyle(PillButtonStyle(prominent: true))
                            } else {
                                Button("Finish") { finish() }.buttonStyle(PillButtonStyle(prominent: true))
                            }
                        } else {
                            // The way out when the coach did not notice a step (or you don't want it).
                            Button { skipStep() } label: {
                                Image(systemName: "forward.end")
                                    .font(.callout.weight(.semibold))
                                    .frame(width: Theme.minTouch, height: Theme.minTouch)
                                    .background(Theme.quietFill, in: Circle())
                                    .contentShape(Circle())
                                    .hoverHighlight(Circle())
                            }
                            .buttonStyle(PressScaleButtonStyle())
                            .foregroundStyle(.primary)
                            .accessibilityLabel(Text("Skip this step"))
                            .help(Text("Skip this step"))
                            Spacer(minLength: 0)
                            Button("Skip tutorial") { finish() }.buttonStyle(PillButtonStyle())
                        }
                    }
                }
                .clipped()
            }
            .padding(Theme.Space.m)
            .frame(maxWidth: 520)
            .glassPanel(radius: Theme.Radius.card)
            .accessibilityElement(children: .contain)
            .transition(Theme.Motion.panel(from: .bottom))
            .formwerkFeedback(.success, trigger: finished)
            // Re-check the current step whenever the editor changes.
            .onReceive(model.objectWillChange.receive(on: DispatchQueue.main)) { _ in advanceIfDone() }
            .onChange(of: printShown) { _, _ in advanceIfDone() }
            .onAppear { advanceIfDone() }
        }
    }

    /// One short bar per step: done steps filled, the current one in blue and longer.
    private func progress(current: Int, total: Int) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<total, id: \.self) { i in
                Capsule()
                    .fill(i <= current ? Theme.blue : Color.primary.opacity(0.15))
                    .opacity(i < current ? 0.45 : 1)
                    .frame(width: i == current ? 16 : 8, height: 4)
            }
        }
        .animation(Theme.Motion.smooth, value: current)
        .accessibilityHidden(true)
    }

    /// The button to look for, drawn like the button itself: icon and its name ("Modify › Hole").
    private func hintRow(_ hint: TutorialHint) -> some View {
        HStack(spacing: Theme.Space.xxs) {
            ForEach(Array(hint.path.enumerated()), id: \.offset) { i, item in
                if i > 0 {
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                HStack(spacing: Theme.Space.xxs) {
                    Image(systemName: item.icon).font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
                }
                .foregroundStyle(Theme.blue)
                .padding(.horizontal, Theme.Space.xs)
                .padding(.vertical, 5)
                .background(Theme.blue.opacity(0.12), in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func nextTutorial(after tutorial: Tutorial) -> Tutorial? {
        guard offersNext else { return nil }
        // The one just finished counts as done even before UserDefaults has caught up.
        return tutorial.next(done: TutorialProgress.ids(doneRaw).union([tutorial.id]))
    }

    private func advanceIfDone() {
        guard var r = run, !r.isFinished else { return }
        let before = r.index
        r.advance(model, printShown: printShown)
        if r.index != before { show(r) }
    }

    private func skipStep() {
        guard var r = run, !r.isFinished else { return }
        r.index += 1
        // Whatever comes next may be done already.
        r.advance(model, printShown: printShown)
        show(r)
    }

    private func show(_ r: TutorialRun) {
        if r.isFinished {
            doneRaw = TutorialProgress.adding(r.tutorial.id, to: doneRaw)
            tutorialDone = true
        }
        withAnimation(Theme.Motion.smooth) { run = r }
        // VoiceOver users hear the next instruction without hunting for the card.
        AccessibilityNotification.Announcement(String(localized: r.step?.title ?? r.tutorial.doneTitle)).post()
    }

    private func startNext(_ next: Tutorial) {
        tutorialDone = true
        if let onNext {
            onNext(next)
        } else {
            withAnimation(Theme.Motion.smooth) { run = .start(next, in: model) }
            AccessibilityNotification.Announcement(String(localized: next.steps.first?.title ?? next.title)).post()
        }
    }

    private func finish() {
        tutorialDone = true
        withAnimation(Theme.Motion.snappy) { run = nil }
    }
}

// MARK: - Old call sites

/// The steps of the first tutorial, as EditorView used them before the tutorials became a list.
/// Only here so `@State var tutorialStep: TutorialStep?` and `TutorialCoach(model:step:printShown:)`
/// keep compiling; remove it once EditorView uses `TutorialRun`.
enum TutorialStep: Int, CaseIterable {
    case sketch, rectangle, finishSketch, extrude, height, fillet, print, done

    /// Whether the user has done what this step asks.
    @MainActor func isDone(_ m: EditorModel, printShown: Bool) -> Bool {
        let steps = Tutorial.firstPart.steps
        guard rawValue < steps.count else { return false }
        return steps[rawValue].isDone(m, TutorialContext(printShown: printShown, baseline: .empty))
    }
}

extension TutorialCoach {
    /// The first tutorial, driven by the old step binding. It has no "Next tutorial" button,
    /// because the binding can only hold steps of the first one.
    init(model: EditorModel, step: Binding<TutorialStep?>, printShown: Bool) {
        _model = ObservedObject(wrappedValue: model)
        _run = Binding(
            get: { step.wrappedValue.map { TutorialRun(tutorial: .firstPart, index: $0.rawValue, baseline: .empty) } },
            set: { new in
                step.wrappedValue = new.flatMap { TutorialStep(rawValue: min($0.index, TutorialStep.done.rawValue)) }
            })
        self.printShown = printShown
        onNext = nil
        offersNext = false
    }
}
