// Player.swift: the file, the transport, the folder and the recent list. Files are only ever read.
import Foundation
import AppKit
import AVFoundation
import CoreAudio
import UniformTypeIdentifiers

/// what moves 30 times a second: its own object, so the menus and buttons are not redrawn with it
final class Head: ObservableObject {
    @Published var frame: Double = 0
    @Published var meter = Meter()
}

/// the part of the file the waveform shows, in frames
final class Zoom: ObservableObject {
    @Published var start: Double = 0
    @Published var length: Double = 1
    var total: Double = 1
    var follow = true
    var minimum: Double { Swift.min(total, 64) }
    /// the pointer over the waveform, 0...1 across it: the centre the zoom keys use
    var hover: Double?
    var factor: Double { total / Swift.max(1, length) }
    func reset(_ total: Double) { self.total = Swift.max(1, total); start = 0; length = self.total; follow = true }
    func fit() { start = 0; length = total; follow = true }
    /// after a cut or an undo: the same closeness where it fits
    func resize(_ t: Double) {
        let whole = length >= total - 0.5
        total = Swift.max(1, t)
        length = whole ? total : Swift.min(total, Swift.max(minimum, length))
        set(start: start)
    }
    /// + and −: round the pointer when it is over the waveform, else round the playhead, else the middle
    func step(_ k: Double, playhead: Double) {
        let p = (playhead - start) / length
        zoom(k, at: hover ?? (p >= 0 && p <= 1 ? p : 0.5))
    }
    /// `k` > 1 zooms in, keeping the frame under `at` (0...1 of the view) where it is
    func zoom(_ k: Double, at: Double) {
        let anchor = start + at * length
        let n = Swift.min(total, Swift.max(minimum, length / k))
        length = n
        set(start: anchor - at * n)
    }
    func set(start s: Double) { start = Swift.min(Swift.max(0, s), Swift.max(0, total - length)) }
    func scroll(_ frames: Double) { follow = false; set(start: start + frames) }
    /// the page turns when the playhead runs out of it
    func show(_ frame: Double) {
        guard follow, length < total, frame < start || frame > start + length * 0.98 else { return }
        set(start: frame - length * 0.02)
    }
}

struct Opened {
    let source: URL          // the chosen file
    let file: AVAudioFile    // what is read: the file itself, or a temporary decoded copy
    let info: String
    let kind: SaveKind
    let stamp: FileStamp?
}

enum Loader {
    static let native = ["wav", "wave", "bwf", "aif", "aiff", "aifc", "mp3", "m4a", "m4b", "aac", "flac", "caf", "mp4", "au", "snd", "ac3", "amr"]
    static let viaFFmpeg = ["mkv", "mka", "webm", "ogg", "oga", "opus", "mov", "wma", "m4v"]
    static var all: [String] { native + viaFFmpeg }
    static let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
    static var temp: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("community.auroville.mantrasoundplayer/decoded")
    }
    static func clean() { try? FileManager.default.removeItem(at: temp) }
    static func run(_ exe: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    struct Failure: LocalizedError { let text: String; var errorDescription: String? { text } }

    static func open(_ url: URL) throws -> Opened {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure(text: "\(url.lastPathComponent) is not there any more.") }
        if let f = try? AVAudioFile(forReading: url), f.length > 0, f.processingFormat.channelCount <= 2 {
            return Opened(source: url, file: f, info: describe(url, f, direct: true),
                          kind: Saver.kind(url, f, converted: false), stamp: FileStamp(url))
        }
        // MKV, WebM, Ogg and more than two channels: a temporary stereo (or mono) copy made by ffmpeg, the file untouched
        guard let ff = ffmpeg else { throw Failure(text: "\(url.lastPathComponent): this format needs ffmpeg, which is not on this Mac.") }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let out = temp.appendingPathComponent(UUID().uuidString + ".caf")
        let stamp = FileStamp(url)
        var args = ["-v", "error", "-nostdin", "-y", "-i", "file:" + url.path, "-map", "0:a:0", "-vn"]
        args += ["-af", "aformat=channel_layouts=mono|stereo"]
        args += ["-c:a", "pcm_f32le", out.path]
        guard run(ff, args), let f = try? AVAudioFile(forReading: out), f.length > 0, f.processingFormat.channelCount <= 2 else {
            try? FileManager.default.removeItem(at: out)
            throw Failure(text: "\(url.lastPathComponent) has no sound this player can read.")
        }
        return Opened(source: url, file: f, info: describe(url, f, direct: false), kind: Saver.kind(url, f, converted: true), stamp: stamp)
    }

    static func describe(_ url: URL, _ f: AVAudioFile, direct: Bool) -> String {
        var parts = [url.pathExtension.uppercased()]
        let rate = f.processingFormat.sampleRate
        let k = rate / 1000
        parts.append(k == k.rounded() ? String(format: "%.0f kHz", k) : String(format: "%.1f kHz", k))
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if direct {
            let s = f.fileFormat.settings
            let id = (s[AVFormatIDKey] as? NSNumber)?.uint32Value ?? 0
            if id == kAudioFormatLinearPCM, let bits = (s[AVLinearPCMBitDepthKey] as? NSNumber)?.intValue {
                let float = (s[AVLinearPCMIsFloatKey] as? NSNumber)?.boolValue ?? false
                parts.append("\(bits) bit\(float ? " float" : "")")
            } else if id != kAudioFormatFLAC && id != kAudioFormatAppleLossless && f.length > 0 && bytes > 0 {
                parts.append(String(format: "%.0f kbps", Double(bytes) * 8 / (Double(f.length) / rate) / 1000))
            }
        } else { parts.append("decoded by ffmpeg") }
        parts.append(f.processingFormat.channelCount == 1 ? "mono" : "stereo")
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        return parts.joined(separator: " · ")
    }

    /// the sound files beside this one, in Finder's order
    static func folder(of url: URL) -> [URL] {
        let list = (try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return list.filter { all.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

enum Output {
    static var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    static var name: String {
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != 0 else { return "no output" }
        var a = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var s: Unmanaged<CFString>? = nil; var n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &n, &s) == noErr, let v = s else { return "?" }
        return v.takeRetainedValue() as String
    }
}

enum Unsaved { case save, discard, cancel }

final class Player: ObservableObject {
    static let speeds: [Float] = [0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 2]
    static let sliderLow: Float = -60

    let head = Head()
    let zoom = Zoom()
    @Published private(set) var source: URL?
    @Published private(set) var info = ""
    @Published private(set) var peaks = Peaks(channels: 0)
    @Published private(set) var playing = false
    @Published private(set) var loop = false
    @Published private(set) var selection: Range<Int64>?
    @Published private(set) var edits = EditList(length: 0)
    @Published private(set) var undos: [(EditList, Range<Int64>)] = []
    @Published private(set) var redos: [(EditList, Range<Int64>)] = []
    @Published private(set) var snap = true
    @Published private(set) var note: String?                   // what the last cut or save did
    @Published private(set) var saving = false
    @Published private(set) var volumeDB: Float = 0            // sliderLow and below = silent
    @Published private(set) var speed: Float = 1
    @Published private(set) var recent: [String] = []
    @Published private(set) var folder: [URL] = []
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var output = ""

    /// the app's own questions (nil in the test modes)
    var askUnsaved: (() -> Unsaved)?
    var chooseDestination: ((SaveSource) -> URL?)?

    private(set) var rate: Double = 48000
    private(set) var saveSource: SaveSource?
    private var reader: AVAudioFile?
    private var cache: (range: Range<Int64>, list: EditList, data: [[Float]])?
    let engine: Engine
    private let live: Bool
    private var timer: Timer?
    private var openCount = 0
    private var retry: DispatchWorkItem?

    /// `live` false: the test and screenshot modes; nothing is remembered and no sound device is touched
    init(live: Bool = true) {
        self.live = live
        engine = Engine(offline: !live)
        guard live else { output = "Default output"; return }
        let d = UserDefaults.standard
        if d.object(forKey: "volumeDB") != nil { volumeDB = min(max(d.float(forKey: "volumeDB"), Self.sliderLow), 0) }
        if d.object(forKey: "zeroSnap") != nil { snap = d.bool(forKey: "zeroSnap") }
        recent = (d.stringArray(forKey: "recent") ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        engine.volume = Self.gain(volumeDB)
        output = Output.name
        // the output changed (headphones, a device unplugged, another default): the engine is started again where it was
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine.engine, queue: .main) { [weak self] _ in
            self?.deviceChanged()
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Output.address, DispatchQueue.main) { [weak self] _, _ in
            self?.deviceChanged()
        }
    }

    var loaded: Bool { source != nil }
    /// the edited sound's frames
    var length: Int64 { edits.length }
    var seconds: Double { Double(length) / rate }
    var position: Double { head.frame / rate }
    var dirty: Bool { loaded && edits.changed }
    var channels: Int { peaks.channels }
    static func gain(_ db: Float) -> Float { db <= sliderLow + 0.01 ? 0 : pow(10, db / 20) }

    // ---------------------------------------------------------------- opening
    /// before unsaved cuts would be lost: save, throw away, or stay
    func guardUnsaved(_ then: @escaping () -> Void) {
        guard !saving else { return }
        guard dirty, let ask = askUnsaved else { then(); return }
        pause()
        switch ask() {
        case .save: save(then: then)
        case .discard: discard(); then()
        case .cancel: break
        }
    }
    func discard() {
        pause()
        edits = EditList(length: edits.sourceLength); undos = []; redos = []; selection = nil; note = nil; cache = nil
        head.frame = min(head.frame, Double(max(0, length - 1)))
        zoom.reset(Double(length))
    }

    /// never starts to play by itself; `keepPlaying` is previous / next while playing
    func open(_ url: URL, keepPlaying: Bool = false) {
        let was = keepPlaying && playing
        guardUnsaved { [weak self] in self?.openNow(url, keepPlaying: was) }
    }

    private func openNow(_ url: URL, keepPlaying: Bool, then: (() -> Void)? = nil) {
        pause()
        openCount += 1
        let n = openCount
        busy = true; error = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Loader.open(url) }
            DispatchQueue.main.async {
                guard n == self.openCount else { return }
                self.busy = false
                switch result {
                case .success(let o):
                    self.take(o, sync: false)
                    if keepPlaying { self.play() }
                    then?()
                case .failure(let e): self.error = e.localizedDescription
                }
            }
        }
    }

    func take(_ o: Opened, sync: Bool) {
        engine.stop(); playing = false; stopTimer()
        do { try engine.use(o.file) } catch { self.error = "The sound engine refused this file: \(error.localizedDescription)"; return }
        let old = source
        source = o.source; info = o.info
        rate = o.file.processingFormat.sampleRate
        saveSource = SaveSource(url: o.source, readURL: o.file.url, kind: o.kind, stamp: o.stamp)
        reader = try? AVAudioFile(forReading: o.file.url)
        edits = EditList(length: o.file.length); undos = []; redos = []; cache = nil
        selection = nil; error = nil; note = nil
        head.frame = 0; head.meter = Meter()
        zoom.reset(Double(length))
        peaks.cancel()
        peaks = Peaks(channels: Int(o.file.processingFormat.channelCount))
        peaks.load(o.file.url, sync: sync)
        // only the newest decoded copy is kept
        if old != nil, let files = try? FileManager.default.contentsOfDirectory(at: Loader.temp, includingPropertiesForKeys: nil) {
            for f in files where f.lastPathComponent != o.file.url.lastPathComponent { try? FileManager.default.removeItem(at: f) }
        }
        guard live else { folder = [o.source]; return }
        folder = Loader.folder(of: o.source)
        recent = Array(([o.source.path] + recent.filter { $0 != o.source.path }).prefix(10))
        UserDefaults.standard.set(recent, forKey: "recent")
        NSDocumentController.shared.noteNewRecentDocumentURL(o.source)
    }

    private var index: Int? { source.flatMap { s in folder.firstIndex { $0.lastPathComponent == s.lastPathComponent } } }
    var hasPrevious: Bool { (index ?? 0) > 0 }
    var hasNext: Bool { index.map { $0 + 1 < folder.count } ?? false }
    var folderText: String { index.map { "\($0 + 1) of \(folder.count)" } ?? "" }
    func step(_ d: Int) {
        guard let s = source else { return }
        folder = Loader.folder(of: s)
        guard let i = index, folder.indices.contains(i + d) else { return }
        open(folder[i + d], keepPlaying: true)
    }

    // ---------------------------------------------------------------- the samples as edited
    /// the loudest sample between two timeline frames, from the waveform data
    func level(_ channel: Int, _ from: Double, _ to: Double) -> Float {
        let a = Int64(max(0, from)), b = max(a + 1, Int64(to.rounded(.up)))
        var m: Float = 0
        for p in edits.pieces(a..<b) { m = max(m, peaks.max(channel, Double(p.lowerBound), Double(p.upperBound))) }
        return m
    }

    /// the samples themselves, for the closest zoom and for ZERO; the last read is kept
    func samples(_ r: Range<Int64>) -> [[Float]] {
        if let c = cache, c.range == r, c.list == edits { return c.data }
        guard let f = reader else { return [] }
        let n = Int(f.processingFormat.channelCount)
        var out = Array(repeating: [Float](), count: n)
        for p in edits.pieces(r) {
            let count = AVAudioFrameCount(p.upperBound - p.lowerBound)
            guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: count) else { break }
            f.framePosition = p.lowerBound
            while b.frameLength < count {
                guard let part = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: count - b.frameLength),
                      (try? f.read(into: part)) != nil, part.frameLength > 0, let d = part.floatChannelData else { break }
                for c in 0..<n { out[c].append(contentsOf: UnsafeBufferPointer(start: d[c], count: Int(part.frameLength))) }
                b.frameLength += part.frameLength
            }
        }
        cache = (r, edits, out)
        return out
    }

    // ---------------------------------------------------------------- the transport
    /// the selection loops while there is one and LOOP is on; with no selection the whole sound
    private var loopRange: Range<Int64>? { loop ? (selection ?? (length > 0 ? 0..<length : nil)) : nil }

    func toggle() { playing ? pause() : play() }

    func play() {
        guard loaded, length > 0, !saving else { return }
        var from = Int64(head.frame)
        if let l = loopRange { if from < l.lowerBound || from >= l.upperBound { from = l.lowerBound } }
        else if from >= length - 1 { from = 0 }
        zoom.follow = true
        start(from)
    }

    private func start(_ from: Int64) {
        do {
            let p = Plan(start: from, length: length, loop: loopRange)
            try engine.play(p, edits)
            head.frame = Double(p.start)
            playing = true; error = nil
            startTimer()
        } catch {
            pause()
            self.error = "The output would not start: \(error.localizedDescription)"
        }
    }

    func pause() {
        retry?.cancel()
        if playing { tick() }
        playing = false
        engine.stop()
        stopTimer()
        head.meter = Meter()
    }

    /// back to the start of the selection, or of the sound
    func stop() {
        pause()
        head.frame = Double(selection?.lowerBound ?? 0)
        zoom.follow = true; zoom.show(head.frame)
    }

    func seek(_ frame: Double) {
        guard loaded else { return }
        let f = min(max(0, frame), Double(max(0, length - 1)))
        // a jump outside the loop while it plays: the loop is switched off, so the click is obeyed
        if loop, let s = selection, !s.contains(Int64(f)) { loop = false }
        head.frame = f
        zoom.follow = true; zoom.show(f)
        if playing { start(Int64(f)) }
    }

    func skip(_ s: Double) { seek(head.frame + s * rate) }

    func setLoop(_ on: Bool) {
        if playing { tick() }
        loop = on
        if playing { start(Int64(head.frame)) }
    }

    // ---------------------------------------------------------------- selecting
    /// while paused the playhead goes to the selection's start, so play plays what is selected
    func select(_ a: Double, _ b: Double) {
        guard loaded else { return }
        let lo = Int64(max(0, min(a, b)).rounded()), hi = Int64(min(Double(length), max(a, b)).rounded())
        guard hi > lo else { return }
        if playing { tick() }
        selection = lo..<hi
        if !playing { head.frame = Double(lo) } else if loop { start(Int64(head.frame)) }
    }
    func selectAll() { if loaded { select(0, Double(length)) } }
    /// I and O: the selection's start or end at the playhead
    func markIn() { if playing { tick() }; let at = head.frame; let b = selection.map { Double($0.upperBound) } ?? Double(length); select(at, at < b ? b : Double(length)) }
    func markOut() { if playing { tick() }; let at = head.frame; let a = selection.map { Double($0.lowerBound) } ?? 0; select(at > a ? a : 0, at) }
    func clearSelection() {
        guard selection != nil else { return }
        if playing { tick() }
        selection = nil; loop = false
        if playing { start(Int64(head.frame)) }
    }

    // ---------------------------------------------------------------- cutting
    var canDelete: Bool { selection != nil && !saving }
    func toggleSnap() { snap.toggle(); if live { UserDefaults.standard.set(snap, forKey: "zeroSnap") } }

    func delete() {
        guard let s = selection, !saving else { return }
        if playing { tick() }
        let mono: (Range<Int64>) -> [Float] = { range in
            let d = self.samples(range)
            guard let first = d.first else { return [] }
            return d.count > 1 ? zip(first, d[1]).map { $0 + $1 } : first
        }
        let r = snap ? ZeroSnap.apply(s, length: length, rate: rate, mono: mono) : s
        let next = edits.removing(r)
        guard next.length > 0 else { error = "That would delete the whole sound: nothing was removed."; return }
        undos.append((edits, s)); redos = []
        let removed = r.upperBound - r.lowerBound
        let at = Int64(head.frame)
        apply(next, playhead: playing && at >= r.upperBound ? at - removed : playing && at < r.lowerBound ? at : r.lowerBound, selection: nil)
        let moved = (r.lowerBound - s.lowerBound) + (s.upperBound - r.upperBound)
        note = "removed \(timeText(Double(removed) / rate, tenths: false)).\(String(format: "%03d", Int(Double(removed) / rate * 1000) % 1000))"
            + (moved > 0 ? " · ZERO kept \(moved) samples at the edges" : "")
    }

    func undo() {
        guard let last = undos.last, !saving else { return }
        let (list, sel) = last
        if playing { tick() }
        undos.removeLast(); redos.append((edits, sel))
        apply(list, playhead: sel.lowerBound, selection: sel)
        note = "undone"
    }
    func redo() {
        guard let last = redos.last, !saving else { return }
        let (list, sel) = last
        if playing { tick() }
        redos.removeLast(); undos.append((edits, sel))
        apply(list, playhead: sel.lowerBound, selection: nil)
        note = "redone"
    }

    private func apply(_ list: EditList, playhead: Int64, selection s: Range<Int64>?) {
        edits = list; selection = s; error = nil
        if s == nil { loop = false }
        head.frame = Double(min(max(0, playhead), max(0, length - 1)))
        zoom.resize(Double(length))
        zoom.show(head.frame)
        if playing { start(Int64(head.frame)) }
    }

    // ---------------------------------------------------------------- saving
    /// over the file itself where that loses nothing; otherwise Save As
    func save(then: (() -> Void)? = nil) {
        guard dirty, let s = saveSource else { then?(); return }
        if s.kind.inPlace { write(s.url, then: then) } else { saveAs(then: then) }
    }
    func saveAs(then: (() -> Void)? = nil) {
        guard loaded, !saving, let s = saveSource else { return }
        pause()
        guard let dest = chooseDestination?(s) else { return }
        write(dest, then: then)
    }
    private func write(_ dest: URL, then: (() -> Void)?) {
        guard !saving, let s = saveSource else { return }
        pause()
        saving = true; error = nil; note = "saving and checking every sample…"
        let list = edits, over = Saver.same(dest, s.url), existed = FileManager.default.fileExists(atPath: dest.path)
        let at = head.frame
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Saver.save(s, list, to: dest) }
            DispatchQueue.main.async {
                self.saving = false
                switch result {
                case .success:
                    self.edits = EditList(length: self.edits.sourceLength)       // nothing is unsaved now
                    self.openNow(dest, keepPlaying: false) {
                        self.head.frame = min(at, Double(max(0, self.length - 1)))
                        self.note = "saved \(over ? "over the file" : dest.lastPathComponent), checked sample by sample"
                            + (existed ? " · the previous version is in the Trash" : "")
                        then?()
                    }
                case .failure(let e):
                    self.note = nil; self.error = "Not saved: \(e.localizedDescription)"
                }
            }
        }
    }

    // ---------------------------------------------------------------- volume and speed
    func setVolume(_ db: Float) {
        volumeDB = min(max(db, Self.sliderLow), 0)
        engine.volume = Self.gain(volumeDB)
        if live { UserDefaults.standard.set(volumeDB, forKey: "volumeDB") }
    }
    var volumeText: String { volumeDB <= Self.sliderLow + 0.01 ? "−∞ dB" : volumeDB > -0.05 ? "0.0 dB" : String(format: "−%.1f dB", -volumeDB) }
    func setSpeed(_ s: Float) {
        if playing { tick() }
        speed = s; engine.speed = s
        if playing { start(Int64(head.frame)) }
    }
    func stepSpeed(_ d: Int) {
        let i = Self.speeds.firstIndex(of: speed) ?? 3
        setSpeed(Self.speeds[min(max(i + d, 0), Self.speeds.count - 1)])
    }

    // ---------------------------------------------------------------- the clock and the meter
    private func startTimer() {
        guard live, timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private func stopTimer() { timer?.invalidate(); timer = nil }

    func tick() {
        guard playing, let p = engine.plan, let t = engine.played else { return }
        if p.finished(after: t) {
            playing = false; engine.stop(); stopTimer()
            head.frame = Double(length); head.meter = Meter()
            return
        }
        let f = Double(p.frame(after: t))
        head.frame = f
        zoom.show(f)
        // the meter: the file's own peaks under the playhead, after the volume
        let g = Self.gain(volumeDB), from = f - rate / 30 * Double(speed)
        let l = level(0, from, f + 1) * g
        let r = channels > 1 ? level(1, from, f + 1) * g : l
        var m = head.meter; m.feed(l, r, dt: 1.0 / 30); head.meter = m
    }

    /// the screenshot mode: cuts, a selection and a position without any sound
    func pose(cut: Bool) {
        let n = Double(length)
        if cut { select(0.17 * n, 0.24 * n); delete() }
        let m = Double(length)
        select(0.46 * m, 0.63 * m)
        head.frame = 0.52 * m
        var meter = Meter(); meter.feed(0.42, 0.3, dt: 0.033); head.meter = meter
    }

    private func deviceChanged() {
        output = Output.name
        guard playing else { engine.rebuild(); return }
        let at = Int64(head.frame)
        engine.rebuild()
        retry?.cancel()
        resume(at, tries: 6)
    }
    private func resume(_ at: Int64, tries: Int) {
        let w = DispatchWorkItem { [weak self] in
            guard let self = self, self.playing else { return }
            do { try self.engine.play(Plan(start: at, length: self.length, loop: self.loopRange), self.edits) }
            catch {
                if tries > 1 { self.engine.rebuild(); self.resume(at, tries: tries - 1) }
                else { self.pause(); self.error = "The new output would not start: \(error.localizedDescription). Press play to try again." }
            }
        }
        retry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
}
