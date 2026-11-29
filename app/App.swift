// Sound Player (Mantra): open a sound file, see its waveform, play it, cut parts out without losing quality.
// A file is changed only by SAVE (Saver.swift).
// The window is Sound Recorder's: a dark ground, rounded panels, its slider, its meter, its waveform
// (Shared.swift, Waveform.swift).
import SwiftUI
import AppKit
import UniformTypeIdentifiers

let VERSION = 9
let APP_NAME = "Sound Player (Mantra)"
let RELEASES = URL(string: "https://github.com/markoboskoauroville/SOUND_PLAYER/releases/latest")!

@MainActor func openPanel(_ p: Player) {
    let o = NSOpenPanel()
    o.allowsMultipleSelection = false
    o.canChooseDirectories = false
    o.allowedContentTypes = [UTType.audio, .movie] + Loader.all.compactMap { UTType(filenameExtension: $0) }
    o.message = "Choose a sound file"
    if let s = p.source { o.directoryURL = s.deletingLastPathComponent() }
    if o.runModal() == .OK, let u = o.url { p.open(u) }
}

struct Root: View {
    @ObservedObject var p: Player
    @State private var dropping = false
    var body: some View {
        VStack(spacing: 12) {
            TopRow()
            FileRow(p: p)
            WavePanel(p: p, zoom: p.zoom)
            TransportRow(p: p)
            OutputRow(p: p)
            Footer()
        }
        .padding(.horizontal, 16).padding(.bottom, 12)
        .frame(minWidth: 640, idealWidth: 820, maxWidth: .infinity, minHeight: 580, idealHeight: 620, maxHeight: .infinity)
        .background(Ink.ground)
        // after the frame: the whole window is the page, the top row sits in the hidden title bar beside the traffic lights
        .ignoresSafeArea(.container, edges: .top)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.green, lineWidth: dropping ? 3 : 0).padding(2))
        .environment(\.colorScheme, .dark)
        .focusEffectDisabled()
        .onChange(of: p.dirty) { for w in NSApp.windows where w.title == APP_NAME { w.isDocumentEdited = p.dirty } }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { items in
            guard let i = items.first(where: { $0.canLoadObject(ofClass: URL.self) }) else { return false }
            _ = i.loadObject(ofClass: URL.self) { u, _ in if let u = u { DispatchQueue.main.async { p.open(u) } } }
            return true
        }
    }
}

@MainActor func savePanel(_ s: SaveSource) -> URL? {
    let o = NSSavePanel()
    let own = s.kind.extensions
    o.allowedContentTypes = ([own.first, "wav"].compactMap { $0 }).compactMap { UTType(filenameExtension: $0) }
    o.directoryURL = s.url.deletingLastPathComponent()
    let ext = own.contains(s.url.pathExtension.lowercased()) ? s.url.pathExtension : own.first ?? "wav"
    o.nameFieldStringValue = s.url.deletingPathExtension().lastPathComponent + " (cut)." + ext
    o.isExtensionHidden = false
    o.canSelectHiddenExtension = false
    o.message = s.kind.inPlace ? "Save the cut sound as a new file (lossless)" : s.kind.promise
    return o.runModal() == .OK ? o.url : nil
}

@MainActor func unsavedQuestion(_ p: Player) -> Unsaved {
    let a = NSAlert()
    let inPlace = p.saveSource?.kind.inPlace ?? false
    a.messageText = "Save the cuts in \(p.source?.lastPathComponent ?? "this file")?"
    a.informativeText = inPlace ? "Save writes over the file; the previous version goes to the Trash." : (p.saveSource?.kind.promise ?? "")
    a.addButton(withTitle: inPlace ? "Save" : "Save As…")
    a.addButton(withTitle: "Cancel")
    a.addButton(withTitle: "Don't Save")
    switch a.runModal() {
    case .alertFirstButtonReturn: return .save
    case .alertThirdButtonReturn: return .discard
    default: return .cancel
    }
}

/// the name once, TOP, and the X that quits (MANTRA_MANIFEST one-title-only.md, no-on-off-button.md)
struct TopRow: View {
    @AppStorage("onTop") private var onTop = false
    var body: some View {
        ZStack {
            (Text("Sound Player").fontWeight(.bold) + Text(" (Mantra)").fontWeight(.regular))
                .font(.system(size: 15)).foregroundStyle(Ink.text)
            HStack(spacing: 10) {
                Spacer()
                Text("TOP").foregroundStyle(onTop ? Ink.green : Ink.grey)
                    .contentShape(Rectangle()).onTapGesture { onTop.toggle(); TopRow.float(onTop) }
                    .axButton("Top", id: "top", value: onTop ? "on" : "off") { onTop.toggle(); TopRow.float(onTop) }
                    .help("Always on top: green, the window stays above every other window")
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.grey)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
                    .onTapGesture { NSApp.terminate(nil) }
                    .axButton("Quit", id: "close") { DispatchQueue.main.async { NSApp.terminate(nil) } }
                    .help("Quit Sound Player (Mantra)")
            }
            .font(.system(size: 12, weight: .bold, design: .monospaced))
        }
        .frame(height: 30)
        .onAppear { DispatchQueue.main.async { TopRow.float(onTop) } }
    }
    static func float(_ on: Bool) {
        for w in NSApp.windows where w.title == APP_NAME { w.level = on ? .floating : .normal }
    }
}

/// a word that is a button: its own place always, grey when it cannot act, orange under the mouse
struct WordKey: View {
    let word: String, id: String
    var enabled = true
    var on = false
    var large = false
    let help: String
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Text(word).font(.system(size: large ? 17 : 11, weight: .bold, design: .monospaced))
            .foregroundStyle(!enabled ? Ink.grey.opacity(0.5) : over ? Ink.amber : on ? Ink.green : Ink.text)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, large ? 13 : 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(Ink.tile.opacity(enabled ? 1 : 0.4)))
            .contentShape(Rectangle())
            .onHover { over = $0 }
            .onTapGesture { if enabled { action() } }
            .axButton(word.capitalized, id: id, value: enabled ? (on ? "on" : "") : "unavailable") { if enabled { action() } }
            .help(help)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .background(RoundedRectangle(cornerRadius: 12).fill(Ink.panel))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Ink.line, lineWidth: 1))
    }
}

struct FileRow: View {
    @ObservedObject var p: Player
    var body: some View {
        Card {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.source?.lastPathComponent ?? "No file open").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(p.loaded ? Ink.text : Ink.dim)
                        .lineLimit(1).truncationMode(.middle).help(p.source?.path ?? "")
                        .accessibilityIdentifier("name")
                    Text(p.error ?? (p.busy ? "opening…" : p.note ?? (p.loaded ? p.info : "wav · aiff · mp3 · m4a · flac · caf · mkv")))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(p.error != nil ? Ink.amber : p.note != nil ? Ink.green : Ink.dim)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("info")
                    if p.dirty {
                        Text("unsaved: \(timeExact(Double(p.edits.sourceLength - p.length) / p.rate)) removed · \(p.saveSource?.kind.promise ?? "")")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.amber)
                            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("unsaved")
                    }
                }
                Spacer(minLength: 8)
                if p.dirty {
                    // SAVE appears with the first cut and goes when nothing is unsaved
                    if p.saveSource?.kind.inPlace == true {
                        WordKey(word: "SAVE", id: "save", enabled: !p.saving, on: true, help: "Write over the file (⌘S); the previous version goes to the Trash") { p.save() }
                        WordKey(word: "SAVE AS", id: "save-as", enabled: !p.saving, help: "Save as a new file (⇧⌘S)") { p.saveAs() }
                    } else {
                        WordKey(word: "SAVE AS WAV", id: "save-as", enabled: !p.saving, on: true, help: p.saveSource?.kind.promise ?? "") { p.saveAs() }
                    }
                } else {
                    Text(p.folderText).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.dim).fixedSize()
                        .help("This file's place among the sound files of its folder")
                }
                WordKey(word: "OPEN", id: "open", help: "Open a sound file (⌘O), or drop one on the window") { openPanel(p) }
                Menu {
                    if p.recent.isEmpty { Text("Nothing yet") }
                    ForEach(p.recent, id: \.self) { path in
                        Button((path as NSString).lastPathComponent) { p.open(URL(fileURLWithPath: path)) }
                    }
                } label: { Text("Recent") }
                .frame(width: 90).accessibilityIdentifier("recent")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

struct WavePanel: View {
    @ObservedObject var p: Player
    @ObservedObject var zoom: Zoom
    var body: some View {
        Card {
            VStack(spacing: 8) {
                ZStack {
                    WaveView(player: p, peaks: p.peaks, head: p.head, zoom: zoom)
                    if !p.loaded {
                        VStack(spacing: 10) {
                            Text("Open a sound file").font(.system(size: 18, weight: .bold)).foregroundStyle(Ink.ground)
                                .padding(.horizontal, 22).padding(.vertical, 12)
                                .background(Capsule().fill(Ink.green))
                                .contentShape(Capsule())
                                .onTapGesture { openPanel(p) }
                                .axButton("Open a sound file", id: "open-big") { openPanel(p) }
                            Text("or drop it on this window").font(.system(size: 12)).foregroundStyle(Ink.dim)
                        }
                    }
                }
                .frame(minHeight: 130, maxHeight: .infinity)
                ScrollStrip(zoom: zoom, head: p.head)
                HStack(spacing: 8) {
                    WordKey(word: "DELETE", id: "delete", enabled: p.canDelete, help: "Cut the selection out (Delete or Backspace)") { p.delete() }
                    WordKey(word: "UNDO", id: "undo", enabled: !p.undos.isEmpty && !p.saving, help: "Undo (⌘Z)") { p.undo() }
                    WordKey(word: "REDO", id: "redo", enabled: !p.redos.isEmpty && !p.saving, help: "Redo (⇧⌘Z)") { p.redo() }
                    WordKey(word: "ZERO", id: "zero", enabled: p.loaded, on: p.snap,
                            help: "Green: the edges of a cut move inward, at most 10 ms and never outside the selection, to a zero crossing, so the join does not click. No sample is changed.") { p.toggleSnap() }
                    Spacer(minLength: 8)
                    Text(zoom.factor > 1.05 ? (zoom.factor < 100 ? String(format: "%.1f×", zoom.factor) : String(format: "%.0f×", zoom.factor)) : "")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.text).fixedSize()
                    WordKey(word: "−", id: "zoom-out", enabled: p.loaded && zoom.factor > 1.001, large: true, help: "Zoom out (−, scroll, pinch)") { zoom.step(0.5, playhead: p.head.frame) }
                    WordKey(word: "+", id: "zoom-in", enabled: p.loaded && zoom.length > zoom.minimum + 0.5, large: true, help: "Zoom in round the pointer or the playhead (+, scroll, pinch)") { zoom.step(2, playhead: p.head.frame) }
                    WordKey(word: "FIT", id: "zoom-fit", enabled: p.loaded && zoom.factor > 1.001, help: "The whole file (0)") { zoom.fit() }
                }
                Text(hint).font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.dim)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
        }
    }
    var hint: String {
        if let sel = p.selection {
            let a = Double(sel.lowerBound) / p.rate, b = Double(sel.upperBound) / p.rate
            return "selected \(timeExact(a)) to \(timeExact(b)) (\(String(format: "%.3f", b - a)) s) · Delete cuts it · L loops it · Esc clears"
        }
        return "drag: select · click: move the playhead · ruler: scrub · scroll or pinch: zoom · sideways: move"
    }
}

/// a round key with a symbol; `on` is green
struct RoundKey: View {
    let symbol: String, label: String, id: String
    var enabled = true
    var on = false
    let help: String
    let action: () -> Void
    @State private var over = false
    var body: some View {
        ZStack {
            Circle().fill(on ? Ink.green : Ink.tile)
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(on ? Ink.ground : over && enabled ? Ink.amber : Ink.text)
        }
        .frame(width: 40, height: 40).contentShape(Circle())
        .opacity(enabled ? 1 : 0.35)
        .onHover { over = $0 }
        .onTapGesture { if enabled { action() } }
        .axButton(label, id: id, value: enabled ? (on ? "on" : "") : "unavailable") { if enabled { action() } }
        .help(help)
    }
}

/// the play triangle with its area centre on the circle's centre (align skill)
struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width * 0.34, h = r.height * 0.40
        var p = Path()
        p.move(to: CGPoint(x: r.midX - w / 3, y: r.midY - h / 2))
        p.addLine(to: CGPoint(x: r.midX + w * 2 / 3, y: r.midY))
        p.addLine(to: CGPoint(x: r.midX - w / 3, y: r.midY + h / 2))
        p.closeSubpath()
        return p
    }
}

struct PlayKey: View {
    @ObservedObject var p: Player
    var body: some View {
        ZStack {
            Circle().fill(p.loaded ? Ink.green : Ink.dark)
            if p.playing {
                HStack(spacing: 6) { ForEach(0..<2) { _ in RoundedRectangle(cornerRadius: 1.5).fill(Ink.ground).frame(width: 6, height: 20) } }
            } else {
                Triangle().fill(Ink.ground)
            }
        }
        .frame(width: 56, height: 56).contentShape(Circle())
        .onTapGesture { p.toggle() }
        .axButton("Play", id: "play", value: p.playing ? "playing" : "paused") { p.toggle() }
        .help("Play / pause (Space)")
    }
}

struct Times: View {
    @ObservedObject var p: Player
    @ObservedObject var head: Head
    let remaining: Bool
    var body: some View {
        VStack(alignment: remaining ? .trailing : .leading, spacing: 2) {
            Text((remaining ? "−" : "") + timeText(remaining ? p.seconds - head.frame / p.rate : head.frame / p.rate))
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .foregroundStyle(p.loaded ? Ink.text : Ink.dim)
                .accessibilityIdentifier(remaining ? "remaining" : "elapsed")
            Text(remaining ? "of \(timeText(p.seconds))" : "elapsed").font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.dim)
        }
        .lineLimit(1)
        .frame(width: 130, alignment: remaining ? .trailing : .leading)
    }
}

struct TransportRow: View {
    @ObservedObject var p: Player
    var body: some View {
        HStack(spacing: 0) {
            Times(p: p, head: p.head, remaining: false)
            Spacer(minLength: 4)
            HStack(spacing: 10) {
                RoundKey(symbol: "stop.fill", label: "Stop", id: "stop", enabled: p.loaded, help: "Stop: back to the start (Return)") { p.stop() }
                RoundKey(symbol: "backward.end.fill", label: "Previous file", id: "previous", enabled: p.hasPrevious, help: "Previous file in the folder (↑)") { p.step(-1) }
                RoundKey(symbol: "gobackward.5", label: "Back", id: "back", enabled: p.loaded, help: "Back 5 s (←), with ⇧ 1 s") { p.skip(-5) }
                PlayKey(p: p)
                RoundKey(symbol: "goforward.5", label: "Forward", id: "forward", enabled: p.loaded, help: "Forward 5 s (→), with ⇧ 1 s") { p.skip(5) }
                RoundKey(symbol: "forward.end.fill", label: "Next file", id: "next", enabled: p.hasNext, help: "Next file in the folder (↓)") { p.step(1) }
                RoundKey(symbol: "repeat", label: "Loop", id: "loop", enabled: p.loaded, on: p.loop,
                         help: "Loop (L): the selection when there is one, else the whole file") { p.setLoop(!p.loop) }
            }
            Spacer(minLength: 4)
            Times(p: p, head: p.head, remaining: true)
        }
        .padding(.horizontal, 4)
    }
}

struct Level: View {
    @ObservedObject var head: Head
    let mono: Bool
    var body: some View { MeterView(m: head.meter, mono: mono) }
}

struct OutputRow: View {
    @ObservedObject var p: Player
    var body: some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: "speaker.wave.2.fill").font(.system(size: 13)).foregroundStyle(Ink.text)
                    .frame(width: 28, height: 28).background(RoundedRectangle(cornerRadius: 7).fill(Ink.tile))
                VStack(spacing: 6) {
                    VolumeSlider(label: "Volume", value: (p.volumeDB - Player.sliderLow) / -Player.sliderLow,
                                 set: { p.setVolume(Player.sliderLow - min(max($0, 0), 1) * Player.sliderLow) }).frame(height: 16)
                        .help("The player's own volume; the Mac's volume keys move the output as always")
                    Level(head: p.head, mono: p.channels == 1).frame(height: 11)
                }
                .frame(minWidth: 120)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(p.volumeText).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.text)
                    Text(p.output).font(.system(size: 10)).foregroundStyle(Ink.dim).lineLimit(1).truncationMode(.tail)
                        .help("The Mac's default output: the player follows it")
                }
                .frame(width: 140, alignment: .trailing)
                Text("Speed").font(.system(size: 12)).foregroundStyle(Ink.dim)
                Picker("", selection: Binding(get: { p.speed }, set: { p.setSpeed($0) })) {
                    ForEach(Player.speeds, id: \.self) { s in Text(String(format: "%g×", Double((s * 100).rounded()) / 100)).tag(s) }
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 80)
                .accessibilityLabel("Speed").accessibilityIdentifier("speed")
                .help("Playback speed, the pitch kept ([ and ])")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

struct Footer: View {
    var body: some View {
        HStack(spacing: 12) {
            Text("v\(VERSION)").font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.dim)
                .onTapGesture { NSWorkspace.shared.open(RELEASES) }
                .axButton("Version \(VERSION)", id: "version") { NSWorkspace.shared.open(RELEASES) }
            Spacer()
            Text("Space play · ⌫ delete · ⌘Z undo · ⌘S save · +− zoom · L loop").font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.dim)
        }
    }
}

// ---------------------------------------------------------------- the app
@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation, NSWindowDelegate {
    lazy var player: Player = {
        Loader.clean()
        let p = Player()
        p.askUnsaved = { [unowned p] in MainActor.assumeIsolated { unsavedQuestion(p) } }
        p.chooseDestination = { s in MainActor.assumeIsolated { savePanel(s) } }
        return p
    }()
    private var window: NSWindow!
    private var keys: Any?
    private let recentMenu = NSMenu(title: "Open Recent")

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        buildMenu()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = APP_NAME
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.fullScreenPrimary]
        let host = NSHostingView(rootView: Root(p: player))
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = NSSize(width: 640, height: 580)
        oneTitle()
        window.center()
        window.setFrameAutosaveName("main")
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        DispatchQueue.main.async { self.oneTitle() }
        NSApp.activate()
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e) ?? e }
        if CommandLine.arguments.count == 1 { Updater.checkAtStart() }
    }

    private func oneTitle() { window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true }
    func windowDidBecomeKey(_ n: Notification) { oneTitle() }
    func windowDidResignKey(_ n: Notification) { oneTitle() }
    func windowDidResize(_ n: Notification) { oneTitle() }
    func windowDidEnterFullScreen(_ n: Notification) { oneTitle() }
    func windowDidExitFullScreen(_ n: Notification) { oneTitle() }

    /// Finder's double click, "Open With", a file dropped on the icon: it opens and waits for play
    func application(_ a: NSApplication, open urls: [URL]) {
        guard let u = urls.first(where: { $0.isFileURL }) else { return }
        player.open(u)
        window?.makeKeyAndOrderFront(nil)
    }

    private func key(_ e: NSEvent) -> NSEvent? {
        guard e.window === window, !player.saving, e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return e }
        let shift = e.modifierFlags.contains(.shift)
        switch e.keyCode {
        case 49: if !e.isARepeat { player.toggle() }
        case 36, 76: player.stop()
        case 53: if player.selection == nil { return e }; player.clearSelection()
        case 51, 117: player.delete()
        case 123: player.skip(shift ? -1 : -5)
        case 124: player.skip(shift ? 1 : 5)
        case 126: player.step(-1)
        case 125: player.step(1)
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "l": player.setLoop(!player.loop)
            case "i": player.markIn()
            case "o": player.markOut()
            case "s": player.stop()
            case "+", "=": player.zoom.step(2, playhead: player.head.frame)
            case "-", "_": player.zoom.step(0.5, playhead: player.head.frame)
            case "0": player.zoom.fit()
            case "[": player.stepSpeed(-1)
            case "]": player.stepSpeed(1)
            default: return e
            }
        }
        return nil
    }

    private func buildMenu() {
        let main = NSMenu()
        func sub(_ title: String) -> NSMenu {
            let i = NSMenuItem(); let m = NSMenu(title: title); i.submenu = m; main.addItem(i); return m
        }
        let app = sub(APP_NAME)
        app.addItem(withTitle: "Hide \(APP_NAME)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(APP_NAME)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = sub("File")
        file.addItem(withTitle: "Open…", action: #selector(openFile), keyEquivalent: "o").target = self
        let r = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: ""); r.submenu = recentMenu; recentMenu.delegate = self; file.addItem(r)
        file.addItem(.separator())
        file.addItem(withTitle: "Save", action: #selector(saveFile), keyEquivalent: "s").target = self
        file.addItem(withTitle: "Save As…", action: #selector(saveFileAs), keyEquivalent: "S").target = self
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = sub("Edit")
        edit.addItem(withTitle: "Undo", action: #selector(undoCut), keyEquivalent: "z").target = self
        edit.addItem(withTitle: "Redo", action: #selector(redoCut), keyEquivalent: "Z").target = self
        edit.addItem(.separator())
        edit.addItem(withTitle: "Delete Selection", action: #selector(deleteSelection), keyEquivalent: "").target = self
        edit.addItem(withTitle: "Select All", action: #selector(selectEverything), keyEquivalent: "a").target = self
        let win = sub("Window")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.mainMenu = main
        NSApp.windowsMenu = win
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for path in player.recent {
            let i = menu.addItem(withTitle: (path as NSString).lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = path
        }
        if player.recent.isEmpty { menu.addItem(withTitle: "Nothing yet", action: nil, keyEquivalent: "") }
    }
    @objc private func openFile() { openPanel(player) }
    @objc private func openRecent(_ i: NSMenuItem) { if let p = i.representedObject as? String { player.open(URL(fileURLWithPath: p)) } }

    @objc private func saveFile() { player.save() }
    @objc private func saveFileAs() { player.saveAs() }
    @objc private func undoCut() { player.undo() }
    @objc private func redoCut() { player.redo() }
    @objc private func deleteSelection() { player.delete() }
    @objc private func selectEverything() { player.selectAll() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(saveFile): return player.dirty && !player.saving
        case #selector(saveFileAs): return player.loaded && !player.saving
        case #selector(undoCut): return !player.undos.isEmpty && !player.saving
        case #selector(redoCut): return !player.redos.isEmpty && !player.saving
        case #selector(deleteSelection): return player.canDelete
        case #selector(selectEverything): return player.loaded
        default: return true
        }
    }

    // closing the window, ✕ and Quit all go one way, and unsaved cuts are asked about first
    func windowShouldClose(_ w: NSWindow) -> Bool { NSApp.terminate(nil); return false }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        if player.saving { NSSound.beep(); return .terminateCancel }
        guard player.dirty else { return .terminateNow }
        var answered = false
        var now = true
        player.guardUnsaved {
            // after Don't Save this runs at once; after Save it runs when the file is written
            if now { answered = true } else { NSApp.terminate(nil) }
        }
        now = false
        return answered ? .terminateNow : .terminateCancel
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) { player.pause(); Loader.clean() }
}

// ---------------------------------------------------------------- the ways in
@main
@MainActor
enum Main {
    static func main() {
        let a = CommandLine.arguments
        if a.contains("--selftest") { exit(SelfTest.run() ? 0 : 1) }
        if let i = a.firstIndex(of: "--shot"), i + 1 < a.count {
            // the window drawn off screen into a PNG, never shown, no sound: --shot <png> [width] [height] [file | empty | cut]
            let w = i + 2 < a.count ? Double(a[i + 2]) ?? 820 : 820, h = i + 3 < a.count ? Double(a[i + 3]) ?? 580 : 580
            exit(shot(a[i + 1], w, h, i + 4 < a.count ? a[i + 4] : nil) ? 0 : 1)
        }
        let app = NSApplication.shared
        let delegate = Delegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    static func shot(_ path: String, _ w: Double, _ h: Double, _ file: String?) -> Bool {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let p = Player(live: false)
        if file != "empty" {
            do {
                let named = file == "cut" || file == "zoom" ? nil : file
                let url = try named.map { URL(fileURLWithPath: $0) } ?? SelfTest.demo()
                p.take(try Loader.open(url), sync: true)
                p.pose(cut: file == "cut")
                if file == "zoom" { p.zoom.zoom(p.zoom.total / 160, at: 0.46) }
            } catch { print(error); return false }
        }
        let v = NSHostingView(rootView: Root(p: p))
        v.sizingOptions = []
        v.frame = NSRect(x: 0, y: 0, width: w, height: h)
        // the same kind of window as the real one (its title bar's safe area changes the layout), never ordered in
        let win = NSWindow(contentRect: v.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        win.titleVisibility = .hidden; win.titlebarAppearsTransparent = true
        win.contentView = v
        v.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }
}
