import Foundation

extension PartPlan {
    /// Well-known shapes with a fixed outline. The language model recognises them but can't draw them, so their
    /// proportions are here; size, opening and later changes work as for every other `turned` part.
    enum Figure: String, Codable, CaseIterable, Sendable {
        case rook, pawn, lighthouse, rocket, trophy, candlestick

        /// Its names in the languages of the app. A word that says it plainly needs no language model.
        private var words: String {
            switch self {
            case .rook: "chess rook|\\brook\\b|schachturm|tour d.[ée]checs|torre degli scacchi|torre de(l)? ajedrez|torre de xadrez|schaaktoren|satranç kalesi|wież[aęy] szachow|チェスのルーク|ルーク|체스 룩|国际象棋的车|西洋棋的城堡|रूक|قلعة شطرنج|benteng catur"
            case .pawn: "chess pawn|\\bpawn\\b|schachbauer|bauer.*schach|pion d.[ée]checs|pedone|pe[óo]n de ajedrez|peão|schaakpion|satranç piyonu|pion(ek|ka)? szachow|ポーン|체스 폰|国际象棋的兵|西洋棋的兵|प्यादा|بيدق|pion catur"
            case .lighthouse: "lighthouse|leuchtturm|\\bphare\\b|\\bfaro\\b|\\bfarol\\b|vuurtoren|deniz feneri|latarni[aęi] morsk|灯台|등대|灯塔|燈塔|लाइटहाउस|प्रकाशस्तंभ|منارة|mercusuar"
            case .rocket: "\\brocket\\b|rakete|fusée|\\brazzo\\b|cohete|foguete|\\braket\\b|\\broket\\b|rakiet|ロケット|로켓|火箭|रॉकेट|صاروخ"
            case .trophy: "troph|pokal|trofe|troféu|\\bpuchar|トロフィー|트로피|奖杯|獎盃|ट्रॉफ|\\bpiala\\b"
            case .candlestick: "candlestick|kerzenst[äa]nder|bougeoir|candeliere|candelero|castiçal|kandelaar|şamdan|świecznik|燭台|촛대|烛台|燭臺|मोमबत्ती स्टैंड|شمعدان"
            }
        }

        /// The figure a request names, unless it is only a picture on or a holder for something else ("rocket keyring").
        static func named(in request: String) -> Figure? {
            func has(_ pattern: String) -> Bool { request.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
            guard !has("holder|halter|stand f|box|tag|ring|schild|anhänger|porte|support|soporte|suporte|supporto|houder|tutucu|uchwyt|用|ホルダー|홀더|for a |für (ein|mein)") else { return nil }
            let hits = allCases.filter { has($0.words) }
            return hits.count == 1 ? hits[0] : nil
        }

        /// Usual height in mm.
        var height: Double {
            switch self {
            case .rook: 60
            case .pawn: 50
            case .lighthouse: 120
            case .rocket: 110
            case .trophy: 100
            case .candlestick: 70
            }
        }

        /// Rings from the ground up: lower diameter, upper diameter, height, all as parts of the whole height.
        /// The last one of the pawn is its round head: neck, nothing, height.
        var outline: [(Double, Double, Double)] {
            switch self {
            case .rook:
                [(0.60, 0.60, 0.08), (0.54, 0.42, 0.07), (0.36, 0.29, 0.43), (0.41, 0.41, 0.04), (0.33, 0.46, 0.08), (0.46, 0.46, 0.30)]
            case .pawn:
                [(0.62, 0.62, 0.09), (0.54, 0.34, 0.12), (0.28, 0.20, 0.30), (0.38, 0.38, 0.05), (0.16, 0, 0.44)]
            case .lighthouse:
                [(0.46, 0.46, 0.05), (0.36, 0.22, 0.60), (0.33, 0.33, 0.03), (0.17, 0.17, 0.14), (0.26, 0.26, 0.015), (0.24, 0.03, 0.15), (0.03, 0.03, 0.015)]
            case .rocket:
                [(0.20, 0.15, 0.05), (0.20, 0.27, 0.15), (0.27, 0.30, 0.18), (0.30, 0.29, 0.17), (0.29, 0.25, 0.14), (0.25, 0.18, 0.12), (0.18, 0.09, 0.11), (0.09, 0.02, 0.08)]
            case .trophy:
                [(0.46, 0.46, 0.10), (0.40, 0.40, 0.04), (0.22, 0.10, 0.08), (0.10, 0.09, 0.12), (0.16, 0.16, 0.03), (0.12, 0.34, 0.12), (0.34, 0.48, 0.16), (0.48, 0.54, 0.35)]
            case .candlestick:
                [(0.90, 0.90, 0.06), (0.84, 0.50, 0.07), (0.26, 0.18, 0.34), (0.30, 0.30, 0.05), (0.20, 0.24, 0.12), (0.44, 0.50, 0.36)]
            }
        }

        /// Opening at the top, as a part of the height.
        var opening: Double {
            switch self {
            case .rook: 0.30
            case .trophy: 0.47
            case .candlestick: 0.32
            default: 0
            }
        }
    }

    init(_ figure: Figure, height: Double? = nil, opening: Double? = nil) {
        self.init(kind: .turned)
        self.figure = figure
        let sum = figure.outline.map(\.2).reduce(0, +), h = height ?? figure.height, f = h / sum
        rings = figure.outline.map { Ring(bottom: $0.0 * f, top: $0.1 * f, height: $0.2 * f) }
        inner = opening ?? figure.opening * f
    }

    /// Sizes for a figure straight from the request. nil: too many numbers to know which is which.
    static func figure(_ figure: Figure, request: String) -> PartPlan? {
        let numbers = RequestReader.numbers(in: request)
        guard let n = numbers.first else { return PartPlan(figure) }
        guard numbers.count == 1 else { return nil }
        // A lone small number for a candlestick is the candle.
        if figure == .candlestick, n < 45 { return PartPlan(figure, height: max(70, n / 0.32), opening: n) }
        var p = PartPlan(figure, height: n)
        if RequestReader.speaksOfDiameter(request), let knob = p.knobs.first(where: { $0.name == "diameter" }) {
            p = PartPlan(figure)
            let f = n / knob.get(p)
            p = PartPlan(figure, height: figure.height * f)
        }
        return p
    }
}

extension RequestReader {
    /// Diameter or width in the languages of the app.
    static func speaksOfDiameter(_ request: String) -> Bool {
        request.range(of: "diam|durchmess|breit|wide|width|larg|anch|breed|doorsnee|çap|geniş|średnic|szerok|ø|直径|直徑|幅|宽|寬|지름|너비|폭|व्यास|चौड़|قطر|عرض|lebar",
                      options: [.regularExpression, .caseInsensitive]) != nil
    }
}
