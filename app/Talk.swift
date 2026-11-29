// Talk.swift: push to talk. Space starts a take, Space again ends it; it is written down and typed into the chosen Claude
// Code session. AUTO SEND (the one switch, v22): on = Return is pressed too; off = typed only. Escape cancels (v21).
// v22 removed TALK MODE, AUTO listening, SPACE BAR MODE and the draft (Marko, 29.11.2026: "I just need one switch").
import AppKit
import Foundation

enum TalkState: Equatable {
    case ready, manual, sending, noMic(String), noTarget

    /// ONE word each (MANTRA_MANIFEST modules/talk-states.md): READY (grey) = waiting for Space; RECORDING (red) = his voice is
    /// being recorded; THINKING (violet) = being turned into text; faults NO MIC, NO SESSION.
    var word: String {
        switch self {
        case .ready: return "READY"
        case .manual: return "RECORDING"
        case .sending: return "THINKING"
        case .noMic: return "NO MIC"
        case .noTarget: return "NO SESSION"
        }
    }

    /// the small line under the big word (secondary information, never big)
    var hint: String {
        switch self {
        case .ready: return "press Space to talk"
        case .manual: return "your voice is being recorded"
        case .sending: return "turning your voice into text"
        case .noMic(let why): return why.isEmpty ? "no microphone to record with" : why
        case .noTarget: return "choose a session in step 1"
        }
    }

    /// the same state as one plain sentence (state.json `plain`, Queen's "talk mode status")
    var plain: String {
        switch self {
        case .ready: return "Talk Mode is ready: press Space in its window to record, nothing is recorded until then."
        case .manual: return "You are recording with Talk Mode; press Space to finish, Escape to cancel."
        case .sending: return "I am turning your recording into text for the session."
        case .noMic(let why): return "I have no microphone to record with" + (why.isEmpty ? "." : ": " + why + ".")
        case .noTarget: return "No Claude Code session is chosen; pick one in step 1."
        }
    }
}

final class Talk: ObservableObject {
    static let shared = Talk()

    @Published private(set) var state: TalkState = .ready
    /// the words on their way; cleared 6 s after
    @Published private(set) var heard = "" { didSet { heardChanged() } }
    private var heardTimer: Timer?
    private func heardChanged() {
        heardTimer?.invalidate()
        guard !heard.isEmpty, App.shot == nil else { return }
        heardTimer = Timer.scheduledTimer(withTimeInterval: 6.0, repeats: false) { [weak self] _ in
            self?.heard = ""; self?.saveState()
        }
    }
    @Published private(set) var note = ""
    @Published private(set) var levelDB: Float = -90
    @Published private(set) var folders: [DeviceFolder] = []
    @Published private(set) var target: Target?
    @Published private(set) var heardVia = ""
    @Published private(set) var scanning = false
    /// v20: the Mac's default input (kit system-audio): Talk Mode follows it, the MICROPHONE line in the window sets it
    @Published private(set) var device: SystemAudio.Device?
    /// v11: the language is Voice to Text's (its pill: EN, HR or AUTO), read from its /status; no selector here any more
    @Published private(set) var lang: String = "en"
    /// v22, THE switch: on = a finished take is typed into the chat and sent; off = typed only, he presses Return
    @Published var autoSend: Bool = UserDefaults.standard.object(forKey: "autoSend") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSend, forKey: "autoSend"); saveState() }
    }

    /// v5 (Marko, 15.11.2026: "how good is each engine and how fast is each engine in the engine name everywhere"): the engine of each
    /// language with its median time and stars, read from Voice to Text's /engines ("Deepgram · 1.0 s · ★★★★☆")
    @Published private(set) var earsLabel: [String: String] = [:]
    func refreshEars() {
        DispatchQueue.global().async {
            let l = Hearing.engineLabels()
            let lg = Hearing.currentLang()
            DispatchQueue.main.async {
                if !l.isEmpty { self.earsLabel = l }
                if let lg, lg != self.lang { self.lang = lg; self.saveState() }
            }
        }
    }
    func earsText(_ code: String) -> String { earsLabel[code] ?? "Voice to Text not answering" }

    /// a take is running (main); manualOn/manualBuf live on the work queue
    @Published private(set) var manual = false { didSet { armEscape() } }
    // v21: ESCAPE = CANCEL (Cancel.swift, EscapeKey.swift)
    /// true while Escape has something to stop: the CANCEL control shows and the Escape key is ours
    @Published private(set) var cancellable = false
    private var jobs: [Job] = []                                 // takes on their way (main thread)
    private var running = false
    private var manualOn = false
    private var manualBuf: [Float] = []

    private let ears = Ears()
    private let work = DispatchQueue(label: "talk.take")
    private let hearQ = DispatchQueue(label: "talk.hear")
    private let sendQ = DispatchQueue(label: "talk.send")         // takes are typed in the order they were finished
    private var tick: Timer?
    private var lastLevelPush = Date.distantPast

    private init() {
        refreshEars()
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.refreshEars() }
        RunLoop.main.add(t, forMode: .common)
    }

    // ------------------------------------------------------------ start
    func start() {
        EscapeKey.shared.onPress = { [weak self] in self?.cancelAll("escape") }
        running = true
        ears.onSamples = { [weak self] s in self?.work.async { self?.samples(s) } }
        ears.onConfigChange = { [weak self] in self?.restartEars("the audio hardware changed") }
        // v20: a change of the default input or output, made anywhere (this window, Vox, System Settings, a plug): the ears start again
        SystemAudioLive.shared.onChange { [weak self] inputChanged in self?.restartEars(inputChanged ? "the default input changed" : "the default output changed") }
        Gate.shared.startPolling()
        startEars("start")
        refreshSessions()
        let tk = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in self?.update(); self?.armEscape() }
        RunLoop.main.add(tk, forMode: .common); tick = tk         // common modes: Escape is released also while a menu is open
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.saveState() }      // v20: the live level in state.json
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refreshSessions() }
        saveState()
    }

    /// v20: the ears start again a moment after a hardware change (several notifications come together), at most once a second
    private var restartWork: DispatchWorkItem?
    private var lastStart = Date.distantPast
    func restartEars(_ why: String) {
        restartWork?.cancel()
        let wait = max(0.4, 1.0 - Date().timeIntervalSince(lastStart))
        let w = DispatchWorkItem { [weak self] in self?.startEars(why) }
        restartWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    private func startEars(_ why: String) {
        lastStart = Date()
        device = Devices.systemDefault()
        let bad = Devices.unusable(device)
        if !bad.isEmpty {
            ears.stop(); SystemAudioLive.shared.inactive()
            state = .noMic(bad); note = bad
            NSLog("[Talk] ears off (%@): %@", why, bad)
            saveState(); return
        }
        do {
            try ears.start()
            note = ""
            if case .noMic = state { state = .ready }
            NSLog("[Talk] ears on %@ (%@)", device?.name ?? "?", why)
        } catch {
            SystemAudioLive.shared.inactive()
            state = .noMic(error.localizedDescription); note = "Microphone: \(error.localizedDescription)"
            NSLog("[Talk] ears failed (%@): %@", why, error.localizedDescription)
        }
        saveState()
    }

    // ------------------------------------------------------------ audio (work queue)
    private func samples(_ s: [Float]) {
        // v20: every chunk that arrives is counted and its level shown beside MICROPHONE (also while no take runs): the
        // proof that sound really arrives; pure zeros (a loop, a dead device) read -140 dB and turn into "no sound arriving"
        var sq: Float = 0
        for x in s { sq += x * x }
        let db = 20 * log10(max(sqrt(sq / Float(max(1, s.count))), 1e-7))
        SystemAudioLive.shared.feed(db: db, frames: s.count)
        guard manualOn, !Gate.shared.closed else { return }       // not while the voice talks or Vox records
        manualBuf.append(contentsOf: s)
        let now = Date()
        if now.timeIntervalSince(lastLevelPush) > 0.1 { lastLevelPush = now; DispatchQueue.main.async { self.levelDB = db } }
    }

    // ------------------------------------------------------------ the take
    /// Space: the first press starts a take (the voice stops if it talks: he has the floor), the second ends it
    func spacePressed() { manual ? stopTake() : startManual() }

    func startManual() {
        guard !manual else { return }
        manual = true; state = .manual; note = ""
        if Gate.shared.speaking { Voice.stop() }
        work.async { self.manualBuf = []; self.manualOn = true }
        saveState()
    }

    /// the take ends: written down, then typed into the session (and sent when AUTO SEND is on, as it is now)
    func stopTake() {
        guard manual else { return }
        let submit = autoSend
        let job = Job(); jobs.append(job)          // Escape stays ours from here until the words leave
        manual = false; state = .sending; saveState()
        work.async {
            self.manualOn = false
            let s = self.manualBuf; self.manualBuf = []
            if job.cancelled { return }
            if Double(s.count) / Ears.rate < 0.3 {
                DispatchQueue.main.async { guard !job.cancelled else { return }
                    self.finish(job); self.note = "nothing was recorded"; self.state = .ready }
                return
            }
            self.transcribe(s, job, submit: submit)
        }
    }

    private func transcribe(_ s: [Float], _ job: Job, submit: Bool) {
        let language = Hearing.currentLang() ?? DispatchQueue.main.sync { self.lang }   // v11: Voice to Text's language, now
        keepTake(s, job)
        hearQ.async {
            if job.cancelled { return }
            let r = Hearing.hear(s, lang: language, job: job)
            DispatchQueue.main.async {
                guard !job.cancelled else { return }               // cancelled: the late result is ignored
                self.heardVia = r.via
                self.handle(r.text, error: r.error, job: job, submit: submit); self.refreshEars()
            }
        }
    }

    // ------------------------------------------------------------ v21: Escape = cancel
    /// what Escape would stop now (main thread)
    var pending: Pending { Pending(recording: manual, jobs: jobs.filter(\.open).count) }

    /// the Escape key is ours exactly while there is something to cancel
    private func armEscape() {
        guard running else { return }
        let now = pending.any
        EscapeKey.shared.set(now)
        if now != cancellable { cancellable = now; saveState() }
    }

    private func finish(_ job: Job) {
        jobs.removeAll { $0 === job }
        armEscape()
    }

    /// Escape, the CANCEL control, the menu, talkmode://cancel: the recording stops and is thrown away, transcriptions
    /// are stopped and their late results ignored, nothing waiting is typed or sent.
    @discardableResult
    func cancelAll(_ why: String) -> Bool {
        let p = pending
        guard p.any else { armEscape(); return false }
        manual = false
        var dropped = 0
        for j in jobs where j.cancel() { dropped += 1 }
        jobs = []
        work.async { self.manualOn = false; self.manualBuf = [] }
        if dropped > 0 { heard = "" }
        if case .noMic = state {} else { state = .ready }
        note = "cancelled"
        NSLog("[Talk] cancelled (%@): recording %d, takes %d", why, p.recording ? 1 : 0, dropped)
        armEscape(); saveState()
        clearNote("cancelled", after: 3)
        return true
    }

    private func clearNote(_ mine: String, after: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { if self.note == mine { self.note = ""; self.saveState() } }
    }

    // ------------------------------------------------------------ main thread
    private func handle(_ text: String?, error: String?, job: Job, submit: Bool) {
        guard let text else {
            finish(job); note = error ?? "no text"; if !manual { state = .ready }
            if error != nil { Voice.startIfDown() }
            return
        }
        NSLog("[Talk] heard: %@", text)
        if Phrase.isNoise(text) { finish(job); ignore(text, "known noise phrase"); return }
        send(text, job: job, submit: submit)
    }

    // v13 (Marko 15.11.2026, three Whisper hallucinations sent while he was away): dropped ones never reach the session; they show
    // for 4 s as "ignored (noise)" and are logged in ignored.log beside state.json
    private func ignore(_ text: String, _ why: String) {
        NSLog("[Talk] ignored (noise): %@ (%@)", text, why)
        if !manual { state = .ready }
        note = "ignored (noise): “\(text.prefix(60))”"
        let line = "\(ISO8601DateFormatter().string(from: Date()))\t\(why)\t\(text)\n"
        let url = Talk.stateFile.deletingLastPathComponent().appendingPathComponent("ignored.log")
        if let d = line.data(using: .utf8) {
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(d); try? h.close() } else { try? d.write(to: url) }
        }
        clearNote(note, after: 4)
    }

    private func send(_ text: String, job: Job, submit: Bool) {
        guard let t = target else { finish(job); state = .noTarget; note = "Choose the session in ①"; return }
        heard = text
        if !manual { state = .ready }
        sendQ.async {
            Voice.seen()                                   // REPLAY starts from the answer to these words
            guard job.commit() else { return }             // cancelled before the words left: nothing is typed
            DispatchQueue.main.async { self.finish(job) }  // from here Escape is the other apps' again
            let (ok, why) = Deliver.send(text, to: t, submit: submit)
            DispatchQueue.main.async {
                if !ok {
                    self.note = why + ": choose the session again"
                    self.state = .noTarget
                    self.refreshSessions()
                } else if submit {
                    self.note = ""
                } else {
                    self.note = "typed into \(t.name), not sent: press Return there"
                    self.clearNote(self.note, after: 8)
                }
                self.saveState()
            }
        }
    }

    private func update() {
        if !Gate.shared.reachable { Voice.startIfDown() }
        if manual { if state != .manual { state = .manual; saveState() }; return }
        if state == .noTarget, target != nil, note.isEmpty { state = .ready; saveState() }
    }

    // ------------------------------------------------------------ v8: the ENGINES panel (remote control of Voice to Text)
    @Published private(set) var enginesOpen = false
    @Published private(set) var engines: [EngineRow] = []
    @Published var engineSort: String = UserDefaults.standard.string(forKey: "engineSort") ?? "best" {
        didSet { UserDefaults.standard.set(engineSort, forKey: "engineSort"); engines = Hearing.sorted(engines, by: engineSort) }
    }
    @Published var engineCursor = 0
    @Published private(set) var engineNote = ""

    /// the panel's language: Voice to Text's; AUTO uses its Croatian engine, as Voice to Text itself does
    var panelLang: String { lang == "auto" ? "hr" : lang }
    func openEngines() { enginesOpen = true; engineNote = "reading Voice to Text…"; loadEngines(moveCursor: true) }
    func closeEngines() { enginesOpen = false }

    func loadEngines(moveCursor: Bool = false) {
        let l = panelLang, by = engineSort
        DispatchQueue.global().async {
            let rows = Hearing.engines(lang: l).map { Hearing.sorted($0, by: by) }
            DispatchQueue.main.async {
                guard let rows else { self.engineNote = "Voice to Text (Mantra) does not answer on 127.0.0.1:8865"; self.engines = []; return }
                self.engines = rows
                self.engineNote = ""
                if moveCursor { self.engineCursor = rows.firstIndex(where: \.selected) ?? 0 }
            }
        }
    }

    func pickEngine(_ id: String) {
        let l = panelLang
        engineNote = "switching…"
        DispatchQueue.global().async {
            let (ok, what) = Hearing.select(id, lang: l)
            DispatchQueue.main.async {
                self.engineNote = ok ? "\(l.uppercased()) now: \(what)" : what
                self.loadEngines()
                self.refreshEars()
            }
        }
    }

    func moveEngineCursor(_ d: Int) {
        guard !engines.isEmpty else { return }
        engineCursor = max(0, min(engines.count - 1, engineCursor + d))
    }

    func pickAtCursor() {
        guard engines.indices.contains(engineCursor) else { return }
        let r = engines[engineCursor]
        if r.available { pickEngine(r.id) } else { engineNote = "\(r.short) has no key on this Mac" }
    }

    /// --preview <state> (ready manual sending engines) [--auto-send on|off]: the window with examples, nothing records,
    /// nothing is sent (screenshots only; the stored switch is not touched)
    func preview(_ what: String, autoSend show: Bool?) {
        if let show { previewAutoSend = show }
        state = what == "manual" ? .manual : what == "sending" ? .sending : .ready
        manual = what == "manual"
        cancellable = what == "manual" || what == "sending"
        if what == "engines" {
            enginesOpen = true
            engines = Hearing.sorted([
                EngineRow(id: "deepgram", label: "", short: "Deepgram", stars: 4, quality: 88, secs: 0.9, available: true, selected: true,
                          credit: "trial credit · 638 h left of 639 h · 3 keys", route: "Frankfurt"),
                EngineRow(id: "parakeet", label: "", short: "Parakeet", stars: 3, quality: 69, secs: 0.4, available: true, selected: false,
                          credit: "this Mac · free", route: "this Mac"),
                EngineRow(id: "groq_turbo", label: "", short: "Groq turbo", stars: 4, quality: 86, secs: nil, available: true, selected: false,
                          credit: "free 8.0 h a day · 7.9 h left today · 8 keys", route: "Frankfurt"),
                EngineRow(id: "soniox", label: "", short: "Soniox", stars: 0, quality: nil, secs: nil, available: false, selected: false,
                          credit: "paid · $0.10 an hour", route: "Frankfurt")], by: engineSort)
            engineCursor = 0
        }
        let mac = [Target(kind: .mac, device: "MacBook Pro", key: "p1", name: "mac2_29-11_(an example)", detail: "claude-code · busy",
                          active: Date(), deliverable: true, reason: "")]
        folders = [DeviceFolder(name: "MacBook Pro", online: true, note: "", sessions: mac)]
        target = mac.first
        heardVia = "Deepgram EN · Frankfurt · 1.1 s"
        levelDB = -30
    }
    /// preview only: the switch drawn in the asked position without writing the setting
    @Published private(set) var previewAutoSend: Bool?
    var shownAutoSend: Bool { previewAutoSend ?? autoSend }
    func repeatLast() { Voice.replay() }

    // ------------------------------------------------------------ sessions and microphones
    func refreshSessions() {
        guard !scanning else { return }
        scanning = true
        DispatchQueue.global().async {
            let all = Roster.scan()
            DispatchQueue.main.async {
                self.scanning = false
                self.folders = all
                let flat = all.flatMap(\.sessions)
                let d = UserDefaults.standard
                if let cur = self.target, let same = flat.first(where: { $0.id == cur.id }) { self.target = same }
                else if let id = d.string(forKey: "targetID"), let s = flat.first(where: { $0.id == id }) { self.target = s }
                else if let n = d.string(forKey: "targetName"), let s = flat.first(where: { $0.name == n && $0.deliverable }) { self.target = s }
                else if self.target == nil || self.target?.kind == .mac { self.target = Roster.pickDefault(all) }
                if self.state == .noTarget, self.target != nil { self.state = .ready }
                self.saveState()
            }
        }
    }

    func choose(_ s: Target) {
        guard s.deliverable else { note = "\(s.device): \(s.reason)"; return }
        target = s
        UserDefaults.standard.set(s.id, forKey: "targetID")
        UserDefaults.standard.set(s.name, forKey: "targetName")
        if state == .noTarget { state = .ready }
        note = ""
        saveState()
    }


    // ------------------------------------------------------------ state for the sessions (talkmode status)
    static let stateFile: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Talk Mode (Mantra)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }()

    /// v10 (Marko, 15.11.2026: "please use archive the same we are using on my phones. It's AAC tiny files ... You never
    /// store the original WAV"): the microphone is taken at its own full quality (48 kHz, float), brought to 16 kHz mono in
    /// memory for the engines (the WAV is never written by Talk Mode), and every take is archived ONLY as AAC in MP4,
    /// mono, 32 kbit/s, as TTT's archive (MaEncoder.kt): takes/<time>.m4a, the newest 50.
    private(set) var lastTake = ""
    private func keepTake(_ s: [Float], _ job: Job) {
        DispatchQueue.global(qos: .utility).async {
            let dir = Talk.stateFile.deletingLastPathComponent().appendingPathComponent("takes")
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
            let url = dir.appendingPathComponent(f.string(from: Date()) + ".m4a")
            if job.cancelled { return }
            guard AAC.write(s, to: url) else { NSLog("[Talk] AAC archive failed: %@", url.path); return }
            guard job.attach(url) else { return }                 // cancelled while it was written: deleted
            let all = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".m4a") || $0.hasSuffix(".wav") }.sorted()
            for old in all where old.hasSuffix(".wav") { try? fm.removeItem(at: dir.appendingPathComponent(old)) }   // v9's WAVs: never kept
            for old in all.filter({ $0.hasSuffix(".m4a") }).dropLast(50) { try? fm.removeItem(at: dir.appendingPathComponent(old)) }
            DispatchQueue.main.async { guard !job.cancelled else { return }; self.lastTake = url.path; self.saveState() }
        }
    }

    func saveState() {
        let j: [String: Any] = ["auto_send": autoSend, "state": state.word, "plain": state.plain, "target": target?.name ?? "", "target_device": target?.device ?? "", "target_id": target?.id ?? "", "heard_via": heardVia,
                                "mic": device?.name ?? "", "speaker": SystemAudioLive.shared.output?.name ?? "", "mic_problem": Devices.unusable(device),
                                "samples_in": SystemAudioLive.shared.samples, "level_db": Double(SystemAudioLive.shared.levelDB), "no_sound": SystemAudioLive.shared.noSound, "lang": lang, "last_take": lastTake, "escape_armed": EscapeKey.shared.armed, "heard": heard, "pid": getpid(),
                                "time": ISO8601DateFormatter().string(from: Date())]
        if let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted]) { try? d.write(to: Talk.stateFile, options: .atomic) }
    }
}
