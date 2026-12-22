import Foundation
import FoundationModels

/// Whether this device can design with Apple Intelligence.
enum AssistantAvailability: Equatable {
    case ready
    /// The device could, but Apple Intelligence is switched off in Settings.
    case switchedOff
    /// The system is still downloading its model.
    case preparing
    /// Older device or system: the assistant isn't shown at all.
    case unsupported

    static var current: AssistantAvailability {
        if #available(iOS 26, macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .ready
            case .unavailable(.appleIntelligenceNotEnabled): return .switchedOff
            case .unavailable(.modelNotReady): return .preparing
            case .unavailable: return .unsupported
            }
        }
        return .unsupported
    }

    /// False for app languages Apple's model doesn't speak yet: requests then work best in English.
    static var speaksAppLanguage: Bool {
        if #available(iOS 26, macOS 26, *) {
            let code = Bundle.main.preferredLocalizations.first ?? "en"
            return SystemLanguageModel.default.supportsLocale(Locale(identifier: code))
        }
        return true
    }
}

enum AssistantFailure: Error, Equatable {
    /// The model declined (its safety rules) or the request isn't about a part.
    case declined
    case language
    case busy
    case failed
}

/// Turns a sentence into a `PartPlan` with Apple's on-device model. Nothing leaves the device.
///
/// Two short questions instead of one long one: first which kind of part it is, then only the sizes that kind has,
/// under names that can't be mixed up (outer diameter, bore …). That is faster and far more reliable with a small model.
@available(iOS 26, macOS 26, *)
struct PartDesigner {
    /// Told as soon as the kind is known (the sizes take a moment longer).
    var onKind: (@Sendable (PartPlan) -> Void)?

    /// Loads the model into memory while the person is still typing.
    static func warmUp() { LanguageModelSession(instructions: kindRules).prewarm() }

    func plan(for request: String) async throws -> PartPlan {
        let text = RequestReader.normalized(PartPlan.clean(request, limit: 400))
        do {
            let named = PartPlan.Figure.named(in: text)
            let chooser = LanguageModelSession(instructions: Self.kindRules)
            let kind = named != nil ? .turned : try await chooser.respond(to: text, generating: Choice.self, options: Self.exact).content.kind
            if let figure = named ?? kind.figure {
                onKind?(PartPlan(figure))
                // One size or none: nothing to ask the model for.
                if let known = PartPlan.figure(figure, request: text) { return known.repaired() }
                return try await self.figure(figure, request: text).repaired()
            }
            onKind?(PartPlan(kind: kind.kind))
            return try await sizes(kind.kind, request: text)
        } catch { throw Self.failure(error) }
    }

    /// The same part with something changed ("10 mm higher", "add a lid"). The model only says what changes and how;
    /// the arithmetic is ours.
    func change(_ plan: PartPlan, request: String) async throws -> PartPlan {
        let text = RequestReader.normalized(PartPlan.clean(request, limit: 400))
        do {
            let knobs = plan.knobs
            let one = DynamicGenerationSchema(name: "Change", properties: [
                .init(name: "field", description: "Which value changes", schema: .init(name: "Field", anyOf: knobs.map(\.name))),
                .init(name: "how", description: "increaseBy for more, higher, longer; decreaseBy for less; multiplyBy 2 for double; setTo for a new value", schema: .init(name: "How", anyOf: PartChange.How.allCases.map(\.rawValue))),
                .init(name: "amount", description: "The number", schema: .init(type: Double.self)),
            ])
            var properties: [DynamicGenerationSchema.Property] = [
                .init(name: "changes", schema: .init(arrayOf: .init(referenceTo: "Change"), minimumElements: plan.hasText ? 0 : 1, maximumElements: 4)),
            ]
            if plan.hasText { properties.append(.init(name: "text", description: "The lettering on the part after the change", schema: .init(type: String.self))) }
            let schema = try GenerationSchema(root: .init(name: "Changes", properties: properties), dependencies: [one])
            let now = knobs.map { "\($0.name) \(RequestReader.plain($0.get(plan)))\($0.note.isEmpty ? "" : " (\($0.note))")" }.joined(separator: ", ")
            let session = LanguageModelSession(instructions: Self.changeRules)
            let answer = try await session.respond(to: "Part: \(plan.name). Values in millimetres: \(now)\(plan.hasText ? ", text \"\(plan.text)\"" : ""). Request: \(text)",
                                                   schema: schema, options: Self.exact).content
            let changes = try answer.value([GeneratedContent].self, forProperty: "changes").compactMap { c -> PartChange? in
                guard let field = try? c.value(String.self, forProperty: "field"), let how = try? c.value(String.self, forProperty: "how"),
                      let amount = try? c.value(Double.self, forProperty: "amount"), let mode = PartChange.How(rawValue: how) else { return nil }
                return PartChange(field: field, how: mode, amount: amount)
            }
            let words = plan.hasText ? try? answer.value(String.self, forProperty: "text") : nil
            let newText = words.map { PartPlan.clean($0, limit: 24) }.flatMap { $0 == plan.text ? nil : $0 }
            var next = plan.applying(RequestReader.believable(changes, request: text, onlyText: newText != nil))
            if let newText { next.text = newText }
            return next.repaired()
        } catch { throw Self.failure(error) }
    }

    private func figure(_ figure: PartPlan.Figure, request: String) async throws -> PartPlan {
        try Task.checkCancellation()
        let session = LanguageModelSession(instructions: Self.sizeRules)
        let sizes = try await session.respond(to: request, generating: FigureSizes.self, options: Self.exact).content
        var p = PartPlan(figure, height: sizes.height > 0 ? sizes.height : nil, opening: sizes.opening > 0 ? sizes.opening : nil)
        if sizes.diameter > 0 { p = p.applying([PartChange(field: "diameter", how: .setTo, amount: sizes.diameter)]) }
        return p
    }

    private func sizes(_ kind: PartPlan.Kind, request: String) async throws -> PartPlan {
        try Task.checkCancellation()
        let session = LanguageModelSession(instructions: Self.sizeRules)
        func ask<T: PartSizes>(_ type: T.Type) async throws -> PartPlan {
            func read(_ answer: T) -> PartPlan {
                var p = PartPlan(kind: kind)
                answer.fill(&p)
                return RequestReader.corrected(p, request: request)
            }
            var p = read(try await session.respond(to: request, generating: type, options: Self.exact).content)
            // Numbers that were asked for but didn't make it into the part: ask once more, naming them.
            let lost = RequestReader.missing(p, request: request)
            if !lost.isEmpty {
                try Task.checkCancellation()
                let list = lost.map(RequestReader.plain).joined(separator: ", ")
                if let second = try? await session.respond(to: "You left out: \(list). Answer again with every size from the request in the right place.", generating: type, options: Self.exact).content {
                    let q = read(second)
                    if RequestReader.missing(q, request: request).count < lost.count { p = q }
                }
            }
            return p.repaired()
        }
        return try await ask(Self.type(for: kind))
    }

    /// Always the most likely answer: the same request gives the same part.
    private static let exact = GenerationOptions(samplingMode: .greedy)

    private static func failure(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if #available(iOS 27, macOS 27, *), let e = error as? LanguageModelError {
            switch e {
            case .guardrailViolation, .refusal: return AssistantFailure.declined
            case .unsupportedLanguageOrLocale: return AssistantFailure.language
            case .rateLimited, .timeout: return AssistantFailure.busy
            default: return AssistantFailure.failed
            }
        }
        if let e = error as? LanguageModelSession.GenerationError {
            switch e {
            case .guardrailViolation, .refusal: return AssistantFailure.declined
            case .unsupportedLanguageOrLocale: return AssistantFailure.language
            case .rateLimited, .concurrentRequests: return AssistantFailure.busy
            default: return AssistantFailure.failed
            }
        }
        return AssistantFailure.failed
    }

    // MARK: - What the model is told

    private static let kindRules = """
    You sort requests for 3D-printed parts. Requests come in many languages. Pick the kind that fits best:
    box: hollow and open at the top with straight walls: box, case, tray, drawer organiser, bin, with or without lid
    plate: flat rectangle: plate, base, panel, cover, drill template, pegboard, sign without a ring
    round: solid round part or ring: spacer, sleeve, washer, bushing, ring, disc, coaster, knob, foot, plug, roller
    pot: hollow round vessel: plant pot, cup, bowl, vase, round pencil cup, candle holder
    tag: name tag, key ring, label, luggage tag, door sign with a name
    bracket: L-shaped corner or shelf bracket
    hook: something hangs on it: wall hook, coat hook, towel hook, headphone hook, holder for a pole on the wall
    stand: something leans on it: phone, tablet, book or card stand
    holder: block with holes to put things in: pen, brush, drill bit, battery, test tube holder
    comb: cable holder, cable clip or cable organiser with slots for the desk
    gear: a wheel with teeth, only if gear, cog or teeth are mentioned
    wedge: door stop, wedge, ramp
    table: table, desk, stool, bench, chair
    rook: the chess piece rook (Turm, tour, torre, kale)
    pawn: the chess piece pawn (Bauer, pion, peón, piyon)
    lighthouse: lighthouse
    rocket: rocket, spaceship
    trophy: trophy, winner's cup
    candlestick: candlestick, holder for a tall candle
    turned: any other round shape that gets wider and narrower: chess king, queen or bishop, tower, spinning top, column, cone, bottle
    letters: a single letter, number or word standing by itself
    custom: everything else, made of simple boxes and cylinders: house, robot, stairs, car, bridge
    """

    private static let sizeRules = """
    You are the design assistant of a CAD app for 3D printing. Fill in the sizes of one part. Everything is in millimetres. \
    Use every size the person gives, exactly as given, in the field it belongs to. A x B x C means width x depth x height. \
    "Outside" is the outer, "inside" the inner diameter. Choose sensible everyday sizes for what is not mentioned.
    """

    private static let changeRules = """
    You change the sizes of a 3D-printed part. Say which values change and how. Change only what the request asks for. Examples:
    "10 mm higher" → height, increaseBy, 10. "4 compartments" → compartments, setTo, 4. "twice as wide" → width, multiplyBy, 2. "without a lid" → lid, setTo, 0. \
    "2 Löcher mehr" → holeCount, increaseBy, 2. "nur 40 breit" → width, setTo, 40. "smaller" → width, depth and height, multiplyBy, 0.8.
    """

    @Generable struct Choice {
        var kind: ChosenKind
    }

    @Generable enum ChosenKind: String, CaseIterable {
        case box, plate, round, pot, tag, bracket, hook, stand, holder, comb, gear, wedge, table, rook, pawn, lighthouse, rocket, trophy, candlestick, turned, letters, custom
        var kind: PartPlan.Kind { PartPlan.Kind(rawValue: rawValue) ?? .custom }
        var figure: PartPlan.Figure? { PartPlan.Figure(rawValue: rawValue) }
    }

    /// The questions for one kind of part.
    protocol PartSizes: Generable {
        func fill(_ p: inout PartPlan)
    }

    private static func type(for kind: PartPlan.Kind) -> any PartSizes.Type {
        switch kind {
        case .box: BoxSizes.self
        case .plate: PlateSizes.self
        case .round: RoundSizes.self
        case .pot: PotSizes.self
        case .tag: TagSizes.self
        case .bracket: BracketSizes.self
        case .hook: HookSizes.self
        case .stand: StandSizes.self
        case .holder: HolderSizes.self
        case .comb: CombSizes.self
        case .gear: GearSizes.self
        case .wedge: WedgeSizes.self
        case .table: TableSizes.self
        case .turned: TurnedSizes.self
        case .letters: LetterSizes.self
        case .custom: CustomSizes.self
        }
    }

    @Generable struct FigureSizes {
        @Guide(description: "Height of the whole part; 0 if the request doesn't say") var height: Double
        @Guide(description: "Diameter at the widest place; 0 if the request doesn't say") var diameter: Double
        @Guide(description: "Diameter of the opening at the top, for example for a candle; 0 if the request doesn't say") var opening: Double
    }

    @Generable struct BoxSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Outer width") var width: Double
        @Guide(description: "Outer depth") var depth: Double
        @Guide(description: "Outer height") var height: Double
        @Guide(description: "Wall thickness, usually 2") var wallThickness: Double
        @Guide(description: "Rounding of the upright corners, 0 for sharp, usually 4") var cornerRadius: Double
        @Guide(description: "Number of compartments, 1 if none are mentioned", .range(1...12)) var compartments: Int
        @Guide(description: "true only if a lid or cover is wanted") var lid: Bool
        @Guide(description: "Number of holes in the floor, usually 0", .range(0...12)) var floorHoles: Int
        func fill(_ p: inout PartPlan) {
            p.name = name; p.width = width; p.depth = depth; p.height = height; p.wall = wallThickness
            p.radius = cornerRadius; p.count = compartments; p.extra = lid; p.holes = floorHoles
        }
    }

    @Generable struct PlateSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Width") var width: Double
        @Guide(description: "Depth") var depth: Double
        @Guide(description: "Thickness, usually 4") var thickness: Double
        @Guide(description: "Rounding of the corners, 0 for sharp, usually 5") var cornerRadius: Double
        @Guide(description: "How many holes, 0 if none are mentioned", .range(0...24)) var holeCount: Int
        @Guide(description: "Diameter of the holes") var holeDiameter: Double
        @Guide(description: "Lettering on the plate, empty if none is mentioned") var text: String
        func fill(_ p: inout PartPlan) {
            p.name = name; p.width = width; p.depth = depth; p.height = thickness; p.radius = cornerRadius
            p.holes = holeCount; p.holeDiameter = holeDiameter; p.text = text
        }
    }

    @Generable struct RoundSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Outer diameter") var outerDiameter: Double
        @Guide(description: "Diameter of the hole through the middle (inside), 0 if it is solid") var innerDiameter: Double
        @Guide(description: "Height or length") var height: Double
        func fill(_ p: inout PartPlan) { p.name = name; p.width = outerDiameter; p.inner = innerDiameter; p.height = height }
    }

    @Generable struct PotSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Diameter at the top") var topDiameter: Double
        @Guide(description: "Diameter at the bottom; the same as the top for a straight cup, smaller for a plant pot") var bottomDiameter: Double
        @Guide(description: "Height") var height: Double
        @Guide(description: "Wall thickness, usually 2.4") var wallThickness: Double
        @Guide(description: "Drain holes: 4 for plants, 0 for cups, bowls and vases", .range(0...9)) var drainHoles: Int
        @Guide(description: "true only if a saucer is wanted") var saucer: Bool
        func fill(_ p: inout PartPlan) {
            p.name = name; p.width = topDiameter; p.depth = bottomDiameter; p.height = height; p.wall = wallThickness
            p.holes = drainHoles; p.extra = saucer
        }
    }

    @Generable struct TagSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "The words that go on the tag, exactly as written in the request") var text: String
        @Guide(description: "Width, usually 60") var width: Double
        @Guide(description: "Height of the tag's face, usually 20") var depth: Double
        @Guide(description: "Thickness, usually 3") var thickness: Double
        @Guide(description: "true if it has a hole for a key ring or a cord") var ringHole: Bool
        func fill(_ p: inout PartPlan) {
            p.name = name; p.text = text; p.width = width; p.depth = depth; p.height = thickness; p.holes = ringHole ? 1 : 0
        }
    }

    @Generable struct BracketSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Length of the leg along the shelf, usually 50") var shelfLeg: Double
        @Guide(description: "Length of the leg along the wall, usually 50") var wallLeg: Double
        @Guide(description: "Width, usually 30") var width: Double
        @Guide(description: "Material thickness, usually 5") var thickness: Double
        @Guide(description: "Screw holes in each leg, usually 2", .range(0...4)) var holesPerLeg: Int
        @Guide(description: "true for reinforcing ribs, usually true") var ribs: Bool
        func fill(_ p: inout PartPlan) {
            p.name = name; p.depth = shelfLeg; p.height = wallLeg; p.width = width; p.wall = thickness; p.holes = holesPerLeg; p.extra = ribs
        }
    }

    @Generable struct HookSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Inside opening of the hook: the diameter of the pole, or 25 for a coat, 40 for headphones") var opening: Double
        @Guide(description: "Width, usually 20") var width: Double
        @Guide(description: "Height of the plate on the wall, usually 70") var plateHeight: Double
        @Guide(description: "Material thickness, usually 5") var thickness: Double
        @Guide(description: "Number of screw holes, usually 2; 0 if it is glued", .range(0...4)) var screwHoles: Int
        func fill(_ p: inout PartPlan) {
            p.name = name; p.inner = opening; p.width = width; p.height = plateHeight; p.wall = thickness; p.holes = screwHoles
        }
    }

    @Generable struct StandSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Width: 75 for a phone (Handy, Smartphone), 140 only for a tablet or iPad") var width: Double
        @Guide(description: "Length of the back it leans on: 85 for a phone (Handy, Smartphone), 130 only for a tablet or iPad") var backLength: Double
        @Guide(description: "Thickness of the device with its case, usually 12") var deviceThickness: Double
        @Guide(description: "Lean of the back in degrees from the table, usually 65", .range(40...85)) var angle: Int
        func fill(_ p: inout PartPlan) {
            p.name = name; p.width = width; p.height = backLength; p.inner = deviceThickness; p.angle = Double(angle)
        }
    }

    @Generable struct HolderSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "How many things it holds", .range(1...48)) var count: Int
        @Guide(description: "Diameter of each hole: 10 for pens, 14.5 for AA batteries, 11 for AAA batteries") var holeDiameter: Double
        @Guide(description: "Height of the block, usually 40") var height: Double
        @Guide(description: "Space between the holes, usually 4") var spacing: Double
        func fill(_ p: inout PartPlan) { p.name = name; p.count = count; p.inner = holeDiameter; p.height = height; p.wall = spacing }
    }

    @Generable struct CombSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "How many cables, usually 3", .range(1...16)) var cables: Int
        @Guide(description: "Diameter of a cable, usually 5") var cableDiameter: Double
        @Guide(description: "Depth of the part, usually 12") var depth: Double
        func fill(_ p: inout PartPlan) { p.name = name; p.count = cables; p.inner = cableDiameter; p.depth = depth }
    }

    @Generable struct GearSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Number of teeth", .range(8...60)) var teeth: Int
        @Guide(description: "Outer diameter, usually 50") var outerDiameter: Double
        @Guide(description: "Diameter of the shaft, axle, bore or hole in the middle, usually 5, 0 for none") var shaftDiameter: Double
        @Guide(description: "Thickness of the wheel, usually 6") var thickness: Double
        func fill(_ p: inout PartPlan) { p.name = name; p.count = teeth; p.width = outerDiameter; p.height = thickness; p.inner = shaftDiameter }
    }

    @Generable struct WedgeSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Length of the slope, usually 100") var length: Double
        @Guide(description: "Width, usually 40") var width: Double
        @Guide(description: "Height at the thick end, usually 25") var height: Double
        func fill(_ p: inout PartPlan) { p.name = name; p.depth = length; p.width = width; p.height = height }
    }

    @Generable struct TableSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Width of the top or seat, usually 100 for a small table, 40 for a doll's chair") var width: Double
        @Guide(description: "Depth of the top or seat") var depth: Double
        @Guide(description: "Height from the ground to the top of the seat or table top, usually 60") var height: Double
        @Guide(description: "Thickness of the top, usually 4") var topThickness: Double
        @Guide(description: "Thickness of a leg, usually 8") var legThickness: Double
        @Guide(description: "Back rest: true for a chair (Stuhl, chaise, silla, sedia), false for a table, stool or bench") var backRest: Bool
        func fill(_ p: inout PartPlan) {
            p.name = name; p.width = width; p.depth = depth; p.height = height; p.wall = topThickness; p.inner = legThickness
            p.radius = backRest ? height * 0.9 : 0
        }
    }

    @Generable struct TurnedRing {
        @Guide(description: "What it is, one word: foot, body, neck, head, roof, tip …") var role: String
        @Guide(description: "Diameter at its lower end", .range(0...400)) var lowerDiameter: Double
        @Guide(description: "Diameter at its upper end; smaller if it narrows, 0 for a point", .range(0...400)) var upperDiameter: Double
        @Guide(description: "Its height", .range(1...400)) var height: Double
    }

    @Generable struct TurnedSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Height of the whole part, usually 60") var totalHeight: Double
        @Guide(description: "The outline from the ground up. A rook: wide foot, narrow body, wide head. A lighthouse: wide tower that narrows, a wider gallery, a narrow lamp room, a pointed roof.", .count(3...6)) var sections: [TurnedRing]
        @Guide(description: "Diameter of an opening at the top, for example for a candle; 0 for none") var opening: Double
        func fill(_ p: inout PartPlan) {
            p.name = name; p.height = totalHeight; p.inner = opening
            p.rings = sections.map { .init(bottom: $0.lowerDiameter, top: $0.upperDiameter, height: $0.height) }
        }
    }

    @Generable struct LetterSizes: PartSizes {
        @Guide(description: "The letter, number or word itself, exactly as in the request") var text: String
        @Guide(description: "Height of the letters, usually 40") var letterHeight: Double
        @Guide(description: "Thickness, usually 6") var thickness: Double
        func fill(_ p: inout PartPlan) { p.name = text; p.text = text; p.height = letterHeight; p.wall = thickness }
    }

    @Generable enum LayerPlace: String, CaseIterable {
        case middle, leftAndRight, backEdge
    }

    @Generable struct Layer {
        @Guide(description: "What it is, one word: foot, leg, seat, body, neck, head, roof …") var role: String
        @Guide(description: "true if it is round like a cylinder, false if it is a box") var round: Bool
        @Guide(description: "middle for one piece; leftAndRight for two arms or legs; backEdge for a piece along the back") var place: LayerPlace
        @Guide(description: "Width of one piece, or its diameter", .range(1...400)) var width: Double
        @Guide(description: "Depth of one piece, or its diameter", .range(1...400)) var depth: Double
        @Guide(description: "Height of this layer alone", .range(1...400)) var height: Double
    }

    @Generable struct CustomSizes: PartSizes {
        @Guide(description: "Name of the part, at most three words, in the language of the request") var name: String
        @Guide(description: "Height of the whole part, usually 60") var totalHeight: Double
        @Guide(description: "The part in layers from the ground up; each layer stands on the one before. Only different layers, no repetition.", .count(2...7)) var layers: [Layer]
        @Guide(description: "Diameter of a round opening from the top, 0 for none") var opening: Double
        func fill(_ p: inout PartPlan) {
            p.name = name
            p.pieces = PartLayer.pieces(layers.map {
                PartLayer(round: $0.round, place: .init(rawValue: $0.place.rawValue) ?? .middle, width: $0.width, depth: $0.depth, height: $0.height)
            }, total: totalHeight, opening: opening)
        }
    }
}
