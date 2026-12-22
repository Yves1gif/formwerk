import SwiftUI

/// "Describe your part": one field, a send button and a few ideas. Sits on the start card of an empty design
/// and, once there is something to change, in a panel above the timeline.
struct AssistantField: View {
    @ObservedObject var session: AssistantSession
    var focusOnAppear = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            field
            // "Done" belongs to the part it speaks of: gone when that was undone.
            if session.phase.message != nil, session.phase != .done || session.canChange {
                status.transition(.opacity)
            }
            if !session.phase.isBusy { ideas }
        }
        .animation(Theme.Motion.snappy, value: session.phase)
        .onAppear { if focusOnAppear { focused = true } }
        .onChange(of: session.focusTick) { _, _ in focused = true }
    }

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return HStack(alignment: .bottom, spacing: Theme.Space.xs) {
            Image(systemName: "sparkles")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(AssistantGlow.gradient)
                .symbolEffect(.pulse, isActive: session.phase.isBusy && !Theme.Motion.reduceMotion)
                .frame(width: 24, height: 32)
                .accessibilityHidden(true)
            TextField(text: $session.text, axis: .vertical) {
                Text(session.canChange ? "What should change?" : "Describe your part …")
            }
            .textFieldStyle(.plain)
            .lineLimit(1...4)
            .font(.body)
            .padding(.vertical, 6)
            .focused($focused)
            .disabled(session.phase.isBusy)
            .onSubmit(send)
            // A field that grows takes Return as a new line on iPad: there it means "go", too.
            .onChange(of: session.text) { _, now in
                guard now.contains("\n") else { return }
                session.text = now.replacingOccurrences(of: "\n", with: " ")
                send()
            }
            .onChange(of: focused) { _, on in if on { session.warmUp() } }
            #if os(iOS)
            .submitLabel(.send)
            #endif
            Button(action: session.phase.isBusy ? session.cancel : send) {
                Image(systemName: session.phase.isBusy ? "stop.fill" : "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(canSend || session.phase.isBusy ? AnyShapeStyle(Theme.blue) : AnyShapeStyle(Color.primary.opacity(0.18)), in: Circle())
                    // 32 pt circle, 44 pt tap area.
                    .padding(6).contentShape(Rectangle()).padding(-6)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PressScaleButtonStyle(scale: 0.92))
            .disabled(!canSend && !session.phase.isBusy)
            .accessibilityLabel(session.phase.isBusy ? Text("Stop") : Text("Design it"))
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .background(Theme.quietFill, in: shape)
        .overlay { AssistantGlow(shape: shape, busy: session.phase.isBusy) }
        .contentShape(shape)
        .onTapGesture { focused = true }
    }

    private var canSend: Bool { !session.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        guard canSend else { return }
        focused = false
        session.submit()
    }

    private var status: some View {
        HStack(spacing: Theme.Space.xs) {
            if session.phase.isBusy {
                ProgressView().controlSize(.small)
            } else if case .failed = session.phase {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.caution).accessibilityHidden(true)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ready).accessibilityHidden(true)
            }
            if session.phase == .done, let plan = session.plan {
                Text(verbatim: summary(plan)).font(.callout.weight(.semibold)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            } else if let message = session.phase.message {
                Text(message).font(.callout)
                    .foregroundStyle(session.phase.isBusy ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
        }
        .accessibilityElement(children: .combine)
        .onChange(of: session.phase) { _, phase in
            if phase == .done, let plan = session.plan { AccessibilityNotification.Announcement(summary(plan)).post() }
            else if let m = phase.message { AccessibilityNotification.Announcement(String(localized: m)).post() }
        }
    }

    private func summary(_ plan: PartPlan) -> String {
        let s = session.size, n = { (v: Double) in Format.number(v, digits: 1) }
        // Isolated, so the sizes keep their order in right-to-left languages.
        return "\(String(localized: plan.kind.title)) · \u{2066}\(n(s.x)) × \(n(s.y)) × \(n(s.z)) mm\u{2069}"
    }

    private var ideas: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.xs) {
                ForEach(Array(currentIdeas.enumerated()), id: \.offset) { _, idea in
                    let words = String(localized: idea)
                    Button {
                        session.text = words
                        send()
                    } label: {
                        Text(verbatim: words).font(.footnote.weight(.medium)).lineLimit(1)
                            .padding(.horizontal, 12).frame(minHeight: 34)
                            .background(Theme.quietFill, in: Capsule())
                            .hoverHighlight(Capsule())
                            .padding(.vertical, 5).contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle(scale: 0.95))
                }
            }
            .padding(.horizontal, 2)
        }
        .edgeFade()
    }

    private var currentIdeas: [LocalizedStringResource] {
        if session.canChange, let plan = session.plan { return plan.ideas }
        return ["Box 80 x 50 x 30 mm with a lid", "Wall hook for a 20 mm pole", "Pen holder for 8 pens", "Phone stand", "Name tag with LEA", "Gear with 24 teeth", "Chess rook, 60 mm tall"]
    }
}

extension AssistantSession.Phase {
    var message: LocalizedStringResource? {
        switch self {
        case .idle: nil
        case .reading: "Reading your idea …"
        case .sizing(let kind): "\(String(localized: kind.title)): working out the sizes …"
        case .building(let kind): "\(String(localized: kind.title)): building …"
        case .done: "Done"
        case .failed(.declined): "That can't be designed here. Describe a part to print."
        case .failed(.language): "Apple's model doesn't speak this language yet. Try it in English."
        case .failed(.busy): "The model is busy right now. Try again in a moment."
        case .failed(.failed): "That didn't work. Say it in other words, with sizes."
        }
    }
}

/// The coloured rim of the assistant's field: still and faint, turning while it thinks.
struct AssistantGlow<S: InsettableShape>: View {
    let shape: S
    let busy: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if busy && !reduceMotion {
            SwiftUI.TimelineView(.animation) { t in
                rim(Angle(degrees: t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 3 * 360))
            }
        } else {
            rim(.degrees(20)).opacity(busy ? 1 : 0.55)
        }
    }

    private func rim(_ turn: Angle) -> some View {
        let colours = AngularGradient(colors: AssistantGlow<Capsule>.colours + [AssistantGlow<Capsule>.colours[0]], center: .center, angle: turn)
        return ZStack {
            if busy { shape.strokeBorder(colours, lineWidth: 5).blur(radius: 6).opacity(0.7) }
            shape.strokeBorder(colours, lineWidth: 1.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension AssistantGlow where S == Capsule {
    static var colours: [Color] { [Color(red: 0.20, green: 0.48, blue: 0.98), Color(red: 0.50, green: 0.36, blue: 0.96), Color(red: 0.96, green: 0.42, blue: 0.55), Color(red: 1.0, green: 0.62, blue: 0.25)] }
    static var gradient: LinearGradient { LinearGradient(colors: colours, startPoint: .topLeading, endPoint: .bottomTrailing) }
}

/// The panel above the timeline: what was built, what to change next.
struct AssistantPanel: View {
    @ObservedObject var session: AssistantSession

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.xs) {
                Text(session.canChange ? "Change it by asking" : "Design with AI")
                    .font(Theme.title(17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if session.canChange && !session.phase.isBusy {
                    Button("New part") { withAnimation(Theme.Motion.snappy) { session.startsNew = true } }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.plain).foregroundStyle(Theme.blue)
                        .frame(minHeight: 32)
                }
                Button { withAnimation(Theme.Motion.snappy) { session.close() } } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 28, height: 28).background(Theme.quietFill, in: Circle())
                        .padding(8).contentShape(Rectangle()).padding(-8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
            }
            AssistantGate { AssistantField(session: session, focusOnAppear: session.plan == nil) }
            AssistantNote()
        }
        .padding(Theme.Space.m)
        .frame(maxWidth: 560)
        .glassPanel(radius: Theme.Radius.card)
    }
}

/// One quiet line: where it runs and what to look out for.
struct AssistantNote: View {
    var body: some View {
        Text(AssistantAvailability.speaksAppLanguage
             ? "Apple Intelligence, only on this device. Check the sizes before you print."
             : "Apple Intelligence, only on this device. If it misunderstands you, try English.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The field when the device is ready, otherwise what is missing.
struct AssistantGate<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        switch AssistantAvailability.current {
        case .ready: content()
        case .switchedOff: hint("Turn on Apple Intelligence in Settings to design by describing.", icon: "switch.2")
        case .preparing: hint("Apple Intelligence is still getting ready on this device. Try again later.", icon: "arrow.down.circle")
        case .unsupported: EmptyView()
        }
    }

    private func hint(_ text: LocalizedStringKey, icon: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon).foregroundStyle(.secondary) }
            .font(.callout)
            .padding(Theme.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.quietFill, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }
}

/// Lets a sideways scroller melt away at its ends instead of being cut off.
private struct EdgeFade: ViewModifier {
    @State private var leading = false
    @State private var trailing = false

    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content
                .onScrollGeometryChange(for: [Bool].self) { g in
                    [g.contentOffset.x > 4, g.contentOffset.x + g.containerSize.width < g.contentSize.width - 4]
                } action: { _, now in
                    withAnimation(.easeOut(duration: 0.15)) { leading = now[0]; trailing = now[1] }
                }
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(leading ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(trailing ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                    }
                    .padding(.vertical, -40)   // shadows and glass may reach out above and below
                }
        } else {
            content
        }
    }
}

extension View {
    func edgeFade() -> some View { modifier(EdgeFade()) }
}
