// Talk.swift: push to talk. Space starts a take, Space again ends it; it is written down and typed into the chosen Claude
// Code session. AUTO SEND (the one switch, v22): on = Return is pressed too; off = typed only. Escape cancels (v21).
// v22 removed TALK MODE, AUTO listening, SPACE BAR MODE and the draft (Marko, 29.11.2026: "I just need one switch").
import AppKit
import Foundation

enum TalkState: Equatable {
    case ready, manual, sending, waiting, replying, noMic(String), noTarget

    /// ONE word each (MANTRA_MANIFEST modules/talk-states.md): READY (grey) = waiting for Space; RECORDING (red) = his voice is
    /// being recorded; THINKING (violet) = being turned into text, then (v25) Claude works on it; REPLYING (orange) = the
    /// session's answer is being spoken; faults NO MIC, NO SESSION.
    var word: String {
        switch self {
        case .ready: return "READY"
        case .manual: return "RECORDING"
        case .sending, .waiting: return "THINKING"
        case .replying: return "REPLYING"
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
        case .waiting: return "sent · Claude is working on it · Space to add more"
        case .replying: return "Claude is answering · Space to interrupt"
        case .noMic(let why): return why.isEmpty ? "no microphone to record with" : why
        case .noTarget: return "choose a session under the title"
        }
    }

    /// the same state as one plain sentence (state.json `plain`, Queen's "talk mode status")
    var plain: String {
        switch self {
        case .ready: return "Talk Mode is ready: press Space in its window to record, nothing is recorded until then."
        case .manual: return "You are recording with Talk Mode; press Space to finish, Escape to cancel."
        case .sending: return "I am turning your recording into text for the session."
        case .waiting: return "Your words were sent; the session is working on its answer."
        case .replying: return "The session is answering aloud; its words are in the chat."
        case .noMic(let why): return "I have no microphone to record with" + (why.isEmpty ? "." : ": " + why + ".")
        case .noTarget: return "No Claude Code session is chosen; pick one under the title."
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
    /// never a silent substitution: said in the window until a take is written by the chosen engine again
    @Published private(set) var engineWarning = ""
    @Published private(set) var levelDB: Float = -90
    @Published private(set) var folders: [DeviceFolder] = []
    @Published private(set) var target: Target?
    /// v23: who really wrote the last take down (kept over a restart)
    @Published private(set) var lastEngine: LastTake? = UserDefaults.standard.data(forKey: "lastEngine").flatMap { try? JSONDecoder().decode(LastTake.self, from: $0) }
    @Published private(set) var scanning = false
    /// v20: the Mac's default input (kit system-audio): Talk Mode follows it, the MICROPHONE line in the window sets it
    @Published private(set) var device: SystemAudio.Device?
    /// v11: the language is Voice to Text's (its pill: EN, HR or AUTO), read from its /status; no selector here any more
    @Published private(set) var lang: String = "en"
    /// v22, THE switch: on = a finished take is typed into the chat and sent; off = typed only, he presses Return
    @Published var autoSend: Bool = UserDefaults.standard.object(forKey: "autoSend") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSend, forKey: "autoSend"); saveState() }
    }

    // ------------------------------------------------------------ v23: the settings (gear) and the engine
    @Published private(set) var settingsOpen = false
    @Published private(set) var engines: [VoxEngine] = []
    @Published private(set) var voxUp = true
    @Published private(set) var engineNote = ""
    private var settingsTimer: Timer?

    func toggleSettings() {
        settingsOpen.toggle()
        engineNote = ""
        settingsTimer?.invalidate(); settingsTimer = nil
        guard settingsOpen, App.shot == nil else { return }
        refreshEngines()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.refreshEngines() }   // a choice made in Vox shows here
        RunLoop.main.add(t, forMode: .common); settingsTimer = t
    }

    /// Voice to Text's language and engines, read from it
    func refreshEngines() {
        DispatchQueue.global().async {
            let lg = Hearing.currentLang()
            let list = Hearing.engines()
            DispatchQueue.main.async {
                self.voxUp = list != nil
                if let list { self.engines = list }
                if let lg, lg != self.lang { self.lang = lg; self.saveState() }
            }
        }
    }

    /// the short name of the engine chosen for a language ("" until Voice to Text has answered)
    func shortName(_ id: String) -> String { engines.first { $0.id == id }?.en.name ?? "" }

    /// the engine the next take goes to
    var nextEngine: String {
        let id = Hearing.chosenID(lang)
        guard let e = engines.first(where: { $0.id == id }) else { return id }
        let c = lang == "hr" ? e.hr : e.en
        return lang == "auto" ? c.name : c.name + (c.tag.isEmpty ? "" : " · " + c.tag)
    }

    /// a click on a card: that language's engine, in Voice to Text itself (shared)
    func pickEngine(_ id: String, lang l: String) {
        engineNote = "switching…"
        DispatchQueue.global().async {
            let (ok, what) = Hearing.select(id, lang: l)
            DispatchQueue.main.async {
                self.engineNote = ok ? "\(l.uppercased()) now: \(what)" : what
                self.refreshEngines()
            }
        }
    }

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
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.refreshEngines() }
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
        Keeper.shared.start()                      // v23: the chosen microphone and speaker stay
        refreshEngines()
        startEars("start")
        refreshSessions()
        Chat.shared.start()                        // v25: the spoken replies become Claude's bubbles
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
        manual = true; state = .manual; note = ""; waitingSince = nil
        if Gate.shared.speaking { Voice.stop() }
        Reader.shared.stop()                                             // v28: he has the floor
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
            var chosen = DispatchQueue.main.sync { self.shortName(Hearing.chosenID(language)) }
            if chosen.isEmpty { chosen = Hearing.engines()?.first { $0.id == Hearing.chosenID(language) }?.en.name ?? "" }
            let r = Hearing.hear(s, lang: language, chosen: chosen, job: job)
            DispatchQueue.main.async {
                guard !job.cancelled else { return }               // cancelled: the late result is ignored
                self.lastEngine = r.take
                if let d = try? JSONEncoder().encode(r.take) { UserDefaults.standard.set(d, forKey: "lastEngine") }
                self.engineWarning = r.take.substituted ? "transcribed by \(r.take.used): \(r.take.warning)" : ""
                self.handle(r.text, error: r.error, job: job, submit: submit); self.refreshEngines()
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
        if Chat.shared.openQuestion != nil, job.commit() {        // v25: a take that is only "B" answers the open question card
            finish(job)
            if !manual { state = .ready }
            if Chat.shared.answerByLetter(text) { return }
            sendLine(text, source: "voice", submit: submit); return
        }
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
        guard let t = target else { finish(job); state = .noTarget; note = "Choose the session under the title"; return }
        heard = text
        sendQ.async {
            Voice.seen()                                   // REPLAY starts from the answer to these words
            guard job.commit() else { return }             // cancelled before the words left: nothing is typed
            DispatchQueue.main.async { self.finish(job) }  // from here Escape is the other apps' again
            let (ok, why) = Deliver.send(text, to: t, submit: submit)
            DispatchQueue.main.async {
                if ok { Chat.shared.add(.marko, text, target: t, sent: submit) }          // v25: his bubble, as typed
                if !self.manual, self.state == .sending {                                   // v25: THINKING until Claude answers
                    self.state = ok && submit ? .waiting : .ready
                    self.waitingSince = ok && submit ? Date() : nil
                }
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

    /// v25: the messenger's typing box has the focus: Space types there and does not record
    @Published var typingFocus = false

    /// v25: a small note in the window for a few seconds
    func say(_ n: String) { note = n; clearNote(n, after: 5) }

    /// v25: a typed line, an answer, a request from a card or a picture: into the chosen session the way a take goes, with Return
    func sendLine(_ text: String, source: String, submit: Bool = true, bubble: Bool = true) {
        guard let t = target else { state = .noTarget; note = "Choose the session under the title"; return }
        sendQ.async {
            Voice.seen()
            let (ok, why) = Deliver.send(text, to: t, submit: submit)
            DispatchQueue.main.async {
                if ok {
                    if bubble { Chat.shared.add(.marko, text, target: t, sent: submit, source: source) }
                    if submit, !self.manual, [TalkState.ready, .waiting, .replying, .sending].contains(self.state) { self.state = .waiting; self.waitingSince = Date() }
                } else {
                    self.note = why + ": choose the session again"; self.state = .noTarget; self.refreshSessions()
                }
                self.saveState()
            }
        }
    }

    /// v25: when THINKING (after a send) began; THINKING gives up after 10 minutes without an answer
    private var waitingSince: Date?

    /// v25: the voice is speaking a reply of the session Talk Mode types into
    var replyPlaying: Bool {
        if Reader.shared.playing { return true }                        // v28: read inside the app
        guard Gate.shared.speaking, let t = target else { return false }
        let w = Gate.shared.who
        return ChatMatch.belongs(Reading(id: 0, time: 0, text: "", from: w.from, sid: w.sid), targetSid: t.sid, targetName: t.name)
    }

    private func update() {
        if !Gate.shared.reachable { Voice.startIfDown() }
        if manual { if state != .manual { state = .manual; saveState() }; return }
        // v25: THINKING (sent) -> REPLYING while the session's answer is spoken -> READY
        if state == .ready || state == .waiting || state == .replying {
            if replyPlaying {
                if state != .replying { state = .replying; waitingSince = nil; saveState() }
            } else if state == .replying {
                state = .ready; saveState()
            } else if state == .waiting, let w = waitingSince, Date().timeIntervalSince(w) > 600 {
                state = .ready; waitingSince = nil; saveState()
            }
        }
        if state == .noTarget, target != nil, note.isEmpty { state = .ready; saveState() }
    }

    /// --preview <state> (ready manual sending settings) [--auto-send on|off]: the window with examples, nothing records,
    /// nothing is sent or switched (screenshots only)
    func preview(_ what: String, autoSend show: Bool?) {
        if let show { previewAutoSend = show }
        state = what == "manual" ? .manual : what == "sending" ? .sending : what == "waiting" ? .waiting : what == "replying" ? .replying : .ready
        if what != "settings" { Chat.shared.preview(what) }
        manual = what == "manual"
        cancellable = what == "manual" || what == "sending"
        Keeper.shared.preview()
        settingsOpen = what == "settings"
        func e(_ id: String, _ n: String, _ tag: String, _ sub: String, en: Bool = false, hr: Bool = false) -> VoxEngine {
            VoxEngine(id: id, en: .init(name: n, tag: tag), hr: .init(name: n, tag: "no data yet"), sub: sub, usable: true, chosenEN: en, chosenHR: hr)
        }
        engines = [e("groq_v3", "Groq", "0.8 s · ★★★★★", "free · 480 min/day · 4 keys", hr: true),
                   e("whisper", "Whisper", "1.0 s · ★★★★★", "free · offline, no limit · on this Mac"),
                   e("deepgram", "Deepgram", "1.0 s · ★★★★☆", "free credit · 38,333 min, once · 3 keys", en: true)]
        lang = "en"
        lastEngine = LastTake(road: .vox, used: "Deepgram EN", usedID: "deepgram", chosen: "Deepgram", chosenID: "deepgram", route: "Frankfurt", secs: 1.1)
        let mac = [Target(kind: .mac, device: "MacBook Pro", key: "p1", name: "mac1_14-12_(talk mode chat)", detail: "claude-code · busy",
                          active: Date(), deliverable: true, reason: "")]
        folders = [DeviceFolder(name: "MacBook Pro", online: true, note: "", sessions: mac)]
        target = mac.first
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
        let j: [String: Any] = ["auto_send": autoSend, "state": state.word, "plain": state.plain, "target": target?.name ?? "", "target_device": target?.device ?? "", "target_id": target?.id ?? "", "heard_via": lastEngine?.line ?? "", "engine_next": nextEngine, "engine_substituted": lastEngine?.substituted ?? false,
                                "mic_chosen": Keeper.shared.input.name, "speaker_chosen": Keeper.shared.output.name,
                                "mic": device?.name ?? "", "speaker": SystemAudioLive.shared.output?.name ?? "", "mic_problem": Devices.unusable(device),
                                "samples_in": SystemAudioLive.shared.samples, "level_db": Double(SystemAudioLive.shared.levelDB), "no_sound": SystemAudioLive.shared.noSound, "lang": lang, "last_take": lastTake, "escape_armed": EscapeKey.shared.armed, "heard": heard, "pid": getpid(),
                                "time": ISO8601DateFormatter().string(from: Date())]
        if let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted]) { try? d.write(to: Talk.stateFile, options: .atomic) }
    }
}
