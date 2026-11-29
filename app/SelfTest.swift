// SelfTest.swift: `--selftest` renders the engine offline into memory (no sound device, no sound) and compares what
// would be heard with the file: plain playing, volume, seeking, the loop, speed, the waveform, the file untouched.
// The GitHub workflow runs it after every build.
import Foundation
import AVFoundation

enum SelfTest {
    static let rate = 48000.0
    static func left(_ i: Int) -> Float { Float(0.5 * sin(2 * Double.pi * 220 * Double(i) / rate) * (0.2 + 0.8 * Double(i % 36000) / 36000)) }
    static func right(_ i: Int) -> Float { Float(i % 4801) / 4801 * 0.6 - 0.3 }

    static func write(_ url: URL, frames: Int, _ l: (Int) -> Float, _ r: (Int) -> Float) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]
        let f = try AVAudioFile(forWriting: url, settings: settings)
        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        b.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames { b.floatChannelData![0][i] = l(i); b.floatChannelData![1][i] = r(i) }
        try f.write(from: b)
    }

    /// a made-up take for the screenshot: bursts like a phrase of music
    static func demo() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("Evening raga, take 3.wav")
        func wave(_ i: Int, _ hz: Double, _ k: Double) -> Float {
            let t = Double(i) / rate
            let env = pow(abs(sin(t * k)), 0.6) * exp(-2.2 * (t * 1.7).truncatingRemainder(dividingBy: 1)) + 0.04
            return Float(0.9 * env * sin(2 * Double.pi * hz * t))
        }
        try write(u, frames: Int(rate) * 24, { wave($0, 220, 0.37) }, { wave($0, 330, 0.53) * 0.8 })
        return u
    }

    static func render(_ e: Engine, _ frames: Int) throws -> ([Float], [Float]) {
        var l: [Float] = [], r: [Float] = []
        let b = AVAudioPCMBuffer(pcmFormat: e.engine.manualRenderingFormat, frameCapacity: 4096)!
        while l.count < frames {
            let st = try e.engine.renderOffline(AVAudioFrameCount(Swift.min(4096, frames - l.count)), to: b)
            guard st == .success else { throw Loader.Failure(text: "render status \(st.rawValue)") }
            for i in 0..<Int(b.frameLength) { l.append(b.floatChannelData![0][i]); r.append(b.floatChannelData![1][i]) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        return (l, r)
    }

    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ good: Bool, _ detail: String = "") {
            print("\(good ? "PASS" : "FAIL") \(name) \(detail)"); if !good { ok = false }
        }
        // the arithmetic of the playhead
        let p = Plan(start: 100, length: 1000, loop: 200..<300)
        check("loop position", p.frame(after: 0) == 100 && p.frame(after: 199) == 299 && p.frame(after: 200) == 200 && p.frame(after: 350) == 250)
        let q = Plan(start: 900, length: 1000, loop: nil)
        check("end of file", q.frame(after: 50) == 950 && q.finished(after: 100) && !q.finished(after: 99))
        check("start past the loop", Plan(start: 800, length: 1000, loop: 200..<300).start == 200)
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("soundplayer-selftest-\(ProcessInfo.processInfo.processIdentifier)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("test.wav"), n = Int(rate) * 4
            try write(url, frames: n, left, right)
            let bytes = try Data(contentsOf: url)
            let o = try Loader.open(url)
            check("open", o.file.length == Int64(n) && o.file.processingFormat.channelCount == 2, o.info)
            let e = Engine(offline: true)
            try e.use(o.file)
            func differ(_ got: ([Float], [Float]), _ frame: (Int) -> Int, gain: Float = 1) -> Float {
                var worst: Float = 0
                for i in 0..<got.0.count {
                    worst = Swift.max(worst, abs(got.0[i] - left(frame(i)) * gain), abs(got.1[i] - right(frame(i)) * gain))
                }
                return worst
            }
            try e.play(Plan(start: 0, length: Int64(n), loop: nil))
            let a = try render(e, 48000)
            check("plays the file's samples", differ(a, { $0 }) < 0.001, "worst \(differ(a, { $0 }))")
            let t = e.played ?? -1
            check("playhead", abs(t - 48000) <= 8192, "\(t) after 48000")
            e.stop()
            e.volume = 0.5
            try e.play(Plan(start: 96000, length: Int64(n), loop: nil))
            let b = try render(e, 24000)
            check("seek and volume", differ(b, { 96000 + $0 }, gain: 0.5) < 0.001, "worst \(differ(b, { 96000 + $0 }, gain: 0.5))")
            e.stop(); e.volume = 0
            try e.play(Plan(start: 0, length: Int64(n), loop: nil))
            let z = try render(e, 8192)
            check("volume at the far left is silence", (z.0 + z.1).allSatisfy { $0 == 0 })
            e.stop(); e.volume = 1
            let loop = Plan(start: 50000, length: Int64(n), loop: 48000..<60000)
            try e.play(loop)
            let c = try render(e, 72000)
            let d = differ(c, { Int(loop.frame(after: Int64($0))) })
            check("loop without a gap", d < 0.001, "worst \(d)")
            e.stop(); e.speed = 2
            try e.play(Plan(start: 0, length: Int64(n), loop: nil))
            _ = try render(e, 48000)
            let s = e.played ?? -1
            check("speed 2x runs twice as far", s > 80000 && s < 112000, "\(s) after 48000 rendered")
            e.stop(); e.speed = 1
            let k = Peaks(channels: 2)
            k.load(url, sync: true)
            let expect = (0..<n).reduce(Float(0)) { Swift.max($0, abs(left($1))) }
            check("waveform", k.blocks == (n + Peaks.base - 1) / Peaks.base && abs(k.max(0, 0, Double(n)) - expect) < 0.0001,
                  "\(k.blocks) blocks")
            check("the file is untouched", try Data(contentsOf: url) == bytes)
        } catch {
            check("no error", false, "\(error)")
        }
        EditTests.run { name, good, detail in check(name, good, detail) }
        print(ok ? "ALL PASS" : "SOME FAILED")
        return ok
    }
}
