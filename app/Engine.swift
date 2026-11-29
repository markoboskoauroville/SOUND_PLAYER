// Engine.swift: the sound. The file is streamed from disk (never loaded whole, never written):
// AVAudioPlayerNode -> AVAudioUnitTimePitch (speed, same pitch; bypassed at 1x) -> main mixer (volume) -> the Mac's
// default output. The engine runs only while something plays. `offline` renders into buffers: the self test, no sound.
import Foundation
import AVFoundation

/// Where playback started and what repeats; `frame(after:)` is the file frame heard after so many played frames.
struct Plan {
    let start: Int64, length: Int64
    let loop: Range<Int64>?
    init(start: Int64, length: Int64, loop: Range<Int64>?) {
        var s = Swift.min(Swift.max(0, start), Swift.max(0, length - 1))
        if let l = loop, s >= l.upperBound { s = l.lowerBound }
        self.start = s; self.length = length; self.loop = loop
    }
    /// the frames of the first run, before any repeat
    var first: Int64 { (loop?.upperBound ?? length) - start }
    func frame(after t: Int64) -> Int64 {
        if t < first { return start + Swift.max(0, t) }
        guard let l = loop, !l.isEmpty else { return length }
        return l.lowerBound + (t - first) % Int64(l.count)
    }
    func finished(after t: Int64) -> Bool { loop == nil && t >= first }
}

final class Engine {
    let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    let offline: Bool
    private var file: AVAudioFile?
    private(set) var plan: Plan?
    private var list = EditList(length: 0)
    private var generation = 0
    private var manual = false
    var volume: Float = 1 { didSet { engine.mainMixerNode.outputVolume = volume } }
    var speed: Float = 1 { didSet { applySpeed() } }

    init(offline: Bool = false) {
        self.offline = offline
        engine.attach(node); engine.attach(pitch)
    }

    private func applySpeed() { pitch.rate = speed; pitch.bypass = abs(speed - 1) < 0.001 }

    func use(_ f: AVAudioFile) throws {
        stop()
        file = f
        if offline {
            if manual { engine.disableManualRenderingMode() }
            try engine.enableManualRenderingMode(.offline, format: f.processingFormat, maximumFrameCount: 4096)
            manual = true
        }
        connect()
    }

    private func connect() {
        guard let f = file else { return }
        engine.disconnectNodeOutput(node); engine.disconnectNodeOutput(pitch)
        engine.connect(node, to: pitch, format: f.processingFormat)
        engine.connect(pitch, to: engine.mainMixerNode, format: f.processingFormat)
        engine.mainMixerNode.outputVolume = volume
        applySpeed()
    }

    /// plays the edited sound from `p.start` (timeline frames); also the way to seek and to change the loop while playing
    func play(_ p: Plan, _ edits: EditList? = nil) throws {
        guard let f = file else { return }
        generation += 1
        let gen = generation
        node.stop()
        plan = p
        list = edits ?? EditList(length: f.length)
        if !engine.isRunning { engine.prepare(); try engine.start() }
        for s in list.pieces(p.start..<(p.start + max(0, p.first))) {
            node.scheduleSegment(f, startingFrame: s.lowerBound, frameCount: AVAudioFrameCount(s.upperBound - s.lowerBound), at: nil, completionHandler: nil)
        }
        if let l = p.loop, !l.isEmpty {
            // at least two seconds and two repeats are always waiting, so the loop has no gap
            let n = Swift.max(2, Int((f.processingFormat.sampleRate * 2 / Double(l.count)).rounded(.up)))
            for _ in 0..<n { queue(f, l, gen) }
        }
        node.play()
    }

    private func queue(_ f: AVAudioFile, _ l: Range<Int64>, _ gen: Int) {
        let pieces = list.pieces(l)
        for (i, s) in pieces.enumerated() {
            let n = AVAudioFrameCount(s.upperBound - s.lowerBound)
            if i < pieces.count - 1 { node.scheduleSegment(f, startingFrame: s.lowerBound, frameCount: n, at: nil, completionHandler: nil); continue }
            node.scheduleSegment(f, startingFrame: s.lowerBound, frameCount: n, at: nil, completionCallbackType: .dataConsumed) { [weak self] _ in
                DispatchQueue.main.async { guard let self = self, gen == self.generation else { return }; self.queue(f, l, gen) }
            }
        }
    }

    /// frames of the file's rate played since `play`; nil before the first buffer has been rendered
    var played: Int64? {
        guard node.isPlaying, let nt = node.lastRenderTime, nt.isSampleTimeValid,
              let pt = node.playerTime(forNodeTime: nt) else { return nil }
        var t = pt.sampleTime
        if !offline { t -= Int64(engine.outputNode.presentationLatency * pt.sampleRate * Double(speed)) }
        return Swift.max(0, t)
    }

    func stop() {
        generation += 1
        node.stop()
        engine.stop()
        plan = nil
    }

    /// after the output device or its format changed: everything is connected again (the caller plays again)
    func rebuild() { stop(); engine.reset(); connect() }
}
