import Foundation
import simd

/// How the 3D view draws the model.
enum ViewMode: String, CaseIterable, Identifiable {
    /// The modelling look: black edge lines, grid, selection colours.
    case working
    /// The picture look: no edges or grid, physically based shading, studio reflections, a clean backdrop.
    case render
    var id: String { rawValue }
}

/// What stands behind the model in the render look.
enum RenderBackground: String, CaseIterable, Identifiable {
    case studioLight, studioDark, werkBlue, transparent
    var id: String { rawValue }

    /// Top and bottom colour of the backdrop gradient (display values).
    var gradient: (top: SIMD3<Float>, bottom: SIMD3<Float>) {
        switch self {
        case .studioLight: (SIMD3(0.955, 0.96, 0.968), SIMD3(0.79, 0.80, 0.825))
        case .studioDark: (SIMD3(0.165, 0.175, 0.195), SIMD3(0.045, 0.05, 0.06))
        case .werkBlue: (SIMD3(0.18, 0.455, 0.941), SIMD3(0.09, 0.247, 0.62))
        // Only used for the checkerboard's stand-in colours in pickers.
        case .transparent: (SIMD3(0.90, 0.90, 0.90), SIMD3(0.80, 0.80, 0.80))
        }
    }

    /// A soft bright spot behind the model (multiplies the gradient at the centre).
    var glow: Float {
        switch self {
        case .studioLight: 0.045
        case .studioDark: 0.9
        case .werkBlue: 0.22
        case .transparent: 0
        }
    }

    /// How bright the room is besides the light cards (1 = light studio).
    var ambient: Float {
        switch self {
        case .studioLight, .transparent: 1.0
        case .studioDark: 0.5
        case .werkBlue: 0.85
        }
    }

    /// Darkness of the contact shadow on this backdrop.
    var shadowStrength: Float {
        switch self {
        case .studioLight, .transparent: 0.27
        case .studioDark: 0.42
        case .werkBlue: 0.32
        }
    }
}

/// What a body is made of, for the render look. The body keeps its colour; the material decides
/// how that colour reacts to light. Stored in the file by its raw value (`BodyStyle.material`).
enum RenderMaterial: String, CaseIterable, Identifiable {
    case plaMatte, plaSilk, petg, resin, metal, wood, rubber, clear
    var id: String { rawValue }

    /// The material used when a body has none chosen yet.
    static let standard = RenderMaterial.plaMatte

    /// 0 = mirror, 1 = chalk.
    var roughness: Float {
        switch self {
        case .plaMatte: 0.62
        case .plaSilk: 0.26
        case .petg: 0.2
        case .resin: 0.3
        case .metal: 0.36      // satin, like brushed aluminium
        case .wood: 0.85
        case .rubber: 0.92
        case .clear: 0.07
        }
    }

    /// 0 = plastic (white highlights), 1 = metal (highlights take the body colour).
    var metallic: Float {
        switch self {
        case .metal: 1
        case .plaSilk: 0.45
        default: 0
        }
    }

    /// A second, glossy layer on top (lacquer).
    var clearcoat: Float {
        switch self {
        case .petg: 0.5
        case .resin: 0.8
        case .clear: 1
        default: 0
        }
    }

    /// A soft glow at grazing angles (velvet, rubber).
    var sheen: Float {
        switch self {
        case .plaSilk: 0.25
        case .rubber: 0.3
        case .wood: 0.1
        default: 0
        }
    }

    /// 1 = solid. Only "clear" lets the backdrop through.
    var opacity: Float { self == .clear ? 0.3 : 1 }

    /// Shader variant: 0 plain, 1 wood grain, 2 clear.
    var kind: Float {
        switch self {
        case .wood: 1
        case .clear: 2
        default: 0
        }
    }

    /// The colour the light sees: wood-fill pulls every colour towards wood, rubber is a bit darker.
    func tinted(_ color: SIMD3<Float>) -> SIMD3<Float> {
        switch self {
        case .wood: simd_mix(color, SIMD3(0.63, 0.45, 0.29), SIMD3(repeating: 0.55))
        case .rubber: color * 0.82
        default: color
        }
    }

    /// The working look only hints at the material with its highlight: (sharpness, strength).
    var workingHighlight: SIMD2<Float> {
        switch self {
        case .plaMatte: SIMD2(28, 0.10)
        case .plaSilk: SIMD2(90, 0.42)
        case .petg: SIMD2(120, 0.38)
        case .resin: SIMD2(150, 0.45)
        case .metal: SIMD2(60, 0.5)
        case .wood: SIMD2(14, 0.04)
        case .rubber: SIMD2(10, 0.05)
        case .clear: SIMD2(160, 0.55)
        }
    }

    /// The highlight the working look had before materials existed (bodies without a material).
    static let defaultWorkingHighlight = SIMD2<Float>(48, 0.16)
}

extension BodyStyle {
    /// The chosen material, or nil if none was chosen (old files) or this version doesn't know it.
    var renderMaterial: RenderMaterial? {
        get { material.flatMap(RenderMaterial.init(rawValue:)) }
        set { material = newValue?.rawValue }
    }
}
