// ChatLog.swift (v25): the conversation as a messenger. Marko, 14.12.2026: "update this app as a chatting interface with voice so we
// can communicate. I ask a question, you respond, until we get to the bottom of the answer." and "on the right pane, you need to make
// something like a Messenger app ... You can also write, send images and generate images. It's an explanation app for me to
// understand what's going on and to give you the right decisions." and "It's kind of an interactive questionnaire ... I can even
// explain with A, B, C, and I can ask you to explain to me by generating nano banana images".
// Marko's bubbles = his takes and typed lines as they went into the session, and his answers; Claude's = the session's spoken replies
// (MANTRA_VOICE GET /speak/history, `sid` from langsay) and what the session posts with `talkchat` (the inbox folder): text,
// pictures, question cards with A-D. Kept in chat.json beside state.json. Foundation only: the workflow tests it.
import Foundation

struct ChatItem: Codable, Identifiable, Equatable {
    enum Who: String, Codable { case marko, claude }
    var id: String
    var who: Who
    var text: String
    var time: Date
    var session: String           // the session's name at the time
    var sid: String               // the Claude Code session id ('' when not known)
    var sent: Bool = true         // Marko: false = typed only (AUTO SEND off), he pressed Return himself
    // v25 messenger (optional, so every older chat.json still reads)
    var kind: String? = nil       // nil/"text", "image", "ask" (a question card), "drawing" (waiting for a picture)
    var image: String? = nil      // the picture's file (kept in Application Support/Talk Mode (Mantra)/images)
    var options: [String]? = nil  // a question's answers, A to D
    var chosen: Int? = nil        // the answer picked (index)
    var answered: Date? = nil     // when
    var series: String? = nil     // a questionnaire's name
    var n: Int? = nil             // its number in the series
    var of: Int? = nil            // how many in the series
    var source: String? = nil     // "voice", "typed", "talkchat", "spoken"
    // v28: read inside the app (Reader.swift): the Speechify clip and its word marks [char from, char to, seconds from, seconds to]
    // on the text with single spaces (made by talkchat, never by the voice engine's /speak)
    var audio: String? = nil
    var marks: [[Double]]? = nil

    var isAsk: Bool { kind == "ask" }
    var isOpen: Bool { isAsk && chosen == nil }
    static let letters = ["A", "B", "C", "D"]
    /// "2. Question → B: text"
    var answerLine: String {
        guard isAsk, let c = chosen, let o = options, c < o.count else { return text }
        return (n.map { "\($0). " } ?? "") + text + " → " + ChatItem.letters[c] + ": " + o[c]
    }
    /// "Mixing Desk decisions · 2 of 7"
    var seriesLine: String {
        let s = series.map { $0 + " decisions" } ?? "Question"
        if let n, let of { return s + " · \(n) of \(of)" }
        if let n { return s + " · \(n)" }
        return s
    }
}

/// one reading from MANTRA_VOICE's history
struct Reading: Equatable {
    let id: Int
    let time: Double
    let text: String
    let from: String
    let sid: String
}

enum ChatMatch {
    /// lower case letters and digits only: "mac1_11-12_(waves plugins)" and "mac1_11-12 (waves plugins)" are the same
    static func norm(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// does a reading belong to the session Talk Mode types into: the session id when both are known, else the name
    static func belongs(_ r: Reading, targetSid: String, targetName: String) -> Bool {
        if !targetSid.isEmpty, !r.sid.isEmpty { return r.sid == targetSid }
        let a = norm(r.from), b = norm(targetName)
        guard a.count >= 4, b.count >= 4 else { return false }
        return a == b || a.hasPrefix(b) || b.hasPrefix(a)
    }

    /// GET /speak/history's answer: (newest id, boot, readings)
    static func parse(_ d: Data) -> (last: Int, boot: Int, items: [Reading])? {
        guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], (j["ok"] as? Bool) == true else { return nil }
        let items = (j["items"] as? [[String: Any]] ?? []).compactMap { h -> Reading? in
            guard let id = (h["id"] as? NSNumber)?.intValue, let text = h["text"] as? String else { return nil }
            return Reading(id: id, time: (h["time"] as? NSNumber)?.doubleValue ?? 0, text: text,
                           from: h["from"] as? String ?? "", sid: h["sid"] as? String ?? "")
        }
        return ((j["last"] as? NSNumber)?.intValue ?? 0, (j["boot"] as? NSNumber)?.intValue ?? 0, items)
    }

    /// a take or a typed line that is only a letter answers the open question: "B", "b.", "option B", "bee" -> 1
    static func letter(_ text: String, count: Int) -> Int? {
        var t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = String(t.unicodeScalars.filter { CharacterSet.letters.contains($0) || $0 == " " }.map(Character.init))
        for p in ["option ", "letter ", "answer ", "i choose ", "i pick ", "choose ", "pick "] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        t = t.trimmingCharacters(in: .whitespaces)
        let words: [String: Int] = ["a": 0, "ay": 0, "b": 1, "bee": 1, "be": 1, "c": 2, "see": 2, "sea": 2, "d": 3, "dee": 3]
        guard let i = words[t], i < count else { return nil }
        return i
    }
}

/// the readings not seen yet: a cursor by id (and by time across a restart of the voice, when the ids start again)
struct HistoryCursor: Codable, Equatable {
    var boot = 0
    var last = 0
    var seenTime: Double

    /// the `since` to ask for
    var since: Int { last }

    /// an answer arrived: the new readings, in order; the cursor moves
    mutating func take(last newLast: Int, boot newBoot: Int, items: [Reading]) -> [Reading] {
        if newBoot != boot {                      // the voice restarted (or the first answer): ask again from id 0, time decides
            boot = newBoot; last = 0
            return []
        }
        let fresh = items.filter { $0.id > last && $0.time > seenTime }.sorted { $0.id < $1.id }
        last = max(last, newLast)
        if let t = fresh.map(\.time).max() { seenTime = max(seenTime, t) }
        return fresh
    }
}

/// one message the session posted with `talkchat` (a JSON file in the inbox folder)
struct InboxMessage: Equatable {
    var op: String                 // say, image, ask, remove; v28: audio (a clip for message `id`), stop (the reading ends)
    var id: String
    var text: String = ""
    var image: String? = nil
    var replace: String? = nil
    var options: [String] = []
    var series: String? = nil
    var n: Int? = nil
    var of: Int? = nil
    var from: String = ""
    var sid: String = ""
    var time: Double = 0
    var audio: String? = nil       // v28
    var marks: [[Double]] = []     // v28
    var play: Bool = true          // v28: read it as soon as the clip is there

    static func parse(_ d: Data) -> InboxMessage? {
        guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let op = j["op"] as? String, ["say", "image", "ask", "remove", "audio", "stop"].contains(op),
              let id = j["id"] as? String, !id.isEmpty else { return nil }
        var m = InboxMessage(op: op, id: id)
        m.text = j["text"] as? String ?? ""
        m.image = j["image"] as? String
        m.replace = j["replace"] as? String
        m.options = Array((j["options"] as? [String] ?? []).prefix(4))
        m.series = j["series"] as? String
        m.n = (j["n"] as? NSNumber)?.intValue
        m.of = (j["of"] as? NSNumber)?.intValue
        m.from = j["from"] as? String ?? ""
        m.sid = j["sid"] as? String ?? ""
        m.time = (j["time"] as? NSNumber)?.doubleValue ?? 0
        m.audio = j["audio"] as? String
        m.marks = (j["marks"] as? [[NSNumber]] ?? []).map { $0.map(\.doubleValue) }.filter { $0.count >= 3 }
        m.play = (j["play"] as? Bool) ?? true
        if op == "audio" && (m.audio ?? "").isEmpty { return nil }
        if op == "ask" && m.options.count < 2 { return nil }
        if op == "image" && (m.image ?? "").isEmpty { return nil }
        if op == "say" && m.text.isEmpty { return nil }
        return m
    }
}

struct DecisionSeries: Identifiable {
    let series: String
    let items: [ChatItem]
    var id: String { series }
}

final class ChatLog {
    static let keep = 500
    private(set) var items: [ChatItem] = []
    let url: URL

    init(url: URL) {
        self.url = url
        if let d = try? Data(contentsOf: url) { items = (try? ChatLog.decoder.decode([ChatItem].self, from: d)) ?? [] }
    }

    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted]; return e }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    func append(_ i: ChatItem) {
        items.append(i)
        if items.count > ChatLog.keep {          // the oldest go, but never a question card (the decisions stay)
            var over = items.count - ChatLog.keep
            items.removeAll { x in if over > 0 && !x.isAsk { over -= 1; return true }; return false }
        }
        save()
    }

    /// a message changed (an answer picked, a drawing replaced by its picture); false when it is not there
    @discardableResult
    func update(_ id: String, _ change: (inout ChatItem) -> Void) -> Bool {
        guard let k = items.firstIndex(where: { $0.id == id }) else { return false }
        change(&items[k]); save(); return true
    }

    func remove(_ id: String) { items.removeAll { $0.id == id }; save() }

    func clear() { items = []; save() }

    /// the question that a bare letter answers: the newest open card
    var openQuestion: ChatItem? { items.last { $0.isOpen } }

    /// a spoken reply that `talkchat say` already put in the chat (the same words in the last 15 minutes) is not shown twice
    func alreadySaid(_ text: String, at: Date) -> Bool {
        let n = ChatMatch.norm(text)
        guard !n.isEmpty else { return true }
        return items.contains { $0.who == .claude && $0.source == "talkchat" && abs($0.time.timeIntervalSince(at)) < 900 && ChatMatch.norm($0.text) == n }
    }

    /// every answered question, by series (in the order they were asked)
    var decisions: [DecisionSeries] {
        var order: [String] = [], by: [String: [ChatItem]] = [:]
        for i in items where i.isAsk && i.chosen != nil {
            let s = i.series ?? "Decisions"
            if by[s] == nil { order.append(s) }
            by[s, default: []].append(i)
        }
        return order.map { DecisionSeries(series: $0, items: by[$0]!) }
    }

    /// one series as Markdown (~/Documents/Decisions/<series>.md)
    static func markdown(series: String, _ list: [ChatItem], now: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "d.M.yyyy HH:mm"
        var s = "# \(series)\n\nAnswered in Talk Mode (Mantra), written \(f.string(from: now)).\n\n"
        for i in list {
            guard let c = i.chosen, let o = i.options, c < o.count else { continue }
            s += "## " + (i.n.map { "\($0)" + (i.of.map { " of \($0)" } ?? "") + ". " } ?? "") + i.text + "\n\n"
            for (k, opt) in o.enumerated() { s += (k == c ? "- **\(ChatItem.letters[k]): \(opt)** (chosen)\n" : "- \(ChatItem.letters[k]): \(opt)\n") }
            s += "\nAnswered \(f.string(from: i.answered ?? i.time)).\n\n"
        }
        return s
    }

    static func fileName(_ series: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|")
        let n = series.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined().trimmingCharacters(in: .whitespaces)
        return (n.isEmpty ? "Decisions" : n) + ".md"
    }

    func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? ChatLog.encoder.encode(items) { try? d.write(to: url, options: .atomic) }
    }
}
