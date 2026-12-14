// Voice.swift: MANTRA_VOICE at 127.0.0.1:8837 is the only mouth (API.md) and the fallback ear. /speaking says whether the
// voice is talking (a take then leaves those samples out, no echo); /speak/replay says the last reply again; /speak/seen
// marks what was read as heard, so REPLAY starts from the reply after his last words.
// The gate also closes while another recording is open (MicGuard: ~/.voice/recording.flag, Voice to Text's take-open).
import Foundation

enum Voice {
    static let base = "http://127.0.0.1:8837"

    /// one synchronous request (called off the main thread)
    static func request(_ path: String, method: String = "GET", body: Data? = nil, type: String = "application/json",
                        timeout: Double = 3, job: Job? = nil) -> [String: Any]? {
        guard let url = URL(string: base + path) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        if let body { r.httpBody = body; r.setValue(type, forHTTPHeaderField: "Content-Type") }
        let (d, code) = Wire.send(r, timeout: timeout + 1, job: job)
        guard let d, code < 500 else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func post(_ path: String, _ json: [String: Any] = [:]) -> [String: Any]? {
        request(path, method: "POST", body: try? JSONSerialization.data(withJSONObject: json))
    }

    /// speech to text; lang "en" or "hr"
    static func hear(_ samples: [Float], lang: String, job: Job? = nil) -> (text: String?, error: String?) {
        guard let j = request("/hear?lang=\(lang)", method: "POST", body: WAV.data(samples), type: "audio/wav", timeout: 60, job: job) else {
            return (nil, "the voice engine does not answer")
        }
        if let t = j["text"] as? String { return (t.trimmingCharacters(in: .whitespacesAndNewlines), nil) }
        return (nil, (j["error"] as? String) ?? "no text")
    }

    /// is the voice talking now (a reading that is on and not paused)
    static func speaking() -> (on: Bool, reachable: Bool, sid: String, from: String) {
        guard let j = request("/speaking", timeout: 1) else { return (false, false, "", "") }
        let on = (j["on"] as? Bool) ?? false
        let paused = (j["paused"] as? Bool) ?? false
        return (on && !paused, true, j["sid"] as? String ?? "", j["from"] as? String ?? "")    // v25: whose reading it is
    }

    /// v25: the readings since `since` (MANTRA_VOICE GET /speak/history), raw: ChatMatch.parse reads it
    static func history(since: Int) -> Data? {
        guard let url = URL(string: base + "/speak/history?since=\(since)") else { return nil }
        let (d, code) = Wire.send(URLRequest(url: url, timeoutInterval: 2), timeout: 3, job: nil)
        return code == 200 ? d : nil
    }

    /// v25: a Claude bubble's SAY AGAIN: that text once more, on his click (user: true, so it speaks even with the switch OFF;
    /// remember: false, so it is not a new reply in the chat)
    static func sayAgain(_ text: String) {
        DispatchQueue.global().async { _ = post("/speak", ["text": text, "user": true, "remember": false, "from": "Talk Mode · say again"]) }
    }

    static func stop() { DispatchQueue.global().async { _ = post("/speak/stop") } }
    static func replay() { DispatchQueue.global().async { _ = post("/speak/replay") } }
    static func seen() { _ = post("/speak/seen") }

    /// the voice is down: start it (Marko, 2.11.2026: "Please don't ask me anymore to run anything."), at most once a minute
    private static var lastStart = Date.distantPast
    static func startIfDown() {
        guard Date().timeIntervalSince(lastStart) > 60 else { return }
        lastStart = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: NSString(string: "~/.local/bin/voicectl").expandingTildeInPath)
        p.arguments = ["start"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}

/// When a take must leave the samples out: the voice talks (and 400 ms after), or a recording is open.
final class Gate {
    static let shared = Gate()
    private let lock = NSLock()
    private var _speaking = false
    private var _speakEnd = Date.distantPast
    private var _recording = false
    private var _reachable = true
    var tail = 0.4

    var speaking: Bool { lock.lock(); defer { lock.unlock() }; return _speaking }
    /// v25: the session id and name of the reading playing ("" when none)
    private var _who = ("", "")
    var who: (sid: String, from: String) { lock.lock(); defer { lock.unlock() }; return _who }
    var recording: Bool { lock.lock(); defer { lock.unlock() }; return _recording }
    var reachable: Bool { lock.lock(); defer { lock.unlock() }; return _reachable }
    /// closed: the samples are left out of the take
    var closed: Bool {
        lock.lock(); defer { lock.unlock() }
        return _speaking || _recording || Date().timeIntervalSince(_speakEnd) < tail
    }

    /// one poll: /speaking every 150 ms, the recording flags every poll (files are cheap)
    func poll() {
        let s = Voice.speaking()
        let rec = Gate.pidFileAlive("~/.voice/recording.flag")
            || Gate.pidFileAlive("~/Library/Application Support/Voice to Text (Mantra)/take-open")
        lock.lock()
        if _speaking && !s.on { _speakEnd = Date() }
        _speaking = s.on; _reachable = s.reachable; _recording = rec
        _who = s.on ? (s.sid, s.from) : ("", "")
        lock.unlock()
    }

    func startPolling() {
        Thread.detachNewThread { [weak self] in
            while true {
                guard let me = self else { return }
                me.poll()
                Thread.sleep(forTimeInterval: 0.15)
            }
        }
    }

    static func pidFileAlive(_ path: String) -> Bool {
        let p = NSString(string: path).expandingTildeInPath
        guard let s = try? String(contentsOfFile: p, encoding: .utf8),
              let pid = Int32(s.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return false }
        return kill(pid, 0) == 0
    }
}

/// What an engine writes for silence, a cough or a sound: such a take is never sent.
enum Phrase {
    /// what Whisper writes for silence or a cough
    static let hallucinations: Set<String> = ["", "you", "thank you for watching", "thanks for watching",
                                              "uh", "um", "hmm", "music", "applause", "subtitles by the amara org community"]

    static func norm(_ s: String) -> String {
        let low = s.lowercased().replacingOccurrences(of: "-", with: " ")
        let kept = low.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == " " ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// v13: Whisper's silence hallucinations: whole phrases, and openings it invents on room noise ("I'm going to go ...")
    static let hallucinationStarts = ["i m going to go", "im going to go", "i am going to go", "thank you for watching", "thanks for watching",
                                      "please subscribe", "subtitles by", "subtitled by", "translated by", "amara org", "see you in the next",
                                      "like and subscribe", "transcribed by", "captions by"]
    static let moreHallucinations: Set<String> = ["bye", "bye bye", "goodbye", "thank you", "oh", "ah", "the end", "you you", "silence", "no speech", "mm", "mhm"]

    /// v14: a transcript that only DESCRIBES a sound: wrapped in * ** [ ] ( ) ♪, or one interjection / onomatopoeia / repeated syllable
    static let soundWords: Set<String> = ["sigh", "sighs", "sighing", "cough", "coughs", "coughing", "whistle", "whistles", "whistling", "laugh", "laughs",
        "laughing", "laughter", "music", "applause", "clapping", "hmm", "hm", "mm", "mmm", "uh", "um", "huh", "kuf", "breathing", "sniff", "sniffs",
        "humming", "hums", "singing", "silence", "noise", "static", "inaudible", "unintelligible", "gasp", "gasps", "yawn", "yawns", "groan", "groans",
        "sneeze", "cough cough", "snoring", "clears throat", "clearing throat", "beep", "click", "clicks"]
    static func isSoundTag(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return true }
        let pairs: [(Character, Character)] = [("*", "*"), ("[", "]"), ("(", ")"), ("♪", "♪"), ("♫", "♫"), ("_", "_"), ("<", ">"), ("{", "}")]
        if let f = t.first, let l = t.last, pairs.contains(where: { $0.0 == f && $0.1 == l }) { return true }
        if t.hasPrefix("♪") || t.hasPrefix("♫") || t.hasSuffix("♪") || t.hasSuffix("♫") { return true }
        let n = norm(t)
        if n.isEmpty { return true }
        let ws = n.split(separator: " ").map(String.init)
        if soundWords.contains(n) { return true }
        if ws.allSatisfy({ soundWords.contains($0) }) && ws.count <= 4 { return true }
        // elongated interjections: oooohhhhhh, ahhh, mmmm, hmmmm, ohh
        let squeezed = String(n.filter { $0 != " " }.reduce(into: [Character]()) { if $0.last != $1 { $0.append($1) } })
        if ["o", "oh", "ho", "oho", "ah", "aha", "h", "hm", "m", "mh", "eh", "uh", "ha", "hah", "ooh", "ahh", "mm", "hmm", "ohh", "oh h", "hoh", "uhm"].contains(squeezed) { return true }
        // one syllable repeated: "kuf kuf kuf", "la la la", "na na", "ba ba ba"
        if ws.count >= 2, Set(ws).count == 1, ws[0].count <= 4 { return true }
        // a single stretched word made of one or two letters repeated ("fffff", "shhhh")
        if ws.count == 1, ws[0].count >= 4, Set(ws[0]).count <= 2, ws[0].count >= 3 { return true }
        return false
    }

    static func isNoise(_ text: String) -> Bool {
        if isSoundTag(text) { return true }
        let n = norm(text)
        if n.count < 2 || !n.contains(where: { $0.isLetter }) { return true }
        if hallucinations.contains(n) || moreHallucinations.contains(n) { return true }
        return hallucinationStarts.contains { n.hasPrefix($0) }
    }
}

/// The ears are Marko's own: Voice to Text (Mantra)'s engine for the language, through its route (Frankfurt, key ring),
/// asked on its local API (127.0.0.1:8865, POST /hear, v23+). Marko, 15.11.2026: "It needs to use my engine basically,
/// voice to text, the same one I'm using for transcription". When the app does not answer: its own binary (`--hear`, the
/// engine read from its settings); only when Voice to Text is not on this Mac at all: MANTRA_VOICE /hear, and the window
/// and the settings say so (never a silent substitution).
enum Hearing {
    static let api = "http://127.0.0.1:8865"
    /// Voice to Text's own program: the app is now "Vox to Txt (Mantra)" (its old name still tried)
    static var vttBinary: String {
        let names = ["Vox to Txt (Mantra)", "Voice to Text (Mantra)"]
        let all = names.map { "/Applications/\($0).app/Contents/MacOS/\($0)" }
        return all.first { FileManager.default.isExecutableFile(atPath: $0) } ?? all[0]
    }

    typealias Heard = (text: String?, error: String?, take: LastTake)

    static var prefs: UserDefaults? { UserDefaults(suiteName: "com.mantra.voicetotext") }
    /// the engine Voice to Text has for a language (its own slot: en, hr or auto)
    static func chosenID(_ lang: String) -> String {
        prefs?.string(forKey: "engine_" + lang) ?? prefs?.string(forKey: "engine_hr") ?? "assemblyai"
    }

    /// the take written down, and who really did it. `chosen` = the short name of the engine chosen for the language.
    static func hear(_ samples: [Float], lang: String, chosen: String, job: Job? = nil) -> Heard {
        let wav = WAV.data(samples), id = chosenID(lang)
        func stamp(_ r: Heard) -> Heard {
            var t = r.take; t.chosenID = id; t.chosen = chosen; t.error = r.error ?? ""; t.time = Date()
            return (r.text, r.error, t)
        }
        if let r = viaAPI(wav, lang: lang, job: job) { return stamp(r) }
        if job?.cancelled == true { return (nil, nil, LastTake(road: .vox)) }
        if let r = viaBinary(wav, lang: lang, job: job) { return stamp(r) }
        if job?.cancelled == true { return (nil, nil, LastTake(road: .vox)) }
        let v = Voice.hear(samples, lang: lang, job: job)
        return stamp((v.text, v.error, LastTake(road: .voice, used: "MANTRA_VOICE Whisper")))
    }

    /// v11 (Marko, 15.11.2026: "language is in my transcription blob. I can adjust everything and this is what is the
    /// default"): the language is Voice to Text's own, as its pill shows it (GET /status "language": en, hr or auto)
    static func currentLang() -> String? {
        guard let j = json("/status"), let l = j["language"] as? String, ["en", "hr", "auto"].contains(l) else { return nil }
        return l
    }

    static func viaAPI(_ wav: Data, lang: String, job: Job? = nil) -> Heard? {
        guard let url = URL(string: api + "/hear?lang=\(lang)") else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 90)
        r.httpMethod = "POST"; r.httpBody = wav; r.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        let (d, code) = Wire.send(r, timeout: 95, job: job)
        let j = d.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        guard code == 200, let j, j["text"] != nil else { return nil }      // 404: Voice to Text before v23
        // "engine" is the one that ran, with its tag: "Deepgram EN · 1.0 s · ★★★★☆"
        let take = LastTake(road: .vox, used: EngineText.split(j["engine"] as? String ?? "").name,
                            usedID: j["engine_id"] as? String ?? "", route: j["route"] as? String ?? "", secs: j["secs"] as? Double)
        // v13: the engine's own doubt (Whisper no_speech_prob / confidence, when Voice to Text passes them on) = nothing said
        if let ns = (j["no_speech_prob"] as? Double) ?? (j["no_speech"] as? Double), ns > 0.6 { return ("", nil, take) }
        if let cf = j["confidence"] as? Double, cf > 0, cf < 0.35 { return ("", nil, take) }
        if (j["ok"] as? Bool) == true { return ((j["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), nil, take) }
        let err = j["error"] as? String ?? "no text"
        if err.hasPrefix("nothing said") { return ("", nil, take) }
        return (nil, err, take)
    }

    static func viaBinary(_ wav: Data, lang: String, job: Job? = nil) -> Heard? {
        guard FileManager.default.isExecutableFile(atPath: vttBinary) else { return nil }
        let engine = chosenID(lang)
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("talkmode-\(UUID().uuidString).wav")
        guard (try? wav.write(to: f)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: f) }
        let (st, out) = Shell.run(vttBinary, ["--hear", engine, f.path, lang], timeout: 90, stop: { job?.cancelled == true })
        guard st == 0 else { return nil }
        var text: String?, err: String?, route = "", head = engine
        for line in out.split(separator: "\n").map(String.init) {
            if line.hasPrefix("FAILED:") { err = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            else if line.hasPrefix("route:") { route = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
            else if text == nil, let r = line.range(of: ": "), line.first?.isNumber == true {
                head = String(line[..<r.lowerBound]).split(separator: " ").dropFirst(2).joined(separator: " ")
                text = String(line[r.upperBound...])
            }
        }
        if text == nil && err == nil { return nil }
        // usedID stays empty: the program names the engine that ran ("Deepgram EN")
        let take = LastTake(road: .voxBinary, used: head, route: route == "-" ? "" : route)
        if let e = err, e.hasPrefix("nothing said") { return ("", nil, take) }
        return (text, err, take)
    }
}

/// one engine of Voice to Text, as its engine card shows it
struct VoxEngine: Identifiable, Equatable {
    struct Card: Equatable { var name = "", tag = "" }
    let id: String
    let en: Card, hr: Card
    let sub: String            // "free · 480 min/day · 8 keys"
    let usable: Bool
    let chosenEN: Bool, chosenHR: Bool
}

extension Hearing {
    static func json(_ path: String, method: String = "GET", body: [String: Any]? = nil) -> [String: Any]? {
        guard let url = URL(string: api + path) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 5)
        r.httpMethod = method
        if let body { r.httpBody = try? JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (d, _) = Wire.send(r, timeout: 6, job: nil)
        return d.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }

    /// every engine, in Voice to Text's BEST FIRST order (GET /engines); nil = it does not answer
    static func engines() -> [VoxEngine]? {
        guard let list = json("/engines")?["engines"] as? [[String: Any]] else { return nil }
        return list.compactMap { e -> VoxEngine? in
            guard let id = e["id"] as? String else { return nil }
            func card(_ key: String) -> VoxEngine.Card { let p = EngineText.split(e[key] as? String ?? id); return .init(name: p.name, tag: p.tag) }
            let c = e["credit"] as? [String: Any] ?? [:]
            let usable = e["available"] as? Bool ?? true
            let sub = EngineText.sub(local: e["local"] as? Bool ?? false, paid: e["paid"] as? Bool ?? false,
                                     price: (c["price_per_hour"] as? NSNumber)?.doubleValue ?? 0,
                                     freeSeconds: (c["free_seconds"] as? NSNumber)?.doubleValue ?? 0,
                                     reset: c["reset"] as? String ?? "", keys: (c["keys"] as? NSNumber)?.intValue, id: id, available: usable)
            return VoxEngine(id: id, en: card("label"), hr: card("label_hr"), sub: sub, usable: usable,
                             chosenEN: e["selected_en"] as? Bool ?? (chosenID("en") == id),
                             chosenHR: e["selected_hr"] as? Bool ?? (chosenID("hr") == id))
        }.sorted { EngineText.rank($0.id) < EngineText.rank($1.id) }
    }

    /// makes it the engine of that language in Voice to Text (POST /engines/select, v26+)
    static func select(_ id: String, lang: String) -> (Bool, String) {
        guard let j = json("/engines/select", method: "POST", body: ["id": id, "lang": lang]) else { return (false, "Vox to Txt does not answer") }
        if (j["ok"] as? Bool) == true { return (true, j["label"] as? String ?? id) }
        return (false, j["error"] as? String ?? "Vox to Txt v26 or newer is needed")
    }
}
