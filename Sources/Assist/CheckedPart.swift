import Foundation

/// A designed part that really builds, with the space it takes.
struct CheckedPart: Sendable {
    /// Only the steps that worked.
    let design: Design
    let bodies: [String]
    let bounds: Box3
    /// The first body alone (a lid lies beside its box).
    let main: Box3

    /// Builds the steps once out of sight. Finishing touches that don't work out (a round that is too big) are left away;
    /// nil if there is no sound body at the end.
    init?(_ design: Design) {
        var d = design
        for _ in 0..<8 {
            let state = ModelBuilder().build(d)
            let failed = d.features.first { if case .error = state.statuses[$0.id] { return true } else { return false } }
            guard let failed else {
                guard let first = state.bodies.first, state.bodies.allSatisfy({ $0.shape.isValidSolid }) else { return nil }
                var all = Box3.empty
                for b in state.bodies { all.add(b.shape.properties.bounds) }
                guard !all.isEmpty, all.diagonal < 5000 else { return nil }
                self.design = d
                bodies = state.bodies.map(\.id)
                bounds = all
                main = first.shape.properties.bounds
                return
            }
            guard failed.kind != .sketch, let at = d.index(of: failed.id), at > 1 else { return nil }
            d.features.remove(at: at)
            // A sketch nobody uses any more goes too.
            if d.features[at - 1].kind == .sketch, !Self.uses(d, sketch: d.features[at - 1].id) { d.features.remove(at: at - 1) }
        }
        return nil
    }

    private static func uses(_ d: Design, sketch id: UUID) -> Bool {
        d.features.contains { f in
            switch f.operation {
            case .extrude(let e): e.sketch == id
            case .revolve(let r): r.sketch == id
            default: false
            }
        }
    }
}
