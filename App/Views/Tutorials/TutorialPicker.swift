import SwiftUI

/// The sheet to choose a tutorial: one glass card per project with its time, its number of steps
/// and a checkmark once it is finished. Tapping a card closes the sheet and hands the tutorial back.
struct TutorialPicker: View {
    /// false shows a tip that a tutorial is easiest in an empty design (it still works in a full one).
    var designIsEmpty = true
    let onStart: (Tutorial) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(TutorialProgress.key) private var doneRaw = ""

    private var done: Set<String> { TutorialProgress.ids(doneRaw) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    header
                    FormwerkGlassGroup(spacing: Theme.Space.m) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: Theme.Space.m, alignment: .top)],
                                  spacing: Theme.Space.m) {
                            ForEach(Array(Tutorial.all.enumerated()), id: \.element.id) { i, tutorial in
                                card(tutorial, number: i + 1)
                            }
                        }
                    }
                    if !designIsEmpty {
                        Label {
                            Text("Tip: a tutorial is easiest in a new, empty design. It also works here: only what you add from now on counts.")
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "lightbulb").foregroundStyle(Theme.caution)
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(Theme.Space.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.quietFill, in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
                    }
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, Theme.Space.l)
                .padding(.vertical, Theme.Space.l)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(Text("Tutorials"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 600)
        #endif
    }

    private var header: some View {
        let total = Tutorial.all.count
        let finished = Tutorial.all.filter { done.contains($0.id) }.count
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text("Learn by doing")
                .font(Theme.title(Theme.sheetTitleSize))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Five small projects of about 3 minutes each. You build a real part, and the coach follows what you do.")
                .font(.body).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.s) {
                ProgressView(value: Double(finished), total: Double(max(total, 1)))
                    .tint(finished == total ? Theme.ready : Theme.blue)
                    .frame(maxWidth: 160)
                    .accessibilityHidden(true)
                Text("\(finished) of \(total) completed")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .monospacedDigit()
                    .numericTransition(Double(finished))
            }
            .padding(.top, Theme.Space.xxs)
        }
        .panelAppear(from: .top)
    }

    private func card(_ tutorial: Tutorial, number: Int) -> some View {
        let isDone = done.contains(tutorial.id)
        let tint = isDone ? Theme.ready : Theme.blue
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return Button {
            dismiss()
            onStart(tutorial)
        } label: {
            HStack(alignment: .top, spacing: Theme.Space.m) {
                Image(systemName: tutorial.icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 52, height: 52)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                    Text(verbatim: "\(number)")
                        .font(Theme.number(12, weight: .semibold)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(tutorial.title)
                        .font(Theme.title(19, weight: .semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(tutorial.summary)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Theme.Space.s) {
                        Label { Text("≈ \(tutorial.minutes) min") } icon: { Image(systemName: "clock") }
                        Label { Text("\(tutorial.steps.count) steps") } icon: { Image(systemName: "list.number") }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.top, Theme.Space.xxs)
                }
                Spacer(minLength: 0)
                Image(systemName: isDone ? "checkmark.seal.fill" : "chevron.forward")
                    .font(isDone ? .title3 : .footnote.weight(.bold))
                    .foregroundStyle(isDone ? AnyShapeStyle(Theme.ready) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                    .accessibilityHidden(true)
            }
            .padding(Theme.Space.m)
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
            .formwerkGlass(in: shape, interactive: true)
            .contentShape(shape)
            .hoverHighlight(shape)
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.97))
        .demoAnchor("tutorial.card.\(tutorial.id)", perform: { dismiss(); onStart(tutorial) })  // Demo
        .accessibilityValue(isDone ? Text("Completed") : Text(verbatim: ""))
    }
}
