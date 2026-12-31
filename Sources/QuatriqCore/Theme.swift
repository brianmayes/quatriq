// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// How the whole room looks: the plate, the light on it, what's behind it, and the controls.
public enum Theme: String, CaseIterable, Identifiable, Sendable {
    case studio, glass, gold, blueprint, carbon, night, spool
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .studio: "Studio"; case .glass: "Glass"; case .gold: "Gold Plate"; case .blueprint: "Blueprint"
        case .carbon: "Carbon"; case .night: "Night Shift"; case .spool: "My Spools"
        }
    }
    /// Night Shift has no day.
    public var isAlwaysDark: Bool { self == .night }

    /// Every color a theme needs. The words on `paper`, `sheet` and `row` are always the system's black or white.
    public struct Palette: Equatable, Sendable {
        public var skyTop, skyBottom, plate, line, paper, sheet, row, button, onButton: RGB
    }
    /// `spool` is the filament that My Spools dresses up in.
    public func palette(dark: Bool, spool c: RGB = RGB(r: 240, g: 113, b: 31)) -> Palette {
        func p(_ s: String) -> Palette {
            let v = s.split(separator: " ").map { RGB(hex: String($0))! }
            return Palette(skyTop: v[0], skyBottom: v[1], plate: v[2], line: v[3], paper: v[4], sheet: v[5], row: v[6], button: v[7], onButton: v[8])
        }
        let dark = dark || isAlwaysDark
        switch self {
        case .studio: return p(dark ? "111111 111111 3D3D3D 5C5C5C 000000 000000 1C1C1E FFFFFF 000000" : "ECECEC ECECEC CCCCCC 9E9E9E FFFFFF F2F2F7 FFFFFF 000000 FFFFFF")
        case .glass: return p(dark ? "2B333B 0B0E11 56626D 8FA0AE 14181C 14181C 262C32 FFFFFF 0B0E11" : "F4F7F9 C4D0D9 DCE6EC 8DA0AE FFFFFF E9EFF3 FFFFFF 10161B FFFFFF")
        case .gold: return p(dark ? "2A2117 0E0B07 A87B2C 6F4F18 15110B 15110B 272015 E9B955 1B1405" : "F8F2E6 E4D6BB C2923C 8A6420 FFFCF5 F5EDDD FFFCF5 5B3F0C FFFFFF")
        case .blueprint: return p(dark ? "123B70 0A2447 0F3566 8DB6E8 0C2A52 0C2A52 153B6C F2F7FF 0C2A52" : "F6F4EC E6E3D6 FBFAF4 2F62A8 FCFBF6 F1EFE5 FFFFFF 1D4682 FFFFFF")
        case .carbon: return p(dark ? "26282B 0A0B0C 1B1D1F 3A3E42 0F1011 0F1011 202224 E4E7EA 0F1011" : "E3E5E7 B4B9BE 24272A 4B5055 F7F8F9 E4E6E8 FFFFFF 1B1E21 FFFFFF")
        case .night: return p("0A0C10 030405 16191E 2F3742 08090C 08090C 171A20 CFE4FF 08090C")
        case .spool:
            let ink = RGB(r: 10, g: 10, b: 11), white = RGB(r: 255, g: 255, b: 255)
            let paper = dark ? ink.mixed(c, 0.12) : white.mixed(c, 0.05)
            // A pale spool on light, or a dark one on dark, steps away from the paper until a button in it can be seen.
            var b = c, n = 0
            while b.contrast(paper) < 3, n < 40 { b = b.mixed(dark ? white : ink, 0.08); n += 1 }
            return Palette(skyTop: dark ? ink.mixed(c, 0.34) : white.mixed(c, 0.16), skyBottom: dark ? ink.mixed(c, 0.08) : white.mixed(c, 0.42),
                           plate: (dark ? RGB(r: 54, g: 54, b: 56) : RGB(r: 226, g: 226, b: 227)).mixed(c, 0.22), line: (dark ? RGB(r: 110, g: 110, b: 112) : RGB(r: 140, g: 140, b: 142)).mixed(c, 0.4),
                           paper: paper, sheet: dark ? ink.mixed(c, 0.12) : white.mixed(c, 0.14), row: dark ? RGB(r: 32, g: 32, b: 34).mixed(c, 0.12) : white,
                           button: b, onButton: b.contrast(white) >= 3.9 ? white : ink)   // the button's words are big and bold, so white can win a close one
        }
    }
    /// The most colorful of the spools, which makes the best dress.
    public static func brightest(_ c: [RGB]) -> RGB? {
        c.max { Int(max($0.r, $0.g, $0.b)) - Int(min($0.r, $0.g, $0.b)) < Int(max($1.r, $1.g, $1.b)) - Int(min($1.r, $1.g, $1.b)) }
    }
}

extension RGB {
    public func mixed(_ o: RGB, _ k: Double) -> RGB {
        func m(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(a) + (Double(b) - Double(a)) * k).rounded()) }
        return RGB(r: m(r, o.r), g: m(g, o.g), b: m(b, o.b))
    }
    /// How far apart two colors are for reading, from 1 to 21, the way WCAG counts it.
    public func contrast(_ o: RGB) -> Double {
        let a = luminance, b = o.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
