// dictate: local whisper dictation with a live preview pill. Built into ~/Applications/Dictate.app by ./build.
// `open -g Dictate.app` toggles: first launch starts, every reopen event toggles again.
import AppKit
import AVFoundation
import Carbon
import SwiftUI

let home = FileManager.default.homeDirectoryForCurrentUser.path
let dataDir = home + "/.local/share/dictate"
let modelPath = dataDir + "/ggml-large-v3-turbo.bin"
let serverBin = "/opt/homebrew/bin/whisper-server"
let port = 8178
let languages = ["auto", "en", "uk", "ru"]
let idleUnload: TimeInterval = 300
let previewSamples = 30 * 16000  // preview re-transcribes only the last 30s; the pill shows just the tail anyway
let accent = Color(red: 0.58, green: 0.50, blue: 0.72)

// MARK: text + audio helpers

extension Data {
    static func += (l: inout Data, r: String) { l.append(r.data(using: .utf8)!) }
}

func join(_ a: String, _ b: String) -> String {
    [a, b].filter { !$0.isEmpty }.joined(separator: " ")
}

// whisper emits [BLANK_AUDIO], [Music] etc. on silence
func clean(_ s: String) -> String {
    s.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

func wav(_ s: ArraySlice<Float>) -> Data {
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    let n = UInt32(s.count * 2)
    d += "RIFF"; u32(36 + n); d += "WAVEfmt "
    u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
    d += "data"; u32(n)
    for x in s { u16(UInt16(bitPattern: Int16(max(-1, min(1, x)) * 32767))) }
    return d
}

// MARK: whisper-server, started on demand and killed after idleUnload

final class Server {
    var proc: Process?
    var ready = false
    var waiters: [() -> Void] = []
    var idle: Timer?
    var onError: (String) -> Void = { _ in }

    func whenReady(_ f: @escaping () -> Void) {
        idle?.invalidate()
        if ready { return f() }
        waiters.append(f)
        if proc == nil { start() }
    }

    private func start() {
        guard FileManager.default.fileExists(atPath: modelPath) else { return fail("model missing: \(modelPath)") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: serverBin)
        p.arguments = ["-m", modelPath, "--port", "\(port)", "-l", "auto", "-nt"]
        let log = dataDir + "/server.log"
        FileManager.default.createFile(atPath: log, contents: nil)
        p.standardOutput = FileHandle(forWritingAtPath: log)
        p.standardError = p.standardOutput
        p.terminationHandler = { [weak self] dead in
            DispatchQueue.main.async {
                guard let self, self.proc === dead else { return }
                self.proc = nil; self.ready = false
                if !self.waiters.isEmpty { self.fail("whisper-server exited, see \(log)") }
            }
        }
        do { try p.run() } catch { return fail("can't start whisper-server: \(error.localizedDescription)") }
        proc = p
        poll()
    }

    private func poll() {
        URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(port)/")!) { _, resp, _ in
            DispatchQueue.main.async {
                guard self.proc != nil else { return }
                if resp == nil { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.poll() } }
                self.ready = true
                let w = self.waiters; self.waiters = []
                w.forEach { $0() }
            }
        }.resume()
    }

    private func fail(_ msg: String) { waiters = []; onError(msg) }

    func scheduleUnload() {
        idle?.invalidate()
        idle = Timer.scheduledTimer(withTimeInterval: idleUnload, repeats: false) { [weak self] _ in self?.stop() }
    }

    func stop() { let p = proc; proc = nil; ready = false; p?.terminate() }

    func transcribe(_ s: ArraySlice<Float>, lang: String, done: @escaping (String?) -> Void) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!)
        let b = "dictate-\(UUID().uuidString)"
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("multipart/form-data; boundary=\(b)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (k, v) in [("response_format", "json"), ("language", lang), ("temperature", "0")] {
            body += "--\(b)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n"
        }
        body += "--\(b)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
        body.append(wav(s))
        body += "\r\n--\(b)--\r\n"
        req.httpBody = body
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let text = (json?["text"] as? String).map(clean)
            DispatchQueue.main.async { done(text) }
        }.resume()
    }
}

// MARK: microphone → 16 kHz mono float

final class Recorder {
    private var engine = AVAudioEngine()
    private let lock = NSLock()
    private var buf: [Float] = []
    private var lvl: Float = 0

    func start() throws {
        engine = AVAudioEngine()  // fresh engine picks up a changed default input device
        let input = engine.inputNode
        let inFmt = input.outputFormat(forBus: 0)
        let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        guard let conv = AVAudioConverter(from: inFmt, to: outFmt) else { throw NSError(domain: "dictate", code: 1) }
        input.installTap(onBus: 0, bufferSize: 4096, format: inFmt) { [weak self] b, _ in
            let cap = AVAudioFrameCount(Double(b.frameLength) * 16000 / inFmt.sampleRate) + 32
            guard let self, let out = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: cap) else { return }
            var fed = false
            conv.convert(to: out, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true; status.pointee = .haveData; return b
            }
            let p = UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength))
            let rms = sqrt(p.reduce(0) { $0 + $1 * $1 } / Float(max(p.count, 1)))
            self.lock.lock(); self.buf.append(contentsOf: p); self.lvl = rms; self.lock.unlock()
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        guard engine.isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock(); lvl = 0; lock.unlock()
    }

    var samples: [Float] { lock.lock(); defer { lock.unlock() }; return buf }
    var level: Float { lock.lock(); defer { lock.unlock() }; return lvl }
    func reset() { lock.lock(); buf = []; lock.unlock() }
}

// MARK: the pill

enum Phase { case loading, listening, finishing, paused }

final class Pill: ObservableObject {
    @Published var phase = Phase.loading
    @Published var text = ""
    @Published var lang = "auto"
    @Published var level: Float = 0
    @Published var armed = false
    @Published var error: String?
}

struct PillView: View {
    @ObservedObject var m: Pill

    var status: String {
        if let e = m.error { return e }
        if m.armed { return "esc again to discard" }
        switch m.phase {
        case .loading: return "loading model · recording"
        case .listening: return "listening"
        case .finishing: return "transcribing"
        case .paused: return "⌘R talk · ⌘E edit · super+d insert"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !m.text.isEmpty {
                Text(m.text)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(m.phase == .finishing ? 0.6 : 0.95))
                    .lineLimit(2).truncationMode(.head)
                    .frame(maxWidth: 460, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                indicator.frame(width: 22, height: 14)
                Text(status).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                Spacer(minLength: 10)
                Text(m.lang.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(accent.opacity(m.lang == "auto" ? 0.25 : 0.6)))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(minWidth: 200)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(m.armed || m.error != nil ? Color(red: 0.6, green: 0.15, blue: 0.2).opacity(0.9) : Color.black.opacity(0.8)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
        .padding(10)  // room for the shadow
    }

    @ViewBuilder var indicator: some View {
        switch m.phase {
        case .loading, .finishing: ProgressView().controlSize(.small).scaleEffect(0.7)
        case .paused: Image(systemName: "pause.fill").font(.system(size: 10)).foregroundStyle(accent)
        case .listening:
            HStack(spacing: 2) {
                ForEach(0..<5) { i in
                    Capsule().fill(accent)
                        .frame(width: 3, height: 3 + 11 * CGFloat(min(1, m.level * 14)) * [0.5, 0.8, 1, 0.8, 0.5][i])
                }
            }.animation(.easeOut(duration: 0.1), value: m.level)
        }
    }
}

// MARK: global keys, grabbed only while a session is on screen

var hotkeyHandler: (UInt32) -> Void = { _ in }
let keys: [(UInt32, UInt32)] = [(UInt32(kVK_Escape), 0), (UInt32(kVK_Tab), 0),
                                 (UInt32(kVK_ANSI_E), UInt32(cmdKey)), (UInt32(kVK_ANSI_R), UInt32(cmdKey))]
enum Key: UInt32 { case esc = 1, tab, edit, resume }

// MARK: the app

final class Dictate: NSObject, NSApplicationDelegate {
    let pill = Pill()
    let server = Server()
    let rec = Recorder()
    var panel: NSPanel!
    var host: NSHostingView<PillView>!
    var refs: [EventHotKeyRef?] = []
    var active = false, editing = false, inflight = false
    var committed = "", preview = ""
    var gen = 0, armGen = 0, ticks = 0
    var target: NSRunningApplication?
    var tick: Timer?
    var activity: NSObjectProtocol?
    var sub: Any?

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        host = NSHostingView(rootView: PillView(m: pill))
        panel.contentView = host
        sub = pill.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.layout() } }
        server.onError = { [weak self] in self?.fail($0) }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, ev, _ in
            var id = EventHotKeyID()
            GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            DispatchQueue.main.async { hotkeyHandler(id.id) }
            return noErr
        }, 1, &spec, nil, nil)
        hotkeyHandler = { [weak self] in self?.key(Key(rawValue: $0)) }
        toggle()
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { toggle(); return false }
    func applicationWillTerminate(_ n: Notification) { server.stop() }

    // super+d
    func toggle() {
        guard !editing else { return }
        guard active else { return begin() }
        disarm()
        switch pill.phase {
        case .loading, .listening: finish { [weak self] in self?.insert($0) }
        case .paused: insert(committed)
        case .finishing: break
        }
    }

    func begin() {
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            DispatchQueue.main.async { ok ? self.start() : self.fail("no microphone permission") }
        }
    }

    func start() {
        target = NSWorkspace.shared.frontmostApplication
        committed = ""; preview = ""
        pill.lang = languages[0]; pill.error = nil; pill.text = ""
        active = true
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "dictating")
        tick = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.onTick() }
        grabKeys()
        listen()
    }

    // also used by ⌘R; records even while the model loads, the preview catches up once it's ready
    func listen() {
        preview = ""
        rec.reset()
        do { try rec.start() } catch { return fail("can't open the microphone") }
        pill.phase = server.ready ? .listening : .loading
        server.whenReady { [weak self] in if self?.pill.phase == .loading { self?.pill.phase = .listening } }
        render()
    }

    func onTick() {
        pill.level = rec.level
        ticks += 1
        guard ticks % 10 == 0, pill.phase == .listening, !inflight else { return }
        let s = rec.samples
        guard s.count > 8000 else { return }
        inflight = true
        let g = gen
        server.transcribe(s[max(0, s.count - previewSamples)...], lang: pill.lang) { [weak self] t in
            guard let self else { return }
            self.inflight = false
            guard g == self.gen, self.pill.phase == .listening, let t else { return }
            self.preview = t
            self.render()
        }
    }

    // stop recording and run the final pass over the whole take; edited text in `committed` is never re-transcribed
    func finish(then: @escaping (String) -> Void) {
        rec.stop()
        let s = rec.samples
        rec.reset()
        gen += 1
        let g = gen, lang = pill.lang, fallback = preview
        pill.phase = .finishing
        guard s.count > 1600 else { return then(committed) }
        server.whenReady { [weak self] in
            self?.server.transcribe(s[...], lang: lang) { t in
                guard let self, g == self.gen, self.active else { return }
                then(join(self.committed, t ?? fallback))
            }
        }
    }

    func render() { pill.text = join(committed, preview) }

    func key(_ k: Key?) {
        guard active, !editing, let k else { return }
        if k != .esc { disarm() }
        switch k {
        case .esc:
            if pill.armed { return discard() }
            pill.armed = true
            armGen += 1
            let a = armGen
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if self?.armGen == a { self?.disarm() } }
        case .tab:
            pill.lang = languages[((languages.firstIndex(of: pill.lang) ?? 0) + 1) % languages.count]
        case .edit:
            switch pill.phase {
            case .loading, .listening: finish { [weak self] in self?.committed = $0; self?.edit() }
            case .paused: edit()
            case .finishing: break
            }
        case .resume:
            if pill.phase == .paused { listen() }
        }
    }

    func disarm() { armGen += 1; pill.armed = false }

    func edit() {
        editing = true
        releaseKeys()  // nvim needs Esc and Tab
        panel.orderOut(nil)
        let file = dataDir + "/edit.md"
        try? (committed + "\n").write(toFile: file, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", "-W", "-a", "Ghostty", "--args", "--title=dictate", "--window-width=90", "--window-height=14",
                       "--window-save-state=never", "--quit-after-last-window-closed=true",
                       "-e", "/opt/homebrew/bin/nvim", file]
        p.terminationHandler = { _ in
            DispatchQueue.main.async {
                self.editing = false
                // only what was written to the file counts; :q! keeps the text as it was
                self.committed = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? self.committed)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                self.preview = ""
                self.pill.phase = .paused
                self.render()
                self.grabKeys()
                self.target?.activate()
                self.layout()
            }
        }
        do { try p.run() } catch { p.terminationHandler?(p) }
    }

    func insert(_ text: String) {
        end(saving: text)
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        let saved = (pb.pasteboardItems ?? []).map { item in
            item.types.reduce(into: [NSPasteboard.PasteboardType: Data]()) { $0[$1] = item.data(forType: $1) }
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        target?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            let src = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
                e?.flags = .maskCommand
                e?.post(tap: .cghidEventTap)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                pb.clearContents()
                pb.writeObjects(saved.map { d in
                    let i = NSPasteboardItem()
                    d.forEach { i.setData($1, forType: $0) }
                    return i
                })
            }
        }
    }

    func discard() { end(saving: pill.text) }

    func end(saving text: String) {
        if !text.isEmpty { try? text.write(toFile: dataDir + "/last.txt", atomically: true, encoding: .utf8) }
        active = false
        gen += 1
        disarm()
        tick?.invalidate()
        rec.stop()
        rec.reset()
        releaseKeys()
        panel.orderOut(nil)
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        server.scheduleUnload()
    }

    func fail(_ msg: String) {
        if active { end(saving: pill.text) }
        pill.error = msg
        layout()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, !self.active else { return }
            self.pill.error = nil
            self.panel.orderOut(nil)
        }
    }

    func layout() {
        guard active && !editing || pill.error != nil else { return }
        let size = host.fittingSize
        let f = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.minY + 14, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    func grabKeys() {
        guard refs.isEmpty else { return }
        for (i, (code, mods)) in keys.enumerated() {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(code, mods, EventHotKeyID(signature: OSType(0x4443_5431), id: UInt32(i + 1)),
                                GetApplicationEventTarget(), 0, &ref)
            refs.append(ref)
        }
    }

    func releaseKeys() { refs.forEach { if let r = $0 { UnregisterEventHotKey(r) } }; refs = [] }
}

// MARK: self-test: `Dictate.app/Contents/MacOS/Dictate --selftest` (needs the model; uses `say` for audio)

func selftest() {
    precondition(wav([0, 1, -1][...]).count == 44 + 6)
    precondition(clean(" [BLANK_AUDIO] hello   there ") == "hello there")
    precondition(join("", "a") == "a" && join("a", "") == "a" && join("a", "b") == "a b")
    let file = NSTemporaryDirectory() + "dictate-selftest.wav"
    let say = Process()
    say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    say.arguments = ["-o", file, "--data-format=LEF32@16000", "The quick brown fox jumps over the lazy dog."]
    try! say.run(); say.waitUntilExit()
    let af = try! AVAudioFile(forReading: URL(fileURLWithPath: file))
    let buf = AVAudioPCMBuffer(pcmFormat: af.processingFormat, frameCapacity: AVAudioFrameCount(af.length))!
    try! af.read(into: buf)
    precondition(af.processingFormat.sampleRate == 16000)
    let samples = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
    let server = Server()
    server.onError = { print("FAIL", $0); exit(1) }
    let t0 = Date()
    server.whenReady {
        print(String(format: "model loaded in %.1fs", Date().timeIntervalSince(t0)))
        let t1 = Date()
        server.transcribe(samples[...], lang: "auto") { text in
            print(String(format: "transcribed %.1fs of audio in %.2fs: %@", Double(samples.count) / 16000,
                         Date().timeIntervalSince(t1), text ?? "nil"))
            server.stop()
            let ok = text?.lowercased().contains("fox") == true
            print(ok ? "PASS" : "FAIL")
            exit(ok ? 0 : 1)
        }
    }
}

if CommandLine.arguments.contains("--selftest") {
    selftest()
    RunLoop.main.run()
} else {
    let app = NSApplication.shared
    let d = Dictate()
    app.delegate = d
    app.setActivationPolicy(.accessory)
    app.run()
}
