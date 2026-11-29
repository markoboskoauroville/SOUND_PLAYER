// Shared.swift: VENDORED UNCHANGED from Sound Recorder (Mantra) v21 (MANTRA_SOUND_RECORDER app/App.swift, app/Audio.swift),
// MANTRA_MANIFEST modules/one-module-everywhere.md: the colours, the slider, the meter and the Accessibility button.
// A fix here goes back to Sound Recorder too, and the other way round.
import SwiftUI

enum Ink {
    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
    static let ground = hex(0x1F1F20)     // SoundSource's window
    static let panel = hex(0x2A2A2B)      // its rounded sections
    static let line = hex(0x3A3A3C)
    static let rowGrey = hex(0x353536)    // the Output row
    static let rowGreen = hex(0x346A47)   // the Input row, green as SoundSource's
    static let tile = hex(0x48484A)
    static let well = hex(0x161617)       // under the meters and the waveform
    static let text = hex(0xECECEC)
    static let dim = hex(0x9A9A9E)
    static let green = hex(0x33D17A)      // CAMERA: on
    static let grey = hex(0x7A8087)       // off
    static let amber = hex(0xE8A33D)      // warning
    static let dark = hex(0x33383E)       // cannot act
    static let red = hex(0xFF3B30)        // recording
    static let ring = hex(0xC8CDD2)
}

/// A stereo meter in dBFS: the bar falls 24 dB a second, the peak tick holds 1.5 s.
struct Meter {
    var l: Float = -90, r: Float = -90
    var holdL: Float = -90, holdR: Float = -90
    var holdAgeL = 0.0, holdAgeR = 0.0
    /// v19: the mono mix ((L+R)/2) for the single bar while Mono is selected
    var m: Float = -90, holdM: Float = -90, holdAgeM = 0.0

    static func db(_ x: Float) -> Float { x > 0.00003 ? 20 * log10(x) : -90 }

    mutating func feed(_ pl: Float, _ pr: Float, dt: Double) {
        let fall = Float(24 * dt)
        l = max(Self.db(pl), l - fall); r = max(Self.db(pr), r - fall)
        holdAgeL += dt; holdAgeR += dt
        if l >= holdL || holdAgeL > 1.5 { holdL = l; holdAgeL = 0 }
        if r >= holdR || holdAgeR > 1.5 { holdR = r; holdAgeR = 0 }
        m = max(Self.db((pl + pr) / 2), m - fall); holdAgeM += dt
        if m >= holdM || holdAgeM > 1.5 { holdM = m; holdAgeM = 0 }
    }
}

/// SoundSource's slider: a green track up to the value, a white knob; a click or drag sets it.
struct VolumeSlider: View {
    var label = "Volume"
    let value: Float
    var zeroAt: Float? = nil                     // v11: the 0 dB mark; right of it the boost, in amber
    let set: (Float) -> Void
    var body: some View {
        GeometryReader { g in
            let knobW: CGFloat = 20, w = max(1, g.size.width - knobW)
            let x = w * CGFloat(min(max(value, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.well).frame(height: 5).padding(.horizontal, knobW / 2)
                if let z = zeroAt, value > z {
                    Capsule().fill(Ink.amber).frame(width: x + knobW / 2, height: 5)
                    Capsule().fill(Ink.green).frame(width: w * CGFloat(z) + knobW / 2, height: 5)
                } else {
                    Capsule().fill(Ink.green).frame(width: x + knobW / 2, height: 5)
                }
                if let z = zeroAt {
                    Rectangle().fill(Ink.text.opacity(0.7)).frame(width: 1.5, height: 13).offset(x: w * CGFloat(z) + knobW / 2)
                }
                RoundedRectangle(cornerRadius: 5).fill(Color.white).frame(width: knobW, height: 14)
                    .shadow(color: .black.opacity(0.4), radius: 1, y: 1).offset(x: x)
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in set(Float((v.location.x - knobW / 2) / w)) })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(String(format: "%.0f %%  of the scale", value * 100))
        .accessibilityAdjustableAction { d in set(value + (d == .increment ? 0.05 : -0.05)) }
    }
}

/// Two bars, left over right (v19: one bar, the L+R mix, while Mono is selected): green to -12 dBFS, amber to -3, red above; the white tick is the held peak.
struct MeterView: View {
    let m: Meter
    var mono = false
    static func x(_ db: Float) -> CGFloat { CGFloat(min(max((db + 60) / 60, 0), 1)) }

    var body: some View {
        Canvas { c, size in
            let bars: [(Float, Float)] = mono ? [(m.m, m.holdM)] : [(m.l, m.holdL), (m.r, m.holdR)]
            let h = mono ? size.height : (size.height - 3) / 2
            for (i, (lvl, hold)) in bars.enumerated() {
                let y = CGFloat(i) * (h + 3)
                let track = CGRect(x: 0, y: y, width: size.width, height: h)
                c.fill(Path(roundedRect: track, cornerRadius: 2), with: .color(Ink.well))
                let w = size.width * Self.x(lvl)
                let zones: [(Float, Float, Color)] = [(-60, -12, Ink.green), (-12, -3, Ink.amber), (-3, 0, Ink.red)]
                for (a, b, col) in zones {
                    let x0 = size.width * Self.x(a), x1 = min(size.width * Self.x(b), w)
                    if x1 > x0 { c.fill(Path(CGRect(x: x0, y: y, width: x1 - x0, height: h)), with: .color(col)) }
                }
                if hold > -60 {
                    let hx = min(size.width - 2, size.width * Self.x(hold))
                    c.fill(Path(CGRect(x: hx, y: y, width: 2, height: h)), with: .color(.white))
                }
            }
            // the scale's marks: -48 -36 -24 -12 -6 -3, faint
            for db: Float in [-48, -36, -24, -12, -6, -3] {
                let x = size.width * Self.x(db)
                c.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(Ink.ground.opacity(0.6)))
            }
        }
    }
}

extension View {
    func axButton(_ label: String, id: String, value: String? = nil, _ action: @escaping () -> Void) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
            .accessibilityValue(value ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}
