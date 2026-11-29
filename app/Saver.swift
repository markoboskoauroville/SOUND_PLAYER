// Saver.swift: writing the cut file without losing anything, and never harming the original.
//   PCM WAV / RF64, AIFF / AIFC, CAF : the kept sample bytes are copied as they are (no decoding), the other chunks too;
//                                      sample positions in cue, smpl, MARK, fact, COMM and bext are moved with the cuts.
//   FLAC, Apple Lossless (m4a)       : re-encoded losslessly; tags and pictures carried over.
//   MP3, AAC and everything lossy, and files read through ffmpeg: never written in place; Save As WAV only.
// Every save: a temporary file beside the target, checked sample by sample against the original, the previous file
// copied to the Trash, then one atomic rename.
import Foundation
import AVFoundation
import CryptoKit
import AudioToolbox

extension AVAudioFile {
    /// the file's own format, copied while the format object is certainly alive
    var asbd: AudioStreamBasicDescription {
        let format = fileFormat
        return withExtendedLifetime(format) { format.streamDescription.pointee }
    }
}

enum SaveKind: Equatable {
    case pcm(String)            // "wav", "aiff", "caf"
    case flac(Int)              // bits
    case alac(Int)
    case exportOnly(String)     // why it cannot be written in place
    var inPlace: Bool { if case .exportOnly = self { return false }; return true }
    var promise: String {
        switch self {
        case .pcm: return "SAVE copies the kept samples bit for bit"
        case .flac: return "SAVE re-encodes FLAC losslessly and checks every sample"
        case .alac: return "SAVE re-encodes Apple Lossless and checks every sample"
        case .exportOnly(let why): return why
        }
    }
    var extensions: [String] {
        switch self {
        case .pcm(let c): return c == "wav" ? ["wav", "wave", "bwf"] : c == "aiff" ? ["aiff", "aif", "aifc"] : ["caf"]
        case .flac: return ["flac"]
        case .alac: return ["m4a"]
        case .exportOnly: return []
        }
    }
}

struct FileStamp: Equatable {
    let size: Int, modified: Date
    init?(_ url: URL) {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let s = a[.size] as? Int, let m = a[.modificationDate] as? Date else { return nil }
        size = s; modified = m
    }
}

struct SaveSource {
    let url: URL            // the chosen file
    let readURL: URL        // what is decoded: the file, or the ffmpeg copy
    let kind: SaveKind
    let stamp: FileStamp?
}

struct SaveError: LocalizedError { let text: String; var errorDescription: String? { text }
    init(_ t: String) { text = t } }

// ---------------------------------------------------------------- bytes
private extension Data {
    func u(_ at: Int, _ n: Int, big: Bool) -> UInt64 {
        var v: UInt64 = 0
        let s = startIndex + at
        for i in 0..<n { v |= UInt64(self[s + i]) << (8 * (big ? n - 1 - i : i)) }
        return v
    }
    mutating func put(_ v: UInt64, _ at: Int, _ n: Int, big: Bool) {
        let s = startIndex + at
        for i in 0..<n { self[s + i] = UInt8((v >> (8 * (big ? n - 1 - i : i))) & 255) }
    }
    mutating func add(_ v: UInt64, _ n: Int, big: Bool) {
        for i in 0..<n { append(UInt8((v >> (8 * (big ? n - 1 - i : i))) & 255)) }
    }
    mutating func tag(_ s: String) { append(contentsOf: Array(s.utf8)) }
}

private func readBytes(_ h: FileHandle, _ at: UInt64, _ n: Int) throws -> Data {
    try h.seek(toOffset: at)
    let d = try h.read(upToCount: n) ?? Data()
    guard d.count == n else { throw SaveError("the file ends early") }
    return d
}

// ---------------------------------------------------------------- PCM containers
struct PCMFile {
    struct Chunk { let id: String; let offset: UInt64; let size: UInt64 }
    let container: String       // wav, aiff, caf
    let head: Data              // the first bytes of the file (form type, CAF version)
    let chunks: [Chunk]
    let dataStart: UInt64       // the first sample byte
    let frames: Int64
    let bytesPerFrame: Int

    static func read(_ url: URL) throws -> PCMFile {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let total = try h.seekToEnd()
        guard total > 12 else { throw SaveError("too short") }
        let head = try readBytes(h, 0, 12)
        let magic = String(decoding: head.prefix(4), as: UTF8.self)
        let form = String(decoding: head.suffix(4), as: UTF8.self)
        var chunks: [Chunk] = []
        if (magic == "RIFF" || magic == "RF64" || magic == "BW64") && form == "WAVE" {
            var at: UInt64 = 12, data64: UInt64? = nil, bpf = 0, dataChunk: Chunk? = nil
            while at + 8 <= total {
                let c = try readBytes(h, at, 8)
                let id = String(decoding: c.prefix(4), as: UTF8.self)
                var size = c.u(4, 4, big: false)
                if id == "data", size == 0xFFFFFFFF, let d = data64 { size = d }
                guard at + 8 + size <= total else { throw SaveError("a chunk runs past the end of the file") }
                let ch = Chunk(id: id, offset: at + 8, size: size)
                if id == "ds64", size >= 24 { data64 = try readBytes(h, at + 16, 8).u(0, 8, big: false) }
                if id == "fmt ", size >= 16 {
                    let f = try readBytes(h, at + 8, Int(min(size, 40)))
                    var tag = f.u(0, 2, big: false)
                    if tag == 0xFFFE, f.count >= 26 { tag = f.u(24, 2, big: false) }
                    guard [1, 3, 6, 7].contains(tag) else { throw SaveError("compressed WAV") }
                    bpf = Int(f.u(12, 2, big: false))
                }
                if id == "data" { guard dataChunk == nil else { throw SaveError("two data chunks") }; dataChunk = ch }
                chunks.append(ch)
                at += 8 + size + (size & 1)
            }
            guard let d = dataChunk, bpf > 0, d.size % UInt64(bpf) == 0 else { throw SaveError("no clean PCM data") }
            return PCMFile(container: "wav", head: head, chunks: chunks, dataStart: d.offset, frames: Int64(d.size) / Int64(bpf), bytesPerFrame: bpf)
        }
        if magic == "FORM" && (form == "AIFF" || form == "AIFC") {
            var at: UInt64 = 12, bpf = 0, frames: Int64 = 0, start: UInt64 = 0, length: UInt64 = 0
            while at + 8 <= total {
                let c = try readBytes(h, at, 8)
                let id = String(decoding: c.prefix(4), as: UTF8.self)
                let size = c.u(4, 4, big: true)
                guard at + 8 + size <= total else { throw SaveError("a chunk runs past the end of the file") }
                if id == "COMM", size >= 18 {
                    let f = try readBytes(h, at + 8, Int(min(size, 22)))
                    let channels = Int(f.u(0, 2, big: true)), bits = Int(f.u(6, 2, big: true))
                    frames = Int64(f.u(2, 4, big: true))
                    var bytes = (bits + 7) / 8
                    if form == "AIFC" {
                        guard f.count >= 22 else { throw SaveError("AIFC without a format") }
                        let kinds: [String: Int] = ["NONE": bytes, "twos": bytes, "sowt": bytes, "raw ": bytes, "fl32": 4, "FL32": 4,
                                                    "fl64": 8, "FL64": 8, "in24": 3, "in32": 4, "ulaw": 1, "ULAW": 1, "alaw": 1, "ALAW": 1]
                        guard let k = kinds[String(decoding: f.suffix(4), as: UTF8.self)] else { throw SaveError("compressed AIFF") }
                        bytes = k
                    }
                    bpf = bytes * channels
                }
                if id == "SSND", size >= 8 {
                    let o = try readBytes(h, at + 8, 4).u(0, 4, big: true)
                    start = at + 16 + o; length = size >= 8 + o ? size - 8 - o : 0
                }
                chunks.append(Chunk(id: id, offset: at + 8, size: size))
                at += 8 + size + (size & 1)
            }
            guard bpf > 0, start > 0, frames > 0, UInt64(frames) * UInt64(bpf) <= length else { throw SaveError("no clean PCM data") }
            return PCMFile(container: "aiff", head: head, chunks: chunks, dataStart: start, frames: frames, bytesPerFrame: bpf)
        }
        if magic == "caff" {
            var at: UInt64 = 8, bpf = 0, start: UInt64 = 0, length: UInt64 = 0
            while at + 12 <= total {
                let c = try readBytes(h, at, 12)
                let id = String(decoding: c.prefix(4), as: UTF8.self)
                var size = c.u(4, 8, big: true)
                if id == "data" && size == UInt64.max { size = total - at - 12 }
                guard size <= total, at + 12 + size <= total else { throw SaveError("a chunk runs past the end of the file") }
                if id == "desc", size >= 32 {
                    let f = try readBytes(h, at + 12, 32)
                    let format = String(decoding: f[(f.startIndex + 8)..<(f.startIndex + 12)], as: UTF8.self)
                    guard format == "lpcm", f.u(20, 4, big: true) == 1 else { throw SaveError("compressed CAF") }
                    bpf = Int(f.u(16, 4, big: true))
                }
                if id == "data", size >= 4 { start = at + 16; length = size - 4 }
                chunks.append(Chunk(id: id, offset: at + 12, size: size))
                at += 12 + size
            }
            guard bpf > 0, start > 0, length % UInt64(bpf) == 0 else { throw SaveError("no clean PCM data") }
            return PCMFile(container: "caf", head: try readBytes(h, 0, 8), chunks: chunks, dataStart: start, frames: Int64(length) / Int64(bpf), bytesPerFrame: bpf)
        }
        throw SaveError("not a PCM container")
    }

    /// the SHA-256 of the sample bytes of these frames, in order
    static func hash(_ url: URL, _ f: PCMFile, _ ranges: [Range<Int64>]) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var sha = SHA256()
        try each(h, f, ranges) { sha.update(data: $0) }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func each(_ h: FileHandle, _ f: PCMFile, _ ranges: [Range<Int64>], _ give: (Data) throws -> Void) throws {
        for r in ranges {
            var at = f.dataStart + UInt64(r.lowerBound) * UInt64(f.bytesPerFrame)
            var left = Int(r.upperBound - r.lowerBound) * f.bytesPerFrame
            while left > 0 {
                try autoreleasepool {
                    let n = Swift.min(left, 1 << 20)
                    try give(try readBytes(h, at, n))
                    at += UInt64(n); left -= n
                }
            }
        }
    }

    /// the new file: every chunk in its order, the samples cut
    static func write(_ source: URL, _ f: PCMFile, _ list: EditList, to out: URL) throws {
        let h = try FileHandle(forReadingFrom: source)
        defer { try? h.close() }
        guard FileManager.default.createFile(atPath: out.path, contents: nil) else { throw SaveError("the folder cannot be written") }
        let w = try FileHandle(forWritingTo: out)
        defer { try? w.close() }
        let kept = list.length
        let dataBytes = UInt64(kept) * UInt64(f.bytesPerFrame)
        let big = f.container != "wav"
        let rf64 = f.container == "wav" && dataBytes > 0xFFF00000
        // chunks whose contents would be wrong after a cut and carry nothing of his own
        let drop: Set<String> = ["ds64", "PEAK", "levl", "peak", "ovvw", "mark", "regn"]
        if f.container == "caf" { try w.write(contentsOf: f.head) }
        else {
            var d = Data(); d.tag(rf64 ? "RF64" : f.container == "wav" ? "RIFF" : "FORM"); d.add(0, 4, big: big)
            d.append(f.head.suffix(4))
            if rf64 { d.tag("ds64"); d.add(28, 4, big: false); d.append(Data(count: 28)) }
            try w.write(contentsOf: d)
        }
        for c in f.chunks where !drop.contains(c.id) {
            let isData = (f.container == "wav" && c.id == "data") || (f.container == "aiff" && c.id == "SSND") || (f.container == "caf" && c.id == "data")
            if isData {
                var d = Data(); d.tag(c.id)
                if f.container == "wav" { d.add(rf64 ? 0xFFFFFFFF : dataBytes, 4, big: false) }
                else if f.container == "aiff" { d.add(dataBytes + 8, 4, big: true); d.add(0, 8, big: true) }
                else { d.add(dataBytes + 4, 8, big: true); d.append(try readBytes(h, c.offset, 4)) }
                try w.write(contentsOf: d)
                try each(h, f, list.segments) { try w.write(contentsOf: $0) }
                if f.container != "caf" && dataBytes & 1 == 1 { try w.write(contentsOf: Data([0])) }
                continue
            }
            guard c.size < 1 << 28 else { throw SaveError("a very large extra chunk (\(c.id))") }
            var body = try readBytes(h, c.offset, Int(c.size))
            if f.container == "wav" { body = adjustWAV(c.id, body, list) }
            else if f.container == "aiff" {
                if c.id == "COMM", body.count >= 6 { body.put(UInt64(kept), 2, 4, big: true) }
                if c.id == "MARK" { body = adjustMARK(body, list) }
            }
            var d = Data(); d.tag(c.id); d.add(UInt64(body.count), f.container == "caf" ? 8 : 4, big: big); d.append(body)
            if f.container != "caf" && body.count & 1 == 1 { d.append(0) }
            try w.write(contentsOf: d)
        }
        let total = try w.offset()
        if f.container == "wav" {
            var s = Data()
            if rf64 {
                s.add(0xFFFFFFFF, 4, big: false); try w.seek(toOffset: 4); try w.write(contentsOf: s)
                var x = Data(); x.add(total - 8, 8, big: false); x.add(dataBytes, 8, big: false); x.add(UInt64(kept), 8, big: false); x.add(0, 4, big: false)
                try w.seek(toOffset: 20); try w.write(contentsOf: x)
            } else {
                guard total - 8 <= 0xFFFFFFFF else { throw SaveError("too large for a WAV file") }
                s.add(total - 8, 4, big: false); try w.seek(toOffset: 4); try w.write(contentsOf: s)
            }
        } else if f.container == "aiff" {
            var s = Data(); s.add(total - 8, 4, big: true); try w.seek(toOffset: 4); try w.write(contentsOf: s)
        }
        try w.synchronize()
    }

    /// cue points and sampler loops move with the cuts (those inside a cut go), fact and the BWF time reference follow
    static func adjustWAV(_ id: String, _ body: Data, _ list: EditList) -> Data {
        var d = Data(body)
        if id == "fact", d.count >= 4 { d.put(UInt64(list.length), 0, 4, big: false) }
        if id == "bext", d.count >= 346, let first = list.segments.first?.lowerBound {
            d.put(d.u(338, 8, big: false) &+ UInt64(first), 338, 8, big: false)
        }
        if id == "cue ", d.count >= 4 {
            let n = Int(d.u(0, 4, big: false))
            var kept = Data(), count: UInt64 = 0
            for i in 0..<n where 4 + (i + 1) * 24 <= d.count {
                var p = Data(d[(4 + i * 24)..<(4 + (i + 1) * 24)])
                let at = list.place(ofSource: Int64(p.u(20, 4, big: false)))
                guard at.kept else { continue }
                p.put(UInt64(at.at), 4, 4, big: false); p.put(UInt64(at.at), 20, 4, big: false)
                kept.append(p); count += 1
            }
            var out = Data(); out.add(count, 4, big: false); out.append(kept); return out
        }
        if id == "smpl", d.count >= 36 {
            let n = Int(d.u(28, 4, big: false))
            var out = Data(d[0..<36]), count: UInt64 = 0
            for i in 0..<n where 36 + (i + 1) * 24 <= d.count {
                var p = Data(d[(36 + i * 24)..<(36 + (i + 1) * 24)])
                let a = list.place(ofSource: Int64(p.u(8, 4, big: false))), b = list.place(ofSource: Int64(p.u(12, 4, big: false)))
                guard a.kept && b.kept else { continue }
                p.put(UInt64(a.at), 8, 4, big: false); p.put(UInt64(b.at), 12, 4, big: false)
                out.append(p); count += 1
            }
            out.put(count, 28, 4, big: false)
            if 36 + n * 24 < d.count { out.append(d[(36 + n * 24)...]) }
            return out
        }
        return d
    }

    /// AIFF markers sit between samples: one inside a cut moves to the cut
    static func adjustMARK(_ body: Data, _ list: EditList) -> Data {
        var d = Data(body)
        guard d.count >= 2 else { return d }
        var at = 2
        for _ in 0..<Int(d.u(0, 2, big: true)) {
            guard at + 7 <= d.count else { break }
            let p = Int64(d.u(at + 2, 4, big: true))
            d.put(UInt64(list.place(ofSource: p).at), at + 2, 4, big: true)
            let name = Int(d[d.startIndex + at + 6])
            at += 6 + (name + 2) / 2 * 2
        }
        return d
    }
}

// ---------------------------------------------------------------- decoded samples (FLAC, ALAC, export)
enum Decoded {
    /// reads the file from its start in order and gives the kept frames, interleaved, in `format`
    static func stream(_ url: URL, _ format: AVAudioCommonFormat, _ list: EditList?, _ give: (AVAudioPCMBuffer) throws -> Void) throws {
        let f = try AVAudioFile(forReading: url, commonFormat: format, interleaved: true)
        let keep = (list ?? EditList(length: f.length)).segments
        guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1 << 16) else { throw SaveError("no memory") }
        var at: Int64 = 0
        let bpf = Int(f.processingFormat.streamDescription.pointee.mBytesPerFrame)
        while f.framePosition < f.length {
            try autoreleasepool {
                buf.frameLength = 0
                try f.read(into: buf)
                let n = Int64(buf.frameLength)
                guard n > 0 else { throw SaveError("the file stopped before its end") }
                for s in keep {
                    let a = Swift.max(s.lowerBound, at), b = Swift.min(s.upperBound, at + n)
                    guard a < b, let out = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(b - a)),
                          let src = buf.audioBufferList.pointee.mBuffers.mData, let dst = out.audioBufferList.pointee.mBuffers.mData else { continue }
                    out.frameLength = AVAudioFrameCount(b - a)
                    memcpy(dst, src + Int(a - at) * bpf, Int(b - a) * bpf)
                    try give(out)
                }
                at += n
            }
        }
    }

    static func hash(_ url: URL, _ format: AVAudioCommonFormat, _ list: EditList?) throws -> (String, Int64) {
        var sha = SHA256(), frames: Int64 = 0
        try stream(url, format, list) { b in feed(&sha, b); frames += Int64(b.frameLength) }
        return (sha.finalize().map { String(format: "%02x", $0) }.joined(), frames)
    }

    /// how the file's samples are held, so nothing is rounded: (bits, float)
    static func depth(_ url: URL, _ kind: SaveKind) -> (Int, Bool) {
        if case .flac(let b) = kind { return (b, false) }
        if case .alac(let b) = kind { return (b, false) }
        guard let f = try? AVAudioFile(forReading: url) else { return (32, true) }
        let d = f.asbd
        if d.mFormatID == kAudioFormatLinearPCM {
            return (Int(d.mBitsPerChannel), d.mFormatFlags & kAudioFormatFlagIsFloat != 0)
        }
        if d.mFormatID == kAudioFormatULaw || d.mFormatID == kAudioFormatALaw { return (16, false) }
        if d.mFormatID == kAudioFormatFLAC || d.mFormatID == kAudioFormatAppleLossless {
            return ([1: 16, 2: 24, 3: 24, 4: 32][d.mFormatFlags] ?? 24, false)
        }
        return (32, true)       // lossy: the decoder's own float samples
    }
    static func common(_ depth: (Int, Bool)) -> AVAudioCommonFormat { depth.1 ? (depth.0 > 32 ? .pcmFormatFloat64 : .pcmFormatFloat32) : .pcmFormatInt32 }

    /// writes the kept frames into a new file with these settings, then reads it back and compares every sample with what
    /// was given to the writer. One decoding pass: a lossy decoder (AAC noise filling) need not give the same floats twice.
    static func encode(_ source: URL, _ list: EditList, to out: URL, settings: [String: Any], format: AVAudioCommonFormat) throws {
        var sha = SHA256(), frames: Int64 = 0
        try autoreleasepool {
            let w = try AVAudioFile(forWriting: out, settings: settings, commonFormat: format, interleaved: true)
            try stream(source, format, list) { b in
                try w.write(from: b)
                feed(&sha, b); frames += Int64(b.frameLength)
            }
        }                                   // the writer is closed here
        let want = sha.finalize().map { String(format: "%02x", $0) }.joined()
        let got = try hash(out, format, nil)
        guard frames == list.length, got.1 == list.length else { throw SaveError("check failed: \(got.1) frames written, \(list.length) expected") }
        guard want == got.0 else { throw SaveError("check failed: the written samples differ from the decoded ones") }
    }

    private static func feed(_ sha: inout SHA256, _ b: AVAudioPCMBuffer) {
        let bytes = Int(b.frameLength) * Int(b.format.streamDescription.pointee.mBytesPerFrame)
        if let p = b.audioBufferList.pointee.mBuffers.mData { sha.update(bufferPointer: UnsafeRawBufferPointer(start: p, count: bytes)) }
    }

    static func check(_ source: URL, _ list: EditList, _ out: URL, _ format: AVAudioCommonFormat) throws {
        let want = try hash(source, format, list), got = try hash(out, format, nil)
        guard want.1 == list.length, got.1 == list.length else { throw SaveError("check failed: \(got.1) frames written, \(list.length) expected") }
        guard want.0 == got.0 else { throw SaveError("check failed: the written samples differ from the original") }
    }
}

// ---------------------------------------------------------------- FLAC's own blocks
enum Flac {
    struct File { let blocks: [(type: UInt8, body: Data)]; let audio: UInt64 }
    static func read(_ url: URL) throws -> File {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        guard try readBytes(h, 0, 4) == Data("fLaC".utf8) else { throw SaveError("not a plain FLAC file") }
        var at: UInt64 = 4, out: [(type: UInt8, body: Data)] = []
        while true {
            let head = try readBytes(h, at, 4)
            let n = Int(head.u(1, 3, big: true))
            out.append((head[head.startIndex] & 0x7F, n > 0 ? try readBytes(h, at + 4, n) : Data()))
            at += 4 + UInt64(n)
            if head[head.startIndex] & 0x80 != 0 { break }
        }
        guard out.first?.0 == 0, out[0].1.count >= 34 else { throw SaveError("FLAC without its stream information") }
        return File(blocks: out, audio: at)
    }
    /// CoreAudio's FLAC encoder at exactly 16 or 24 bits (AVAudioFile always makes 24)
    static func encode(_ source: URL, _ list: EditList, to out: URL, bits: Int, rate: Double, channels: Int) throws {
        let common: AVAudioCommonFormat = bits == 16 ? .pcmFormatInt16 : .pcmFormatInt32
        var target = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatFLAC, mFormatFlags: bits == 16 ? 1 : 3,
                                                 mBytesPerPacket: 0, mFramesPerPacket: 0, mBytesPerFrame: 0,
                                                 mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        _ = AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &target)
        var ref: ExtAudioFileRef?
        let made = ExtAudioFileCreateWithURL(out as CFURL, kAudioFileFLACType, &target, nil, AudioFileFlags.eraseFile.rawValue, &ref)
        guard made == noErr, let file = ref else { throw SaveError("the FLAC encoder would not start (\(made))") }
        var closed = false
        defer { if !closed { ExtAudioFileDispose(file) } }
        guard let format = AVAudioFormat(commonFormat: common, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: true)
        else { throw SaveError("FLAC: \(channels) channels") }
        var client = format.streamDescription.pointee
        let set = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, size, &client)
        guard set == noErr else { throw SaveError("the FLAC encoder refused the samples (\(set))") }
        try Decoded.stream(source, common, list) { b in
            let st = ExtAudioFileWrite(file, b.frameLength, b.audioBufferList)
            guard st == noErr else { throw SaveError("writing FLAC failed (\(st))") }
        }
        closed = true
        let end = ExtAudioFileDispose(file)
        guard end == noErr else { throw SaveError("closing FLAC failed (\(end))") }
    }

    static func bits(_ f: File) -> Int {
        let s = f.blocks[0].body, i = s.startIndex
        return Int(((s[i + 12] & 1) << 4) | (s[i + 13] >> 4)) + 1
    }
    /// the encoder's stream with the original's tags, pictures and application blocks (seek tables of cut audio and cue
    /// sheets of the original are not carried: their positions would be wrong)
    static func splice(encoded: URL, original: URL, to out: URL) throws {
        let new = try read(encoded), old = try read(original)
        let carried = old.blocks.filter { [2, 4, 6].contains($0.type) }
        let types = Set(carried.map { $0.type })
        let blocks = new.blocks.filter { $0.type != 1 && !types.contains($0.type) } + carried
        var d = Data("fLaC".utf8)
        for (i, b) in blocks.enumerated() {
            d.append(b.type | (i == blocks.count - 1 ? 0x80 : 0)); d.add(UInt64(b.body.count), 3, big: true); d.append(b.body)
        }
        guard FileManager.default.createFile(atPath: out.path, contents: d) else { throw SaveError("the folder cannot be written") }
        let r = try FileHandle(forReadingFrom: encoded), w = try FileHandle(forWritingTo: out)
        defer { try? r.close(); try? w.close() }
        try w.seekToEnd(); try r.seek(toOffset: new.audio)
        while true {
            let more: Bool = try autoreleasepool {
                guard let c = try r.read(upToCount: 1 << 20), !c.isEmpty else { return false }
                try w.write(contentsOf: c); return true
            }
            if !more { break }
        }
        try w.synchronize()
    }
}

// ---------------------------------------------------------------- the save
enum Saver {
    /// what SAVE may do with this file
    static func kind(_ url: URL, _ file: AVAudioFile, converted: Bool) -> SaveKind {
        if converted { return .exportOnly("this file is read through ffmpeg: it is never overwritten, SAVE AS WAV writes the sound") }
        let ext = url.pathExtension.lowercased()
        let head = (try? FileHandle(forReadingFrom: url)).flatMap { h -> Data? in defer { try? h.close() }; return try? h.read(upToCount: 12) } ?? Data()
        let magic = String(decoding: head.prefix(4), as: UTF8.self)
        if ["RIFF", "RF64", "BW64", "FORM", "caff"].contains(magic) {
            if let p = try? PCMFile.read(url), p.frames == file.length { return .pcm(p.container) }
            return .exportOnly("this \(ext.uppercased()) is not plain PCM: it is not overwritten, SAVE AS WAV writes the decoded sound")
        }
        if magic == "fLaC", let f = try? Flac.read(url), [16, 24].contains(Flac.bits(f)) { return .flac(Flac.bits(f)) }
        if ext == "m4a" && file.asbd.mFormatID == kAudioFormatAppleLossless {
            let a = AVURLAsset(url: url)
            let flags = file.asbd.mFormatFlags
            if a.tracks(withMediaType: .audio).count == 1, a.tracks(withMediaType: .video).isEmpty, flags == 1 || flags == 3 {
                return .alac(flags == 1 ? 16 : 24)
            }
        }
        if ["mp3", "aac", "m4a", "m4b", "mp4", "ac3", "amr"].contains(ext) {
            return .exportOnly("\(ext.uppercased()) cannot be cut sample-exactly without re-encoding: it is not overwritten, SAVE AS WAV keeps what you hear")
        }
        return .exportOnly("this format is not overwritten: SAVE AS WAV writes the decoded sound")
    }

    static func same(_ a: URL, _ b: URL) -> Bool {
        if a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path { return true }
        let x = (try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
        let y = (try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
        if let x = x, let y = y { return x.isEqual(y) }
        return false
    }

    /// tags of his own (title, artist, cover...), not the encoder's own notes
    static func hasTags(_ url: URL) -> Bool {
        AVURLAsset(url: url).metadata.contains { item in
            let id = item.identifier?.rawValue ?? ""
            return !(item.commonKey == .commonKeySoftware || id.hasSuffix("too") || id.contains("iTunSMPB") || id.contains("Encoding"))
        }
    }

    static func toTrash(_ u: URL) throws { try FileManager.default.trashItem(at: u, resultingItemURL: nil) }

    /// writes the cut sound to `dest` (the source itself = overwrite). `keep` takes the copy of the file being replaced.
    static func save(_ s: SaveSource, _ list: EditList, to chosen: URL, keep: (URL) throws -> Void = Saver.toTrash) throws {
        let fm = FileManager.default
        guard list.length > 0 else { throw SaveError("nothing would be left to save") }
        guard fm.fileExists(atPath: s.url.path), s.stamp != nil, FileStamp(s.url) == s.stamp else {
            throw SaveError("the file changed on disk since it was opened: nothing was written")
        }
        let overwrite = same(chosen, s.url)
        let dest = chosen.resolvingSymlinksInPath()
        let ext = dest.pathExtension.lowercased()
        if overwrite && !s.kind.inPlace { throw SaveError(s.kind.promise) }
        let native = overwrite || s.kind.extensions.contains(ext)
        if !native && !["wav", "wave"].contains(ext) { throw SaveError("choose .wav\(s.kind.extensions.first.map { " or ." + $0 } ?? "")") }
        let folder = dest.deletingLastPathComponent()
        if fm.fileExists(atPath: dest.path) {
            let a = try fm.attributesOfItem(atPath: dest.path)
            if (a[.immutable] as? Bool) == true || !fm.isWritableFile(atPath: dest.path) { throw SaveError("the file is locked or read only") }
        }
        // room for the new file (and for the copy of the old one where the disk cannot clone)
        let depth = Decoded.depth(s.readURL, s.kind)
        let channels = Int((try AVAudioFile(forReading: s.readURL)).processingFormat.channelCount)
        var need = list.length * Int64(channels * Swift.max(depth.0, 16) / 8) + 20_000_000
        let v = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeSupportsFileCloningKey])
        if v?.volumeSupportsFileCloning != true { need += Int64(FileStamp(dest)?.size ?? 0) }
        if let free = v?.volumeAvailableCapacity, Int64(free) < need { throw SaveError("not enough free space on this disk") }

        let id = UUID().uuidString.prefix(8)
        let temp = folder.appendingPathComponent(".soundplayer-\(id).\(ext)")
        let extra = folder.appendingPathComponent(".soundplayer-\(id)-x.\(ext)")
        let keeping = folder.appendingPathComponent(".soundplayer-keep-\(id)")
        defer { try? fm.removeItem(at: temp); try? fm.removeItem(at: extra); try? fm.removeItem(at: keeping) }

        switch native ? s.kind : .exportOnly("") {
        case .pcm:
            let p = try PCMFile.read(s.readURL)
            try PCMFile.write(s.readURL, p, list, to: temp)
            let q = try PCMFile.read(temp)
            let length = try AVAudioFile(forReading: temp).length
            guard q.frames == list.length, length == list.length, q.bytesPerFrame == p.bytesPerFrame,
                  try PCMFile.hash(temp, q, [0..<q.frames]) == PCMFile.hash(s.readURL, p, list.segments)
            else { throw SaveError("check failed: the written samples differ from the original") }
        case .flac(let bits):
            let f = try AVAudioFile(forReading: s.readURL)
            try Flac.encode(s.readURL, list, to: extra, bits: bits, rate: f.fileFormat.sampleRate, channels: channels)
            try Flac.splice(encoded: extra, original: s.readURL, to: temp)
            guard Flac.bits(try Flac.read(temp)) == bits else { throw SaveError("check failed: the bit depth changed") }
            try Decoded.check(s.readURL, list, temp, .pcmFormatInt32)
        case .alac(let bits):
            let f = try AVAudioFile(forReading: s.readURL)
            let tags = hasTags(s.readURL)
            if tags && Loader.ffmpeg == nil { throw SaveError("its tags can only be kept with ffmpeg, which is not on this Mac: SAVE AS WAV") }
            let encoded = Loader.ffmpeg == nil ? temp : extra
            try Decoded.encode(s.readURL, list, to: encoded, settings: [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: f.fileFormat.sampleRate,
                AVNumberOfChannelsKey: channels, AVEncoderBitDepthHintKey: bits], format: .pcmFormatInt32)
            if let ff = Loader.ffmpeg {
                // the audio as just encoded, the tags and the cover from the original; nothing is encoded again
                guard Loader.run(ff, ["-v", "error", "-nostdin", "-y", "-i", "file:" + extra.path, "-i", "file:" + s.readURL.path,
                                      "-map", "0:a:0", "-map", "1:v?", "-c", "copy", "-map_metadata", "1", "-map_chapters", "-1",
                                      "-disposition:v", "attached_pic", "-f", "ipod", "file:" + temp.path]) else { throw SaveError("the tags could not be carried over") }
            }
            try Decoded.check(s.readURL, list, temp, .pcmFormatInt32)        // lossless: against a second, separate reading
        case .exportOnly:
            let f = try AVAudioFile(forReading: s.readURL)
            guard need < 4_200_000_000 else { throw SaveError("too large for a WAV file") }
            try Decoded.encode(s.readURL, list, to: temp, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: f.processingFormat.sampleRate,
                AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: depth.0, AVLinearPCMIsFloatKey: depth.1,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false], format: Decoded.common(depth))
        }
        guard FileStamp(s.url) == s.stamp else { throw SaveError("the file changed on disk while saving: nothing was written") }
        try replace(dest, with: temp, keeping: keeping, keep: keep)
    }

    /// the file at `dest` is always a whole file: first a copy of the old one is put away, then one atomic rename
    static func replace(_ dest: URL, with temp: URL, keeping: URL, keep: (URL) throws -> Void) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            try fm.createDirectory(at: keeping, withIntermediateDirectories: false)
            let copy = keeping.appendingPathComponent(dest.lastPathComponent)
            try fm.copyItem(at: dest, to: copy)
            guard FileStamp(copy)?.size == FileStamp(dest)?.size else { throw SaveError("the old version could not be copied: nothing was replaced") }
            do { try keep(copy) } catch { throw SaveError("the old version could not be put in the Trash: nothing was replaced (\(error.localizedDescription))") }
            // the new file takes the old one's permissions, Finder tags and creation date
            let old = try fm.attributesOfItem(atPath: dest.path)
            _ = copyfile(dest.path, temp.path, nil, copyfile_flags_t(COPYFILE_METADATA))
            var a: [FileAttributeKey: Any] = [.modificationDate: Date()]
            if let c = old[.creationDate] { a[.creationDate] = c }
            try? fm.setAttributes(a, ofItemAtPath: temp.path)
        }
        guard rename(temp.path, dest.path) == 0 else { throw SaveError("the new file could not be put in place (\(String(cString: strerror(errno))))") }
    }
}
