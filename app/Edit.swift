// Edit.swift: the cuts. Nothing is written until SAVE: an edit is a list of the source frames that stay, in order.
// "Timeline" frames are what is seen and heard; "source" frames are the file's own.
import Foundation

struct EditList: Equatable {
    private(set) var segments: [Range<Int64>]
    let sourceLength: Int64
    init(length: Int64) { sourceLength = length; segments = length > 0 ? [0..<length] : [] }
    var length: Int64 { segments.reduce(Int64(0)) { $0 + ($1.upperBound - $1.lowerBound) } }
    var changed: Bool { segments != EditList(length: sourceLength).segments }

    /// the source ranges behind a timeline range
    func pieces(_ t: Range<Int64>) -> [Range<Int64>] {
        var out: [Range<Int64>] = [], at: Int64 = 0
        for s in segments {
            let n = s.upperBound - s.lowerBound
            let a = Swift.max(t.lowerBound, at), b = Swift.min(t.upperBound, at + n)
            if a < b { out.append((s.lowerBound + a - at)..<(s.lowerBound + b - at)) }
            at += n
            if at >= t.upperBound { break }
        }
        return out
    }

    /// the list without a timeline range
    func removing(_ t: Range<Int64>) -> EditList {
        let all = length
        let a = Swift.min(Swift.max(0, t.lowerBound), all), b = Swift.min(Swift.max(a, t.upperBound), all)
        var e = self
        e.segments = pieces(0..<a) + pieces(b..<all)
        return e
    }

    /// where a source frame is on the timeline; `kept` false when it was cut away (then the place of the cut)
    func place(ofSource s: Int64) -> (at: Int64, kept: Bool) {
        var at: Int64 = 0
        for g in segments {
            if s < g.lowerBound { return (at, false) }
            if s < g.upperBound { return (at + s - g.lowerBound, true) }
            at += g.upperBound - g.lowerBound
        }
        return (at, false)
    }

    /// the timeline places where something is missing
    var cuts: [Int64] {
        var out: [Int64] = [], at: Int64 = 0, expected: Int64 = 0
        for g in segments {
            if g.lowerBound != expected { out.append(at) }
            at += g.upperBound - g.lowerBound; expected = g.upperBound
        }
        if expected != sourceLength { out.append(at) }
        return out
    }
}

/// ZERO: each edge of a cut moves INWARD (never outside the selection, at most 10 ms and a quarter of it) to the nearest
/// zero crossing, so the join does not click. No sample is changed. An edge at the start or end of the sound stays.
enum ZeroSnap {
    static func apply(_ r: Range<Int64>, length: Int64, rate: Double, mono: (Range<Int64>) -> [Float]) -> Range<Int64> {
        let w = Swift.min(Int64(rate * 0.01), (r.upperBound - r.lowerBound) / 4)
        guard w > 0 else { return r }
        var lo = r.lowerBound, hi = r.upperBound
        if r.lowerBound > 0 {
            let x = mono((r.lowerBound - 1)..<(r.lowerBound + w))
            if x.count > 1 { for i in 1..<x.count where x[i - 1] * x[i] <= 0 { lo = r.lowerBound - 1 + Int64(i); break } }
        }
        if r.upperBound < length {
            let x = mono((r.upperBound - w)..<(r.upperBound + 1))
            if x.count > 1 { for i in stride(from: x.count - 1, through: 1, by: -1) where x[i - 1] * x[i] <= 0 { hi = r.upperBound - w + Int64(i); break } }
        }
        return lo..<hi
    }
}
