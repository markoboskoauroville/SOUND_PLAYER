// EditTests.swift: part of `--selftest`: the cut arithmetic, and saving, on files made here in a temporary folder.
// What is expected is cut out of the original's samples by plain array slicing, independently of the app's own code.
import Foundation
import AVFoundation

enum EditTests {
    static let frames = 48000 * 3
    /// the source frames the tests cut away
    static let gone: [Range<Int>] = [0..<1000, 20000..<30001, 100000..<100007]

    static func edits() -> EditList {
        // each range given in source frames, removed from the timeline as it then is
        var e = EditList(length: Int64(frames))
        for g in gone {
            let a = e.place(ofSource: Int64(g.lowerBound)).at
            e = e.removing(a..<(a + Int64(g.count)))
        }
        return e
    }

    /// the whole file's samples as bytes, interleaved
    static func decode(_ url: URL, _ format: AVAudioCommonFormat) throws -> (Data, Int) {
        let f = try AVAudioFile(forReading: url, commonFormat: format, interleaved: true)
        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096)!
        let bpf = Int(f.processingFormat.streamDescription.pointee.mBytesPerFrame)
        var d = Data()
        while f.framePosition < f.length {
            b.frameLength = 0
            try f.read(into: b)
            if b.frameLength == 0 { break }
            d.append(Data(bytes: b.audioBufferList.pointee.mBuffers.mData!, count: Int(b.frameLength) * bpf))
        }
        return (d, bpf)
    }
    static func cut(_ d: Data, _ bpf: Int) -> Data {
        var out = Data(), at = 0
        for g in gone { out.append(d.subdata(in: at * bpf..<g.lowerBound * bpf)); at = g.upperBound }
        out.append(d.subdata(in: at * bpf..<d.count))
        return out
    }

    /// a deterministic noise-like signal using every bit
    static func value(_ i: Int, _ c: Int) -> Double {
        let x = UInt64(truncatingIfNeeded: i &* 2 &+ c &+ 1) &* 0x9E3779B97F4A7C15
        return (Double(x >> 40) / Double(1 << 24) - 0.5) * 1.6
    }

    static func make(_ url: URL, _ settings: [String: Any], _ bits: Int, float: Bool) throws {
        try autoreleasepool {
            let fmt: AVAudioCommonFormat = float ? .pcmFormatFloat32 : .pcmFormatInt32
            let f = try AVAudioFile(forWriting: url, settings: settings, commonFormat: fmt, interleaved: true)
            let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
            b.frameLength = AVAudioFrameCount(frames)
            let raw = b.audioBufferList.pointee.mBuffers.mData!
            for i in 0..<frames {
                for c in 0..<2 {
                    if float { raw.assumingMemoryBound(to: Float.self)[i * 2 + c] = Float(value(i, c)) }
                    else {
                        let full = Int64(value(i, c) * Double(Int32.max))
                        raw.assumingMemoryBound(to: Int32.self)[i * 2 + c] = Int32(truncatingIfNeeded: full) & Int32(truncatingIfNeeded: Int64(-1) << (32 - bits))
                    }
                }
            }
            try f.write(from: b)
        }
    }

    static func pcm(_ bits: Int, float: Bool = false, big: Bool = false) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000.0, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: bits,
         AVLinearPCMIsFloatKey: float, AVLinearPCMIsBigEndianKey: big, AVLinearPCMIsNonInterleaved: false]
    }

    static func floats(_ d: Data) -> [Float] { d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
    /// a steady tone as AAC (a noise signal makes the AAC decoder fill with random noise)
    static func tone(_ url: URL) throws {
        try autoreleasepool {
            let w = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000.0, AVNumberOfChannelsKey: 2])
            let b = AVAudioPCMBuffer(pcmFormat: w.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
            b.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames {
                let v = Float(sin(Double(i) * 0.0287979) * 0.5)
                b.floatChannelData![0][i] = v; b.floatChannelData![1][i] = v
            }
            try w.write(from: b)
        }
    }

    static func le(_ v: UInt64, _ n: Int) -> Data {
        var d = Data()
        for i in 0..<n { d.append(UInt8((v >> UInt64(8 * i)) & 255)) }
        return d
    }
    static func join(_ parts: [Data]) -> Data {
        var d = Data()
        for p in parts { d.append(p) }
        return d
    }
    static func text(_ s: String) -> Data { Data(s.utf8) }
    static func chunk(_ id: String, _ body: Data) -> Data {
        let size: Data = le(UInt64(body.count), 4)
        let pad = Data(count: body.count & 1)
        return join([text(id), size, body, pad])
    }
    static func cuePoint(_ id: UInt64, _ at: UInt64) -> Data {
        let place: Data = le(at, 4)
        return join([le(id, 4), place, text("data"), le(0, 8), place])
    }

    /// a 24-bit WAV written byte by byte, with a broadcast extension, cue points, a chunk of its own and a list after it
    static func broadcast(_ url: URL) throws {
        var samples = Data()
        for i in 0..<frames {
            for c in 0..<2 {
                let v = Int64(value(i, c) * 8_000_000)
                samples.append(le(UInt64(bitPattern: v), 3))
            }
        }
        var bext = Data(count: 602)
        bext.replaceSubrange(338..<346, with: le(5000, 8))
        let fmt: Data = join([le(1, 2), le(2, 2), le(48000, 4), le(288000, 4), le(6, 2), le(24, 2)])
        let cue: Data = join([le(2, 4), cuePoint(1, 500), cuePoint(2, 50000)])
        let list: Data = join([text("INFOINAM"), le(5, 4), text("Raga"), le(0, 2)])
        let body: Data = join([text("WAVE"), chunk("fmt ", fmt), chunk("bext", bext), chunk("cue ", cue),
                               chunk("xyzz", text("odd")), chunk("data", samples), chunk("LIST", list)])
        let size: Data = le(UInt64(body.count), 4)
        try join([text("RIFF"), size, body]).write(to: url)
    }

    static func run(_ report: @escaping (String, Bool, String) -> Void) {
        func check(_ name: String, _ good: Bool, _ detail: String = "") { report(name, good, detail) }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("soundplayer-edittest-\(ProcessInfo.processInfo.processIdentifier)")
        let bin = dir.appendingPathComponent("bin")
        defer { try? fm.removeItem(at: dir) }
        do { try fm.createDirectory(at: bin, withIntermediateDirectories: true) } catch { check("temporary folder", false, "\(error)"); return }

        // the arithmetic
        let e = edits()
        let removed = gone.reduce(0) { $0 + $1.count }
        check("cut list length", e.length == Int64(frames - removed), "\(e.length)")
        check("cut list pieces", e.segments == [1000..<20000, 30001..<100000, 100007..<Int64(frames)], "\(e.segments)")
        check("cut places", e.cuts == [0, 19000, 88999], "\(e.cuts)")
        check("source places", e.place(ofSource: 30001).at == 19000 && e.place(ofSource: 25000).kept == false && e.place(ofSource: 25000).at == 19000)
        check("pieces across a cut", e.pieces(18990..<19010) == [19990..<20000, 30001..<30011], "")
        check("a new list is unchanged", !EditList(length: 10).changed && e.changed, "")
        let sine: [Float] = (0..<48000).map { (i: Int) -> Float in
            let phase: Double = 2.0 * Double.pi * 100.0 * Double(i) / 48000.0 + 0.3
            return Float(sin(phase))
        }
        let sel: Range<Int64> = 1111..<9999
        let z = ZeroSnap.apply(sel, length: 48000, rate: 48000) { r in Array(sine[Int(r.lowerBound)..<Int(r.upperBound)]) }
        let inside = z.lowerBound >= sel.lowerBound && z.upperBound <= sel.upperBound
        let lo = Int(z.lowerBound), hi = Int(z.upperBound)
        let atStart: Float = sine[lo - 1] * sine[lo]
        let atEnd: Float = sine[hi - 1] * sine[hi]
        check("zero snap stays inside the selection", inside && atStart <= 0 && atEnd <= 0, "\(z)")
        let whole = ZeroSnap.apply(0..<48000, length: 48000, rate: 48000) { r in Array(sine[Int(r.lowerBound)..<Int(r.upperBound)]) }
        check("zero snap leaves the ends of the sound", whole == 0..<48000, "\(whole)")

        // saving
        var kept: [URL] = []
        func keep(_ u: URL) throws { let to = bin.appendingPathComponent("\(kept.count)-" + u.lastPathComponent); try fm.moveItem(at: u, to: to); kept.append(to) }
        func source(_ u: URL) throws -> SaveSource {
            let o = try Loader.open(u)
            return SaveSource(url: u, readURL: o.file.url, kind: o.kind, stamp: o.stamp)
        }
        func overwrite(_ name: String, _ expect: SaveKind, _ format: AVAudioCommonFormat) {
            let u = dir.appendingPathComponent(name)
            do {
                let s = try source(u)
                check("\(name) kind", s.kind == expect, "\(s.kind)")
                let original = try Data(contentsOf: u), before = try decode(u, format)
                try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: u.path)
                let s2 = try source(u)
                try Saver.save(s2, e, to: u, keep: keep)
                let after = try decode(u, format)
                let want = cut(before.0, before.1)
                check("\(name) overwritten, samples identical", after.0 == want, "\(after.0.count / after.1) frames")
                check("\(name) old version kept", try Data(contentsOf: kept.last!) == original, "")
                let mode = (try fm.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int) ?? 0
                check("\(name) permissions kept", mode == 0o640, String(mode, radix: 8))
                let f = try AVAudioFile(forReading: u)
                check("\(name) rate and channels", f.fileFormat.sampleRate == 48000 && f.fileFormat.channelCount == 2, "")
            } catch { check("\(name)", false, "\(error.localizedDescription)") }
        }

        do {
            for (name, bits, float) in [("s16.wav", 16, false), ("s24.wav", 24, false), ("s32.wav", 32, false), ("f32.wav", 32, true)] {
                try make(dir.appendingPathComponent(name), pcm(bits, float: float), bits, float: float)
                overwrite(name, .pcm("wav"), float ? .pcmFormatFloat32 : .pcmFormatInt32)
                let bitsAfter = try AVAudioFile(forReading: dir.appendingPathComponent(name)).asbd.mBitsPerChannel
                check("\(name) depth", Int(bitsAfter) == bits, "\(bitsAfter)")
            }
            try make(dir.appendingPathComponent("s24.aiff"), pcm(24, big: true), 24, float: false)
            overwrite("s24.aiff", .pcm("aiff"), .pcmFormatInt32)
            try make(dir.appendingPathComponent("s16.caf"), pcm(16), 16, float: false)
            overwrite("s16.caf", .pcm("caf"), .pcmFormatInt32)

            // the broadcast WAV: bytes, chunks, markers, time
            let b = dir.appendingPathComponent("broadcast.wav")
            try broadcast(b)
            let old = try Data(contentsOf: b), oldFile = try PCMFile.read(b)
            overwrite("broadcast.wav", .pcm("wav"), .pcmFormatInt32)
            let new = try Data(contentsOf: b), newFile = try PCMFile.read(b)
            func body(_ d: Data, _ f: PCMFile, _ id: String) -> Data {
                guard let c = f.chunks.first(where: { $0.id == id }) else { return Data() }
                return d.subdata(in: Int(c.offset)..<Int(c.offset + c.size))
            }
            check("chunks in their order", newFile.chunks.map { $0.id } == oldFile.chunks.map { $0.id }, "\(newFile.chunks.map { $0.id })")
            var same = true
            for id in ["xyzz", "LIST", "fmt "] where body(new, newFile, id) != body(old, oldFile, id) { same = false }
            check("own chunk and list untouched", same, "")
            check("sample bytes identical", body(new, newFile, "data") == cut(body(old, oldFile, "data"), 6), "")
            let bext = body(new, newFile, "bext")
            check("time reference moved by the cut start", bext.count == 602 && bext.subdata(in: 338..<346) == le(6000, 8), "")
            let cue = body(new, newFile, "cue ")
            check("cue inside a cut gone, the other moved", cue.count == 28 && cue.subdata(in: 24..<28) == le(UInt64(50000 - 11001), 4), "\(cue.count)")

            // FLAC with a tag
            for bits in [16, 24] {
                let name = "s\(bits).flac", u = dir.appendingPathComponent(name), plain = dir.appendingPathComponent("plain\(bits).flac")
                let from = dir.appendingPathComponent("from\(bits).wav")
                try make(from, pcm(bits), bits, float: false)
                try Flac.encode(from, EditList(length: Int64(frames)), to: plain, bits: bits, rate: 48000, channels: 2)
                let f = try Flac.read(plain)
                check("\(name) made with \(bits) bits", Flac.bits(f) == bits, "\(Flac.bits(f))")
                let comment = le(6, 4) + Data("mantra".utf8) + le(1, 4) + le(10, 4) + Data("TITLE=Raga".utf8)
                var d = Data("fLaC".utf8)
                let blocks = f.blocks.filter { $0.type != 4 } + [(type: UInt8(4), body: comment)]
                for (i, x) in blocks.enumerated() {
                    d.append(x.type | (i == blocks.count - 1 ? 0x80 : 0))
                    d.append(contentsOf: [UInt8(x.body.count >> 16), UInt8((x.body.count >> 8) & 255), UInt8(x.body.count & 255)]); d.append(x.body)
                }
                d.append(try Data(contentsOf: plain).dropFirst(Int(f.audio)))
                try d.write(to: u)
                overwrite(name, .flac(bits), .pcmFormatInt32)
                let after = try Flac.read(u)
                check("\(name) tag kept, depth kept", after.blocks.first { $0.type == 4 }?.body == comment && Flac.bits(after) == bits, "")
            }

            // Apple Lossless
            for bits in [16, 24] {
                let name = "alac\(bits).m4a"
                try make(dir.appendingPathComponent(name), [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 48000.0,
                         AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: bits], bits, float: false)
                let tags = AVURLAsset(url: dir.appendingPathComponent(name)).metadata.compactMap { $0.identifier?.rawValue }
                print("note \(name) carries \(tags)")
                overwrite(name, .alac(bits), .pcmFormatInt32)
            }
            if let ff = Loader.ffmpeg {
                let u = dir.appendingPathComponent("tagged.m4a")
                if Loader.run(ff, ["-v", "error", "-nostdin", "-y", "-i", dir.appendingPathComponent("s24.wav").path, "-c:a", "alac", "-metadata", "title=Raga", u.path]) {
                    let s = try source(u), before = try decode(u, .pcmFormatInt32)
                    let short = EditList(length: try AVAudioFile(forReading: u).length).removing(100..<5100)
                    try Saver.save(s, short, to: u, keep: keep)
                    let after = try decode(u, .pcmFormatInt32)
                    var want = before.0; want.removeSubrange(100 * before.1..<5100 * before.1)
                    let title = AVURLAsset(url: u).commonMetadata.first { $0.commonKey == .commonKeyTitle }?.stringValue
                    check("tagged Apple Lossless: samples and title", after.0 == want && title == "Raga", "\(title ?? "no title")")
                }
            } else { print("SKIP tagged Apple Lossless (no ffmpeg here)") }

            // lossy: never in place, Save As WAV holds what the decoder gives
            let aac = dir.appendingPathComponent("lossy.m4a")
            try tone(aac)
            let s = try source(aac), bytes = try Data(contentsOf: aac)
            check("AAC is export only", !s.kind.inPlace, "\(s.kind)")
            let short = EditList(length: try AVAudioFile(forReading: aac).length).removing(2000..<9000)
            var refused = false
            do { try Saver.save(s, short, to: aac, keep: keep) } catch { refused = true }
            let aacNow = try Data(contentsOf: aac)
            check("AAC is never overwritten", refused && aacNow == bytes, "")
            let wav = dir.appendingPathComponent("lossy (cut).wav")
            try Saver.save(s, short, to: wav, keep: keep)
            let before = try decode(aac, .pcmFormatFloat32), after = try decode(wav, .pcmFormatFloat32)
            var want = before.0; want.removeSubrange(2000 * before.1..<9000 * before.1)
            // two separate decodings of AAC need not agree to the last bit: compared as sound
            let x = floats(after.0), y = floats(want)
            var worst: Float = 0
            for i in 0..<min(x.count, y.count) { worst = max(worst, abs(x[i] - y[i])) }
            check("Save As WAV from AAC: the decoded samples", x.count == y.count && worst < 0.001, "worst \(worst)")

            // Save As keeps the source
            let a = dir.appendingPathComponent("source.wav"), copy = dir.appendingPathComponent("copy.wav")
            try make(a, pcm(24), 24, float: false)
            let untouched = try Data(contentsOf: a)
            try Saver.save(try source(a), e, to: copy, keep: keep)
            let sourceNow = try Data(contentsOf: a)
            let copied = try decode(copy, .pcmFormatInt32).0
            let whole = try decode(a, .pcmFormatInt32).0
            check("Save As leaves the source", sourceNow == untouched && copied == cut(whole, 8), "")
            // failures harm nothing
            var failed = false
            do { try Saver.save(try source(a), e, to: a, keep: { _ in throw SaveError("no Trash here") }) } catch { failed = true }
            let afterNoTrash = try Data(contentsOf: a)
            check("no Trash: nothing replaced", failed && afterNoTrash == untouched, "")
            let stale = try source(a)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 100)], ofItemAtPath: a.path)
            failed = false
            do { try Saver.save(stale, e, to: a, keep: keep) } catch { failed = true }
            let afterStale = try Data(contentsOf: a)
            check("changed on disk: nothing written", failed && afterStale == untouched, "")
            let left = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".soundplayer") }
            check("no temporary file left", left.isEmpty, "\(left)")

            // what is heard across the cuts
            let t = dir.appendingPathComponent("play.wav")
            try make(t, pcm(32, float: true), 32, float: true)
            let o = try Loader.open(t), engine = Engine(offline: true)
            try engine.use(o.file)
            try engine.play(Plan(start: 0, length: e.length, loop: nil), e)
            let heard = try SelfTest.render(engine, 100000)
            var worst: Float = 0, i = 0
            for seg in e.segments {
                for f in seg.lowerBound..<seg.upperBound where i < heard.0.count {
                    worst = max(worst, abs(heard.0[i] - Float(value(Int(f), 0))), abs(heard.1[i] - Float(value(Int(f), 1)))); i += 1
                }
            }
            check("playback follows the cuts", worst < 0.001 && i == 100000, "worst \(worst)")
            engine.stop()
            let loop = Plan(start: 18000, length: e.length, loop: 18000..<20000)
            try engine.play(loop, e)
            let rounds = try SelfTest.render(engine, 7000)
            worst = 0
            for k in 0..<rounds.0.count {
                let src = e.pieces(loop.frame(after: Int64(k))..<(loop.frame(after: Int64(k)) + 1))[0].lowerBound
                worst = max(worst, abs(rounds.0[k] - Float(value(Int(src), 0))))
            }
            check("a loop across a cut", worst < 0.001, "worst \(worst)")
            engine.stop()
        } catch { check("edit tests", false, "\(error)") }
    }
}
