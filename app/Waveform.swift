// Waveform.swift: Sound Recorder's waveform (MANTRA_SOUND_RECORDER, `Wave`: 2 pt columns mirrored round the middle,
// green up to the playhead and grey after it, a white playhead), grown for a player: one lane per channel, a time
// ruler, zoom and scroll, the loop selection. One module: another app takes this file with Peaks.swift and Shared.swift.
import SwiftUI
import AppKit

func timeText(_ s: Double, tenths: Bool = true) -> String {
    let t = max(0, s), m = Int(t) / 60, h = m / 60
    let sec = tenths ? String(format: "%04.1f", floor(t.truncatingRemainder(dividingBy: 60) * 10) / 10) : String(format: "%02d", Int(t) % 60)
    return h > 0 ? String(format: "%d:%02d:", h, m % 60) + sec : "\(m):" + sec
}

struct WaveView: View {
    static let ruler: CGFloat = 22
    @ObservedObject var player: Player
    @ObservedObject var peaks: Peaks
    @ObservedObject var head: Head
    @ObservedObject var zoom: Zoom
    @State private var drag: (from: Double, to: Double, select: Bool)?

    var body: some View {
        GeometryReader { g in
            ZStack {
                Canvas { c, size in draw(c, size) }
                if player.loaded { WaveMouse(
                    down: { x, y, shift in
                        let f = frame(x, g.size.width)
                        drag = (f, f, shift || y < Self.ruler)
                    },
                    moved: { x in if drag != nil { drag!.to = frame(x, g.size.width) } },
                    up: { x in
                        guard let d = drag else { return }
                        drag = nil
                        let to = frame(x, g.size.width)
                        // a drag of a few points is a click: seek; a real drag on the ruler (or with Shift) selects
                        if d.select && abs(to - d.from) / zoom.length * g.size.width > 4 { player.select(d.from, to) } else { player.seek(to) }
                    },
                    zoomBy: { k, x in zoom.zoom(k, at: Double(x / max(1, g.size.width))) },
                    scrollBy: { dx in zoom.scroll(Double(-dx / max(1, g.size.width)) * zoom.length) }) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Waveform")
            .accessibilityIdentifier("waveform")
            .accessibilityValue("\(timeText(player.position)) of \(timeText(player.seconds))")
            .accessibilityAdjustableAction { d in player.skip(d == .increment ? 5 : -5) }
        }
    }

    private func frame(_ x: CGFloat, _ w: CGFloat) -> Double {
        min(max(0, zoom.start + Double(x / max(1, w)) * zoom.length), zoom.total)
    }

    private func draw(_ c: GraphicsContext, _ size: CGSize) {
        c.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8), with: .color(Ink.well))
        guard player.loaded, peaks.channels > 0 else { return }
        let w = size.width, top = Self.ruler
        func x(_ f: Double) -> CGFloat { CGFloat((f - zoom.start) / zoom.length) * w }
        // the selection under everything
        var sel: (Double, Double)? = player.selection.map { (Double($0.lowerBound), Double($0.upperBound)) }
        if let d = drag, d.select, abs(x(d.to) - x(d.from)) > 4 { sel = (min(d.from, d.to), max(d.from, d.to)) }
        let selInk = player.loop || drag != nil ? Ink.amber : Ink.grey
        if let s = sel {
            let a = max(0, x(s.0)), b = min(w, x(s.1))
            if b > a {
                c.fill(Path(CGRect(x: a, y: top, width: b - a, height: size.height - top)), with: .color(selInk.opacity(0.18)))
                c.fill(Path(CGRect(x: a, y: 0, width: b - a, height: top)), with: .color(selInk.opacity(0.45)))
            }
            for edge in [x(s.0), x(s.1)] where edge >= 0 && edge <= w {
                c.fill(Path(CGRect(x: min(edge, w - 1), y: 0, width: 1, height: size.height)), with: .color(selInk))
            }
        }
        // the ruler: a round step that leaves room for the numbers
        let secs = zoom.length / player.rate
        let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let step = steps.first { $0 / secs * Double(w) >= 76 } ?? 3600
        var t = (zoom.start / player.rate / step).rounded(.up) * step
        while t <= (zoom.start + zoom.length) / player.rate + 0.000001 {
            let px = x(t * player.rate)
            c.fill(Path(CGRect(x: px, y: top - 6, width: 1, height: 6)), with: .color(Ink.dim))
            let label = timeText(t + 0.0001, tenths: step < 1)
            if px + 56 < w { c.draw(Text(label).font(.system(size: 10, design: .monospaced)).foregroundColor(Ink.dim), at: CGPoint(x: px + 4, y: top / 2 - 1), anchor: .leading) }
            t += step
        }
        c.fill(Path(CGRect(x: 0, y: top - 0.5, width: w, height: 1)), with: .color(Ink.line))
        // the lanes: one per channel, a small gap between left and right
        let gap: CGFloat = 6, n = peaks.channels
        let lane = (size.height - top - gap * CGFloat(n - 1)) / CGFloat(n)
        let column: CGFloat = 2, played = x(head.frame)
        let cols = Int(w / column), per = zoom.length / Double(max(1, cols))
        for ch in 0..<n {
            let mid = top + CGFloat(ch) * (lane + gap) + lane / 2
            c.fill(Path(CGRect(x: 0, y: mid - 0.5, width: w, height: 1)), with: .color(Ink.line))
            var before = Path(), after = Path()
            let usable = max(1, lane / 2 - 4)
            for i in 0..<cols {
                let a = zoom.start + Double(i) * per
                if a >= Double(peaks.blocks * Peaks.base) { break }
                let h = max(0.75, CGFloat(min(peaks.max(ch, a, a + per), 1)) * usable)
                let r = CGRect(x: CGFloat(i) * column, y: mid - h, width: column * 0.7, height: 2 * h)
                if r.minX < played { before.addRect(r) } else { after.addRect(r) }
            }
            c.fill(before, with: .color(Ink.green))
            c.fill(after, with: .color(Ink.grey))
        }
        if played >= 0 && played <= w + 1 {
            c.fill(Path(CGRect(x: min(played, w - 1.5), y: 0, width: 1.5, height: size.height)), with: .color(.white))
        }
        if let d = drag, !d.select {
            c.fill(Path(CGRect(x: min(max(0, x(d.to)), w - 1), y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.6)))
        }
    }
}

/// the whole file as a thin bar; the lit part is what the waveform shows, dragged to scroll
struct ScrollStrip: View {
    @ObservedObject var zoom: Zoom
    @ObservedObject var head: Head
    @State private var grab: Double?
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let x = w * CGFloat(zoom.start / zoom.total), len = max(24, w * CGFloat(zoom.length / zoom.total))
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.well)
                Capsule().fill(zoom.factor > 1.001 ? Ink.tile : Ink.line).frame(width: min(len, w)).offset(x: min(x, w - min(len, w)))
                Rectangle().fill(Color.white.opacity(zoom.total > 1 ? 0.8 : 0)).frame(width: 1.5).offset(x: min(w - 1.5, w * CGFloat(head.frame / zoom.total)))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let at = Double(v.location.x / max(1, w)) * zoom.total
                if grab == nil {
                    let inside = at >= zoom.start && at <= zoom.start + zoom.length
                    grab = inside ? at - zoom.start : zoom.length / 2
                }
                zoom.follow = false
                zoom.set(start: at - grab!)
            }.onEnded { _ in grab = nil })
        }
        .frame(height: 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Scroll the waveform")
        .accessibilityIdentifier("scroll")
        .accessibilityValue(String(format: "%.0f %%", zoom.start / zoom.total * 100))
        .accessibilityAdjustableAction { d in zoom.scroll(zoom.length / 2 * (d == .increment ? 1 : -1)) }
    }
}

/// the mouse and the trackpad on the waveform: click, drag, scroll (up and down zooms, sideways scrolls), pinch
struct WaveMouse: NSViewRepresentable {
    let down: (CGFloat, CGFloat, Bool) -> Void
    let moved: (CGFloat) -> Void
    let up: (CGFloat) -> Void
    let zoomBy: (Double, CGFloat) -> Void
    let scrollBy: (CGFloat) -> Void

    final class V: NSView {
        var h: WaveMouse?
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
        override func mouseDown(with e: NSEvent) { let p = at(e); h?.down(p.x, p.y, e.modifierFlags.contains(.shift)) }
        override func mouseDragged(with e: NSEvent) { h?.moved(at(e).x) }
        override func mouseUp(with e: NSEvent) { h?.up(at(e).x) }
        override func scrollWheel(with e: NSEvent) {
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 10
            if abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) { h?.scrollBy(e.scrollingDeltaX * k) }
            else if e.scrollingDeltaY != 0 { h?.zoomBy(pow(1.01, Double(e.scrollingDeltaY * k)), at(e).x) }
        }
        override func magnify(with e: NSEvent) { h?.zoomBy(max(0.2, 1 + Double(e.magnification)), at(e).x) }
    }

    func makeNSView(context: Context) -> V { let v = V(); v.h = self; return v }
    func updateNSView(_ v: V, context: Context) { v.h = self }
}
