import Foundation

/// Parses what people type into number fields: `20+5`, `50/2`, `(10+2)*3`, `1in`, `12,5`, `2 cm`.
/// Lengths come back in millimetres; a bare number uses `defaultUnit`.
/// Angles: `parseAngle` returns radians from degrees.
enum Expression {
    static func parseLength(_ text: String, defaultUnit: LengthUnit = .mm) -> Double? {
        var p = Parser(text: text, unitScale: defaultUnit.millimetres, angles: false)
        return p.parse()
    }

    static func parseAngle(_ text: String) -> Double? {
        var p = Parser(text: text, unitScale: 1, angles: true)
        guard let deg = p.parse() else { return nil }
        return deg * .pi / 180
    }

    static func parseNumber(_ text: String) -> Double? {
        var p = Parser(text: text, unitScale: 1, angles: true)
        return p.parse()
    }

    private struct Parser {
        let chars: [Character]
        var i = 0
        let unitScale: Double
        let angles: Bool

        init(text: String, unitScale: Double, angles: Bool) {
            // A comma is a decimal separator (German/French), never a list separator here.
            let cleaned = text.replacingOccurrences(of: ",", with: ".")
                .replacingOccurrences(of: "×", with: "*")
                .replacingOccurrences(of: "÷", with: "/")
                .replacingOccurrences(of: "−", with: "-")
                .replacingOccurrences(of: "°", with: "")
            // Arabic, Hindi … digits count like 0–9.
            chars = cleaned.replacingOccurrences(of: "٫", with: ".").lowercased().map { c in
                if !c.isASCII, let d = c.wholeNumberValue, (0...9).contains(d) { return Character("\(d)") }
                return c
            }
            self.unitScale = unitScale
            self.angles = angles
        }

        /// A value with the unit it was typed in (nil: a plain number). With a unit, `v` is in millimetres.
        /// Plain numbers get the design's unit once, at the end, so `3*(1+1)` in cm is 6 cm.
        struct Quantity { var v: Double; var unit: Double? }

        mutating func parse() -> Double? {
            guard let q = expression() else { return nil }
            skipSpaces()
            let v = q.unit == nil ? q.v * unitScale : q.v
            return i == chars.count && v.isFinite ? v : nil
        }

        mutating func skipSpaces() { while i < chars.count, chars[i] == " " { i += 1 } }

        mutating func expression() -> Quantity? {
            guard var q = term() else { return nil }
            while true {
                skipSpaces()
                guard i < chars.count, chars[i] == "+" || chars[i] == "-" else { return q }
                let op = chars[i]; i += 1
                guard var r = term() else { return nil }
                // "1in + 5": the plain number means the design's unit.
                if q.unit == nil, r.unit != nil { q = Quantity(v: q.v * unitScale, unit: 1) }
                if r.unit == nil, q.unit != nil { r = Quantity(v: r.v * unitScale, unit: 1) }
                q.v = op == "+" ? q.v + r.v : q.v - r.v
            }
        }

        mutating func term() -> Quantity? {
            guard var q = factor() else { return nil }
            while true {
                skipSpaces()
                guard i < chars.count, chars[i] == "*" || chars[i] == "/" else { return q }
                let op = chars[i]; i += 1
                guard let r = factor() else { return nil }
                if op == "*" {
                    if q.unit != nil, r.unit != nil { return nil }  // an area is not a length
                    q = Quantity(v: q.v * r.v, unit: q.unit ?? r.unit)
                } else {
                    if r.v == 0 { return nil }
                    if q.unit == nil, let u = r.unit {
                        q = Quantity(v: q.v / (r.v / u) * u, unit: u)  // "1/2in" is half an inch
                    } else if q.unit != nil, r.unit != nil {
                        q = Quantity(v: q.v / r.v, unit: nil)
                    } else {
                        q.v /= r.v
                    }
                }
            }
        }

        mutating func factor() -> Quantity? {
            skipSpaces()
            guard i < chars.count else { return nil }
            if chars[i] == "-" { i += 1; return factor().map { Quantity(v: -$0.v, unit: $0.unit) } }
            if chars[i] == "+" { i += 1; return factor() }
            if chars[i] == "(" {
                i += 1
                guard let q = expression() else { return nil }
                skipSpaces()
                guard i < chars.count, chars[i] == ")" else { return nil }
                i += 1
                return q
            }
            var s = ""
            while i < chars.count, chars[i].isNumber || chars[i] == "." { s.append(chars[i]); i += 1 }
            guard let n = Double(s) else { return nil }
            skipSpaces()
            if let scale = unit() { return Quantity(v: n * scale, unit: scale) }
            return Quantity(v: n, unit: nil)
        }

        mutating func unit() -> Double? {
            if angles { return nil }
            let rest = String(chars[i...])
            for (name, mm) in [("mm", 1.0), ("cm", 10.0), ("in", 25.4), ("\"", 25.4), ("m", 1000.0)] where rest.hasPrefix(name) {
                i += name.count
                return mm
            }
            return nil
        }
    }
}
