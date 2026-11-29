// Peaks.swift: the waveform's data. The loudest sample of every 64 frames per channel, and coarser levels above it
// (x 8 each), so any zoom of any length of file is drawn quickly. Read in the background, shown while it grows.
import Foundation
import AVFoundation

final class Peaks: ObservableObject {
    static let base = 64, factor = 8, depth = 5
    let channels: Int
    /// [channel][level][block]
    private(set) var levels: [[[Float]]]
    private(set) var blocks = 0
    @Published private(set) var done = false
    private var cancelled = false
    private let lock = NSLock()

    init(channels: Int) {
        self.channels = channels
        levels = Array(repeating: Array(repeating: [Float](), count: Self.depth), count: Swift.max(0, channels))
    }

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// main thread only: `new[channel]` are further base blocks
    private func append(_ new: [[Float]]) {
        guard let n = new.first?.count, n > 0 else { return }
        objectWillChange.send()
        for c in 0..<channels {
            var i = blocks
            for v in new[c] {
                levels[c][0].append(v)
                var span = Self.factor
                for l in 1..<Self.depth {
                    let j = i / span
                    if j >= levels[c][l].count { levels[c][l].append(v) } else if v > levels[c][l][j] { levels[c][l][j] = v }
                    span *= Self.factor
                }
                i += 1
            }
        }
        blocks += n
    }

    /// the loudest sample of the channel between two frames (to the nearest block)
    func max(_ channel: Int, _ from: Double, _ to: Double) -> Float {
        guard channel < channels, blocks > 0, to > 0 else { return 0 }
        var level = 0, size = Double(Self.base)
        while level < Self.depth - 1 && size * Double(Self.factor) <= to - from { level += 1; size *= Double(Self.factor) }
        let list = levels[channel][level]
        let a = Swift.max(0, Int(from / size))
        let b = Swift.min(list.count, Swift.max(a + 1, Int((to / size).rounded(.up))))
        var m: Float = 0
        if a < b { for i in a..<b where list[i] > m { m = list[i] } }
        return m
    }

    /// reads the whole file (its own handle, read only); `sync` for the test and screenshot modes
    func load(_ url: URL, sync: Bool = false) {
        if sync { read(url) { self.append($0) }; done = true; return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            self.read(url) { batch in DispatchQueue.main.async { self.append(batch) } }
            DispatchQueue.main.async { self.done = true }
        }
    }

    private func read(_ url: URL, _ give: ([[Float]]) -> Void) {
        guard let f = try? AVAudioFile(forReading: url),
              let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1 << 16) else { return }
        var batch = Array(repeating: [Float](), count: channels)
        var acc = [Float](repeating: 0, count: channels), n = 0
        while f.framePosition < f.length && !isCancelled {
            buf.frameLength = 0
            do { try f.read(into: buf) } catch { break }
            let got = Int(buf.frameLength)
            if got == 0 { break }
            guard let data = buf.floatChannelData else { break }
            for i in 0..<got {
                for c in 0..<channels { acc[c] = Swift.max(acc[c], abs(data[c][i])) }
                n += 1
                if n == Self.base { for c in 0..<channels { batch[c].append(acc[c]); acc[c] = 0 }; n = 0 }
            }
            if (batch.first?.count ?? 0) >= 16384 { give(batch); batch = Array(repeating: [Float](), count: channels) }
        }
        if n > 0 { for c in 0..<channels { batch[c].append(acc[c]) } }
        if !(batch.first?.isEmpty ?? true) && !isCancelled { give(batch) }
    }
}
