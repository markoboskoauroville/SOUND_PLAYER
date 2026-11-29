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

/// a time to the millisecond
func timeExact(_ s: Double) -> String {
    let ms = Int((max(0, s) * 1000).rounded())
    return String(format: "%d:%02d.%03d", ms / 60000, ms / 1000 % 60, ms % 1000)
}

struct WaveView: View {
    static let ruler: CGFloat = 22
    @ObservedObject var player: Player
    @ObservedObject var peaks: Peaks
    @ObservedObject var head: Head
    @ObservedObject var zoom: Zoom
    /// a press on the ruler moves the playhead; on the waveform it selects (a press without a drag moves the playhead)
    @State private var drag: Drag?
    struct Drag { var anchor: Double; var to: Double; let x: CGFloat; let scrub: Bool; var moved: Bool }

    var body: some View {
        GeometryReader { g in
            ZStack {
                Canvas { c, size in draw(c, size) }
                if player.loaded {
                    WaveMouse(
                        down: { x, y, shift in down(x, y, shift, g.size.width) },
                        moved: { x in moved(x, g.size.width) },
                        up: { x in up(x, g.size.width) },
                        hover: { p in
                            zoom.hover = p.map { Double(min(max(0, $0.x / max(1, g.size.width)), 1)) }
                            return p.map { $0.y >= Self.ruler && edge(at: $0.x, g.size.width) != nil } ?? false
                        },
                        zoomBy: { k, x in zoom.zoom(k, at: Double(x / max(1, g.size.width))) },
                        scrollBy: { dx in zoom.scroll(Double(-dx / max(1, g.size.width)) * zoom.length) })
                }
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
    private func at(_ f: Double, _ w: CGFloat) -> CGFloat { CGFloat((f - zoom.start) / zoom.length) * w }
    /// the selection's edge under the pointer: the frame of the OTHER edge, which then stays
    private func edge(at x: CGFloat, _ w: CGFloat) -> Double? {
        guard let s = player.selection else { return nil }
        let a = abs(x - at(Double(s.lowerBound), w)), b = abs(x - at(Double(s.upperBound), w))
        guard min(a, b) <= 5 else { return nil }
        return Double(a < b ? s.upperBound : s.lowerBound)
    }
    private func down(_ x: CGFloat, _ y: CGFloat, _ shift: Bool, _ w: CGFloat) {
        let f = frame(x, w)
        if y < Self.ruler { drag = Drag(anchor: f, to: f, x: x, scrub: true, moved: false); player.seek(f) }
        else if let other = edge(at: x, w) { drag = Drag(anchor: other, to: f, x: x, scrub: false, moved: true) }
        else if shift {
            let a = player.selection.map { s in abs(f - Double(s.lowerBound)) > abs(f - Double(s.upperBound)) ? Double(s.lowerBound) : Double(s.upperBound) } ?? head.frame
            drag = Drag(anchor: a, to: f, x: x, scrub: false, moved: true)
        } else { drag = Drag(anchor: f, to: f, x: x, scrub: false, moved: false) }
    }
    private func moved(_ x: CGFloat, _ w: CGFloat) {
        guard drag != nil else { return }
        // dragging past an edge of the view scrolls it
        if x < 0 { zoom.scroll(Double(x / max(1, w)) * zoom.length * 0.3) } else if x > w { zoom.scroll(Double((x - w) / max(1, w)) * zoom.length * 0.3) }
        drag!.to = frame(x, w)
        if abs(x - drag!.x) > 3 { drag!.moved = true }
        if drag!.scrub { head.frame = min(drag!.to, Double(max(0, player.length - 1))) }
    }
    private func up(_ x: CGFloat, _ w: CGFloat) {
        guard let d = drag else { return }
        drag = nil
        let to = frame(x, w)
        if d.scrub { player.seek(to) }
        else if d.moved { player.select(d.anchor, to) }
        else { player.clearSelection(); player.seek(to) }
    }

    private func draw(_ c: GraphicsContext, _ size: CGSize) {
        c.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8), with: .color(Ink.well))
        guard player.loaded, peaks.channels > 0 else { return }
        let w = size.width, top = Self.ruler
        func x(_ f: Double) -> CGFloat { at(f, w) }
        // the selection under everything
        var sel: (Double, Double)? = player.selection.map { (Double($0.lowerBound), Double($0.upperBound)) }
        if let d = drag, !d.scrub, d.moved { sel = (min(d.anchor, d.to), max(d.anchor, d.to)) }
        if let s = sel {
            let a = max(0, x(s.0)), b = min(w, x(s.1))
            if b > a {
                c.fill(Path(CGRect(x: a, y: top, width: b - a, height: size.height - top)), with: .color(Ink.amber.opacity(0.22)))
                c.fill(Path(CGRect(x: a, y: 0, width: b - a, height: top)), with: .color(Ink.amber.opacity(0.45)))
            }
            for edge in [x(s.0), x(s.1)] where edge >= 0 && edge <= w {
                c.fill(Path(CGRect(x: min(edge, w - 1), y: 0, width: 1, height: size.height)), with: .color(Ink.amber))
                c.fill(Path(roundedRect: CGRect(x: min(max(0, edge - 3), w - 6), y: top + 2, width: 6, height: 14), cornerRadius: 2), with: .color(Ink.amber))
            }
        }
        // the ruler: a round step that leaves room for the numbers
        let secs = zoom.length / player.rate
        let steps: [Double] = [0.0005, 0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let step = steps.first { $0 / secs * Double(w) >= 84 } ?? 3600
        var n = (zoom.start / player.rate / step).rounded(.up)
        while n * step <= (zoom.start + zoom.length) / player.rate + 0.000001 {
            let t = n * step, px = x(t * player.rate)
            c.fill(Path(CGRect(x: px, y: top - 6, width: 1, height: 6)), with: .color(Ink.dim))
            let label: String
            if step < 0.1 {
                let whole = Int(t + 0.00001)
                label = "\(whole / 60):" + String(format: step < 0.001 ? "%07.4f" : "%06.3f", t - Double(whole / 60 * 60))
            } else { label = timeText(t + 0.0001, tenths: step < 1) }
            if px + 62 < w { c.draw(Text(label).font(.system(size: 10, design: .monospaced)).foregroundColor(Ink.dim), at: CGPoint(x: px + 4, y: top / 2 - 1), anchor: .leading) }
            n += 1
        }
        c.fill(Path(CGRect(x: 0, y: top - 0.5, width: w, height: 1)), with: .color(Ink.line))
        // the lanes: one per channel, a small gap between left and right
        let gap: CGFloat = 6, lanes = peaks.channels
        let lane = (size.height - top - gap * CGFloat(lanes - 1)) / CGFloat(lanes)
        let column: CGFloat = 2, played = x(head.frame)
        let cols = Int(w / column), per = zoom.length / Double(max(1, cols))
        let close = per < Double(Peaks.base)          // closer than the waveform data: the samples themselves
        let first = Int64(zoom.start)
        let last = min(player.length, Int64((zoom.start + zoom.length).rounded(.up)) + 1)
        let raw = close && last > first ? player.samples(first..<last) : []
        for ch in 0..<lanes {
            let mid = top + CGFloat(ch) * (lane + gap) + lane / 2
            c.fill(Path(CGRect(x: 0, y: mid - 0.5, width: w, height: 1)), with: .color(Ink.line))
            var before = Path(), after = Path()
            let usable = max(1, lane / 2 - 4)
            if close, ch < raw.count, per <= 1.5 {
                // a line from sample to sample, with dots when there is room
                let dots = zoom.length < Double(w) / 6
                var prev: CGPoint?
                for (i, v) in raw[ch].enumerated() {
                    let q = CGPoint(x: x(Double(first) + Double(i)), y: mid - CGFloat(max(-1, min(v, 1))) * usable)
                    let left = q.x < played
                    if let p = prev { if left { before.move(to: p); before.addLine(to: q) } else { after.move(to: p); after.addLine(to: q) } }
                    if dots { if left { before.addEllipse(in: CGRect(x: q.x - 1.5, y: q.y - 1.5, width: 3, height: 3)) } else { after.addEllipse(in: CGRect(x: q.x - 1.5, y: q.y - 1.5, width: 3, height: 3)) } }
                    prev = q
                }
                c.stroke(before, with: .color(Ink.green), lineWidth: 1.2)
                c.stroke(after, with: .color(Ink.grey), lineWidth: 1.2)
            } else {
                for i in 0..<cols {
                    let a = zoom.start + Double(i) * per
                    if a >= Double(player.length) { break }
                    var lo: CGFloat, hi: CGFloat
                    if close {
                        guard ch < raw.count else { break }
                        let s = max(0, Int(a) - Int(first)), e = min(raw[ch].count, max(s + 1, Int(a + per) - Int(first)))
                        guard s < e else { break }
                        let part = raw[ch][s..<e]
                        lo = CGFloat(max(-1, part.min() ?? 0)); hi = CGFloat(min(1, part.max() ?? 0))
                    } else {
                        hi = CGFloat(min(player.level(ch, a, a + per), 1)); lo = -hi
                    }
                    let y0 = mid - hi * usable, y1 = mid - lo * usable
                    let r = CGRect(x: CGFloat(i) * column, y: y0, width: column * 0.7, height: max(1.5, y1 - y0))
                    if r.minX < played { before.addRect(r) } else { after.addRect(r) }
                }
                c.fill(before, with: .color(Ink.green))
                c.fill(after, with: .color(Ink.grey))
            }
        }
        // where something was cut out: a thin line and a mark in the ruler
        for cut in player.edits.cuts {
            let px = x(Double(cut))
            guard px >= -1 && px <= w + 1 else { continue }
            let q = min(max(px, 0), w - 1)
            c.stroke(Path { p in p.move(to: CGPoint(x: q, y: top)); p.addLine(to: CGPoint(x: q, y: size.height)) }, with: .color(Ink.red.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            c.fill(Path { p in p.move(to: CGPoint(x: q - 5, y: top - 8)); p.addLine(to: CGPoint(x: q + 5, y: top - 8)); p.addLine(to: CGPoint(x: q, y: top)); p.closeSubpath() }, with: .color(Ink.red))
        }
        if played >= 0 && played <= w + 1 {
            c.fill(Path(CGRect(x: min(played, w - 1.5), y: 0, width: 1.5, height: size.height)), with: .color(.white))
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

/// the mouse and the trackpad on the waveform: press, drag, pointer, scroll (up and down zooms, sideways scrolls), pinch
struct WaveMouse: NSViewRepresentable {
    let down: (CGFloat, CGFloat, Bool) -> Void
    let moved: (CGFloat) -> Void
    let up: (CGFloat) -> Void
    /// the pointer's place (nil: gone); returns true over a selection edge
    let hover: (CGPoint?) -> Bool
    let zoomBy: (Double, CGFloat) -> Void
    let scrollBy: (CGFloat) -> Void

    final class V: NSView {
        var h: WaveMouse?
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
        private func point(_ e: NSEvent) { let edge = h?.hover(at(e)) ?? false; (edge ? NSCursor.resizeLeftRight : NSCursor.arrow).set() }
        override func mouseMoved(with e: NSEvent) { point(e) }
        override func mouseEntered(with e: NSEvent) { point(e) }
        override func mouseExited(with e: NSEvent) { _ = h?.hover(nil); NSCursor.arrow.set() }
        override func mouseDown(with e: NSEvent) { let p = at(e); h?.down(p.x, p.y, e.modifierFlags.contains(.shift)) }
        override func mouseDragged(with e: NSEvent) { _ = h?.hover(at(e)); h?.moved(at(e).x) }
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
