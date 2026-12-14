// ChatView.swift (v25): the messenger, the right pane of the window (ChatLog.swift has the words of Marko, 14.12.2026).
// Marko's bubbles (right, green edge): his takes and typed lines as they went into the session, his answers, pictures he dropped.
// Claude's (left, orange edge): the session's spoken replies (MANTRA_VOICE GET /speak/history, only the session Talk Mode types
// into) and what the session posts with `talkchat` (the inbox folder): text, pictures, question cards A-D, "drawing…" placeholders.
// Every bubble has its time; Claude's have SAY AGAIN and PICTURE; a card has its letters, I DON'T UNDERSTAND and SHOW ME A PICTURE.
// Kept in chat.json; CLEAR empties it (a second click confirms); DECISIONS lists the answers and writes ~/Documents/Decisions/<series>.md.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class Chat: ObservableObject {
    static let shared = Chat()
    @Published private(set) var items: [ChatItem] = []
    @Published var enlarged: String?            // the picture shown big
    @Published var showDecisions = false
    @Published var exportNote = ""
    static let dir = Talk.stateFile.deletingLastPathComponent()
    static let inbox = dir.appendingPathComponent("inbox")
    static let images = dir.appendingPathComponent("images")
    private let log = ChatLog(url: dir.appendingPathComponent("chat.json"))
    private let q = DispatchQueue(label: "talk.chat")
    private var cursor: HistoryCursor          // only on q
    private var started = false

    private init() {
        if let d = UserDefaults.standard.data(forKey: "chatCursor"), let c = try? JSONDecoder().decode(HistoryCursor.self, from: d) { cursor = c }
        else { cursor = HistoryCursor(seenTime: Date().timeIntervalSince1970) }        // the first start: nothing older is imported
        items = log.items
    }

    func start() {
        guard !started, App.shot == nil else { return }
        started = true
        for d in [Chat.inbox, Chat.images] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let t = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in self?.q.async { self?.readInbox(); self?.poll() } }
        RunLoop.main.add(t, forMode: .common)
    }

    // ------------------------------------------------------------ in: the voice's history and talkchat's inbox (on q)
    private func poll() {
        guard let d = Voice.history(since: cursor.since), let p = ChatMatch.parse(d) else { return }
        let fresh = cursor.take(last: p.last, boot: p.boot, items: p.items)
        if let e = try? JSONEncoder().encode(cursor) { UserDefaults.standard.set(e, forKey: "chatCursor") }
        guard !fresh.isEmpty else { return }
        DispatchQueue.main.async {
            guard let t = Talk.shared.target else { return }
            for r in fresh where ChatMatch.belongs(r, targetSid: t.sid, targetName: t.name) {
                let at = Date(timeIntervalSince1970: r.time)
                if self.log.alreadySaid(r.text, at: at) { continue }          // `talkchat say` put it here already
                var i = self.make(.claude, r.text, session: t.name, sid: t.sid, source: "spoken"); i.time = at
                self.put(i)
                NSLog("[Chat] reply from %@ (%d characters)", r.from, r.text.count)
            }
        }
    }

    private func readInbox() {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: Chat.inbox.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        for f in files {
            let u = Chat.inbox.appendingPathComponent(f)
            let d = try? Data(contentsOf: u)
            try? fm.removeItem(at: u)
            guard let d, let m = InboxMessage.parse(d) else { NSLog("[Chat] inbox: %@ not understood", f); continue }
            DispatchQueue.main.async { self.apply(m) }
        }
    }

    private func apply(_ m: InboxMessage) {
        let t = Talk.shared.target
        let session = m.from.isEmpty ? (t?.name ?? "") : m.from
        switch m.op {
        case "remove":
            log.remove(m.id); items = log.items
        case "stop":                                                     // v28: `talkchat stop`
            Reader.shared.stop()
        case "audio":                                                    // v28: the clip and word marks of message m.id
            guard log.items.contains(where: { $0.id == m.id }) else { NSLog("[Chat] audio for unknown %@", m.id); return }
            log.update(m.id) { $0.audio = m.audio; $0.marks = m.marks.isEmpty ? nil : m.marks }; items = log.items
            if m.play { Reader.shared.enqueue(m.id) }
        case "image":
            let target = m.replace.flatMap { r in log.items.contains { $0.id == r } ? r : nil }
            if let r = target {
                log.update(r) { $0.kind = "image"; $0.image = m.image; $0.text = m.text; $0.time = Date() }
                items = log.items
            } else {
                var i = make(.claude, m.text, session: session, sid: m.sid, source: "talkchat", id: m.id)
                i.kind = "image"; i.image = m.image; put(i)
            }
        case "ask":
            var i = make(.claude, m.text, session: session, sid: m.sid, source: "talkchat", id: m.id)
            i.kind = "ask"; i.options = m.options; i.series = m.series; i.n = m.n; i.of = m.of
            put(i)
        default:
            put(make(.claude, m.text, session: session, sid: m.sid, source: "talkchat", id: m.id))
        }
        NSLog("[Chat] talkchat %@ %@", m.op, m.id)
    }

    // ------------------------------------------------------------ the list
    static func newID(_ p: String) -> String { p + String(UInt64(Date().timeIntervalSince1970 * 1000), radix: 36) + String(Int.random(in: 0..<36 * 36), radix: 36) }

    func make(_ who: ChatItem.Who, _ text: String, session: String, sid: String, source: String, sent: Bool = true, id: String? = nil) -> ChatItem {
        ChatItem(id: id ?? Chat.newID(who == .marko ? "u" : "m"), who: who, text: text, time: Date(), session: session, sid: sid, sent: sent, source: source)
    }

    func put(_ i: ChatItem) {
        if App.shot != nil { items.append(i); return }
        log.append(i); items = log.items
    }

    /// Marko's words went into the session
    func add(_ who: ChatItem.Who, _ text: String, target t: Target, sent: Bool, source: String = "voice") {
        put(make(who, text, session: t.name, sid: t.sid, source: source, sent: sent))
    }

    func clear() { log.clear(); items = [] }
    func remove(_ id: String) { log.remove(id); items = log.items }
    var openQuestion: ChatItem? { items.last { $0.isOpen } }

    // ------------------------------------------------------------ out: what Marko does in the messenger
    /// a typed line (Return): a lone letter answers the open question, anything else goes into the session as it is
    func typed(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if answerByLetter(t) { return }
        Talk.shared.sendLine(t, source: "typed")
    }

    /// "B" said or typed while a card is open
    func answerByLetter(_ text: String) -> Bool {
        guard let q = openQuestion, let o = q.options, let k = ChatMatch.letter(text, count: o.count) else { return false }
        answer(q.id, k); return true
    }

    func number(_ q: ChatItem) -> Int { q.n ?? (items.filter(\.isAsk).firstIndex { $0.id == q.id }.map { $0 + 1 } ?? 1) }

    func answer(_ id: String, _ k: Int) {
        guard let q = items.first(where: { $0.id == id }), q.isOpen, let o = q.options, k < o.count else { return }
        guard Talk.shared.target != nil else { Talk.shared.say("Choose the session under the title"); return }
        log.update(id) { $0.chosen = k; $0.answered = Date() }; items = log.items
        let head = "Decision" + (q.n.map { " \($0)" + (q.of.map { " of \($0)" } ?? "") } ?? "") + (q.series.map { " (\($0))" } ?? "")
        Talk.shared.sendLine(head + ": " + q.text + " → " + ChatItem.letters[k] + ": " + o[k], source: "answer")
    }

    func explainSimpler(_ q: ChatItem) {
        Talk.shared.sendLine("Explain question \(number(q)) more simply: " + q.text, source: "explain")
    }

    /// SHOW ME A PICTURE: the session draws it (free routes) and posts it with talkchat image --replace <id>
    func askPicture(about text: String) {
        guard let t = Talk.shared.target else { Talk.shared.say("Choose the session under the title"); return }
        var d = make(.claude, "drawing…", session: t.name, sid: t.sid, source: "talkchat", id: Chat.newID("d"))
        d.kind = "drawing"; put(d)
        let short = text.count > 600 ? String(text.prefix(600)) + "…" : text
        Talk.shared.sendLine("Explain with a picture: " + short + "\n(When it is ready: talkchat image --replace \(d.id) <file> \"caption\")", source: "picture")
    }

    /// a picture dropped on the messenger: kept, shown as his, its path told to the session
    func dropped(_ url: URL) {
        guard let t = Talk.shared.target else { Talk.shared.say("Choose the session under the title"); return }
        let dest = Chat.images.appendingPathComponent(Chat.newID("p") + "-" + url.lastPathComponent)
        try? FileManager.default.createDirectory(at: Chat.images, withIntermediateDirectories: true)
        guard (try? FileManager.default.copyItem(at: url, to: dest)) != nil else { Talk.shared.say("could not take \(url.lastPathComponent)"); return }
        var i = make(.marko, url.lastPathComponent, session: t.name, sid: t.sid, source: "dropped")
        i.kind = "image"; i.image = dest.path; put(i)
        Talk.shared.sendLine("Look at this picture: " + dest.path, source: "dropped", bubble: false)
    }

    var decisions: [DecisionSeries] { log.decisions }

    /// every series as Markdown in ~/Documents/Decisions/<series>.md
    func exportDecisions() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Decisions")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var written: [URL] = []
        for d in decisions { let s = d.series, list = d.items
            let u = dir.appendingPathComponent(ChatLog.fileName(s))
            if (try? ChatLog.markdown(series: s, list).write(to: u, atomically: true, encoding: .utf8)) != nil { written.append(u) }
        }
        exportNote = written.isEmpty ? "nothing answered yet" : "written: " + written.map(\.lastPathComponent).joined(separator: ", ") + " in Documents/Decisions"
        if !written.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(written) }
    }

    /// --preview: an example conversation, nothing written
    func preview(_ what: String) {
        let s = "mac1_14-12_(talk mode chat)", now = Date()
        func i(_ who: ChatItem.Who, _ text: String, _ ago: Double) -> ChatItem {
            ChatItem(id: Chat.newID("x"), who: who, text: text, time: now.addingTimeInterval(-ago), session: s, sid: "")
        }
        var answered = i(.claude, "Which mixing desk do we plan the concert on?", 400)
        answered.kind = "ask"; answered.options = ["CQ-12T", "SQ-5", "Avantis"]; answered.series = "Mixing Desk"; answered.n = 1; answered.of = 7; answered.chosen = 0
        var open = i(.claude, "Where do the vocal effects come from?", 60)
        open.kind = "ask"; open.options = ["The desk's own reverb", "A plugin on the Mac", "No effects at all"]; open.series = "Mixing Desk"; open.n = 2; open.of = 7
        var draw = i(.claude, "drawing…", 20); draw.kind = "drawing"
        showDecisions = what == "decisions"
        items = what == "empty" ? [] : [
            i(.marko, "How do I start a conversation with you from this window?", 600),
            i(.claude, "Press Space, ask, and press Space again. Or type below and press Return. I answer aloud, and my answer appears here.", 560),
            answered,
            i(.marko, "Decision 1 of 7 (Mixing Desk): Which mixing desk do we plan the concert on? → A: CQ-12T", 380),
            open,
            draw,
        ]
    }
}

// ---------------------------------------------------------------- the pictures
enum Pictures {
    static let cache = NSCache<NSString, NSImage>()
    static func image(_ path: String) -> NSImage? {
        if let i = cache.object(forKey: path as NSString) { return i }
        guard let i = NSImage(contentsOfFile: path) else { return nil }
        cache.setObject(i, forKey: path as NSString); return i
    }
}

/// a picture in a bubble: a click enlarges it, it can be dragged out to Finder
struct PictureView: View {
    let path: String
    var body: some View {
        if let img = Pictures.image(path) {
            Image(nsImage: img).resizable().scaledToFit()
                .frame(maxWidth: 320, maxHeight: 260)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
                .onTapGesture { Chat.shared.enlarged = path }
                .onDrag { NSItemProvider(contentsOf: URL(fileURLWithPath: path)) ?? NSItemProvider() }
                .help("Click to enlarge · drag to Finder")
                .accessibilityIdentifier("chat-picture")
        } else {
            Text("picture not found: " + (path as NSString).lastPathComponent).font(.system(size: 12)).foregroundStyle(Ink.amber)
        }
    }
}

// ---------------------------------------------------------------- the bubbles
struct Bubble: View {
    let item: ChatItem
    @ObservedObject var reader = Reader.shared
    @AppStorage(ChatScale.key) private var scale: Double = 1.0          // v29: − / + under the box
    static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"; return f }()
    static func when(_ d: Date) -> String { Calendar.current.isDateInToday(d) ? clock.string(from: d) : day.string(from: d) }

    /// v28 SAY AGAIN: read inside the app; a message without its clip gets one from `talkchat read <id>` (Speechify, word marks)
    static func readAgain(_ item: ChatItem) {
        if item.audio.map({ FileManager.default.fileExists(atPath: $0) }) == true { Reader.shared.playNow(item.id); return }
        guard !Reader.voiceOff else { Talk.shared.say("The voice engine is OFF: nothing is read aloud"); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/talkchat").path)
        p.arguments = ["read", item.id]
        do { try p.run() } catch { Talk.shared.say("talkchat read did not start") }
    }

    func small(_ icon: String, _ word: String, id: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 4) { Image(systemName: icon); Text(word) }.foregroundStyle(Ink.text).word(word.capitalized, id: id, action)
    }

    var inner: some View {
        let me = item.who == .marko
        return VStack(alignment: .leading, spacing: 8) {
            if item.kind == "image", let p = item.image { PictureView(path: p) }
            if item.kind == "drawing" {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("drawing…").foregroundStyle(Ink.dim) }
            } else if !item.text.isEmpty {
                if reader.playingID == item.id, let m = item.marks, !m.isEmpty {        // v28: lit like MA Reader Web while read
                    ReadingText(text: item.text, marks: m, time: reader.time, size: 15 * scale, base: Ink.text)
                        .accessibilityIdentifier("reading")
                } else {
                    Text(item.text).font(.system(size: 15 * scale)).foregroundStyle(Ink.text)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 13).fill(me ? Ink.amber.opacity(0.13) : Ink.card))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(me ? Ink.amber.opacity(0.45) : (reader.playingID == item.id ? Ink.orange : Ink.line),
                                                          lineWidth: reader.playingID == item.id ? 1.5 : 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(me ? "chat-marko" : "chat-claude")
        .accessibilityValue(item.text)
    }

    var body: some View {
        let me = item.who == .marko
        HStack(alignment: .bottom, spacing: 0) {
            if me { Spacer(minLength: 48) }
            VStack(alignment: me ? .trailing : .leading, spacing: 4) {
                inner
                HStack(spacing: 8) {
                    Text(me ? "YOU" : "CLAUDE").foregroundStyle(me ? Ink.amber : Ink.orange)
                    Text(Bubble.when(item.time)).foregroundStyle(Ink.dim)
                    if me && !item.sent { Text("typed, not sent").foregroundStyle(Ink.amber) }
                    if !me && item.kind == "drawing" { small("xmark", "REMOVE", id: "drawing-remove") { Chat.shared.remove(item.id) } }
                    if !me && item.kind != "drawing" && reader.playingID == item.id {      // v28: the reading's own controls
                        small("stop.fill", "STOP", id: "read-stop") { Reader.shared.stop() }
                        small("forward.end.fill", "SKIP", id: "read-skip") { Reader.shared.skip() }
                    } else if !me && item.kind != "drawing" {
                        if !item.text.isEmpty { small("speaker.wave.2.fill", "SAY AGAIN", id: "say-again") { Bubble.readAgain(item) } }
                        small("photo", "PICTURE", id: "picture") { Chat.shared.askPicture(about: item.text) }
                    }
                }
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 4)
            }
            if !me { Spacer(minLength: 48) }
        }
        .contextMenu {
            Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.text, forType: .string) }
            if !me { Button("Say Again") { Bubble.readAgain(item) } }
        }
    }
}

/// a question card: the series and number, the question, A-D; answered = one line
struct AskCard: View {
    let item: ChatItem
    @ObservedObject var chat = Chat.shared
    @AppStorage(ChatScale.key) private var scale: Double = 1.0          // v29

    var body: some View {
        if item.chosen != nil {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Ink.green)
                Text(item.answerLine).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .combine).accessibilityIdentifier("ask-answered")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(item.seriesLine.uppercased()).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(Ink.orange)
                    Spacer()
                    Text(Bubble.when(item.time)).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Ink.dim)
                }
                Text(item.text).font(.system(size: 17 * scale, weight: .semibold)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
                ForEach(Array((item.options ?? []).enumerated()), id: \.offset) { k, o in
                    HStack(alignment: .top, spacing: 10) {
                        Text(ChatItem.letters[k]).font(.system(size: 15, weight: .black, design: .rounded)).foregroundStyle(Ink.ground)
                            .frame(width: 26, height: 26).background(Circle().fill(Ink.orange))
                        Text(o).font(.system(size: 15 * scale)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 5).padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Ink.orange.opacity(0.07)))
                    .word("Answer " + ChatItem.letters[k], id: "answer-" + ChatItem.letters[k]) { chat.answer(item.id, k) }
                }
                HStack(spacing: 14) {
                    HStack(spacing: 4) { Image(systemName: "questionmark.circle"); Text("I DON'T UNDERSTAND") }
                        .word("I don't understand", id: "ask-explain") { chat.explainSimpler(item) }
                    HStack(spacing: 4) { Image(systemName: "photo"); Text("SHOW ME A PICTURE") }
                        .word("Show me a picture", id: "ask-picture") { chat.askPicture(about: item.text + " (" + (item.options ?? []).enumerated().map { ChatItem.letters[$0.offset] + ": " + $0.element }.joined(separator: "; ") + ")") }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(Ink.text)
                Text("Click a letter, or say or type just the letter.").font(.system(size: 11)).foregroundStyle(Ink.dim)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 13).fill(Ink.card))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Ink.orange.opacity(0.8), lineWidth: 1.5))
            .padding(.trailing, 30)
            .accessibilityIdentifier("ask-open")
        }
    }
}

// ---------------------------------------------------------------- typing
/// the box under the messenger: Return sends, Shift+Return is a new line, Esc leaves the box (then Space records again)
final class ChatTextView: NSTextView {
    var onSend: (String) -> Void = { _ in }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 36 || e.keyCode == 76 {
            if e.modifierFlags.contains(.shift) { insertNewlineIgnoringFieldEditor(nil); return }
            if hasMarkedText() { super.keyDown(with: e); return }               // v28: Return confirms a dead key / input method first
            let s = string; string = ""; didChangeText(); onSend(s); return
        }
        if e.keyCode == 53 { window?.makeFirstResponder(nil); return }
        super.keyDown(with: e)
    }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }     // v28: the first click into a background window types
    override func becomeFirstResponder() -> Bool { let ok = super.becomeFirstResponder(); if ok { Talk.shared.typingFocus = true }; return ok }
    override func resignFirstResponder() -> Bool { let ok = super.resignFirstResponder(); if ok { Talk.shared.typingFocus = false }; return ok }
}

struct TypingBox: NSViewRepresentable {
    @Binding var text: String
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TypingBox
        init(_ p: TypingBox) { parent = p }
        func textDidChange(_ n: Notification) { if let t = n.object as? NSTextView { parent.text = t.string } }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView(), tv = ChatTextView()
        tv.isRichText = false; tv.allowsUndo = true
        tv.font = .systemFont(ofSize: 15); tv.textColor = Ink.nsHex(0xECE8E4)                      // v29 COPPER
        tv.insertionPointColor = Ink.nsHex(0xE8A07A)
        tv.selectedTextAttributes = [.backgroundColor: Ink.nsHex(0xE8A07A).withAlphaComponent(0.35)]   // v26: no blue selection
        tv.drawsBackground = false; tv.textContainerInset = NSSize(width: 6, height: 7)
        tv.isAutomaticQuoteSubstitutionEnabled = false; tv.isAutomaticDashSubstitutionEnabled = false
        tv.autoresizingMask = [.width]; tv.isVerticallyResizable = true
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator
        tv.onSend = { Chat.shared.typed($0) }
        tv.setAccessibilityIdentifier("chat-input")
        sv.documentView = tv; sv.hasVerticalScroller = true; sv.drawsBackground = false; sv.borderType = .noBorder
        return sv
    }
    // v28: nothing here touches the text: v25 emptied the view whenever the binding was still empty, so words that came in
    // without textDidChange (dictation, marked text) were wiped on the next redraw. Return empties it itself (ChatTextView).
    func updateNSView(_ sv: NSScrollView, context: Context) {}
}

struct Composer: View {
    @ObservedObject var talk = Talk.shared
    @State private var text = ""
    var height: CGFloat = 62
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                TypingBox(text: $text).frame(height: height)
                if text.isEmpty {
                    Text("Type a message, or just A, B, C").font(.system(size: 15)).foregroundStyle(Ink.dim)
                        .padding(.horizontal, 11).padding(.vertical, 7).allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Ink.card))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(talk.typingFocus ? Ink.orange.opacity(0.85) : Ink.line, lineWidth: 1))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(talk.typingFocus ? "RETURN sends  ·  SHIFT+RETURN new line  ·  ESC leaves the box, then SPACE records"
                                      : "SPACE records  ·  click the box to type  ·  drop a picture on the conversation to send it")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("typing-rule")
                ScaleButtons()                                   // v30: "+" "−" right after the guide, plain text
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

/// v29 (Marko, 14.12.2026: "After that guide, put plus and minus. Plus is enlarging the font in the chat stream, and minus is
/// reducing."): 70 % to 250 % in steps of 10 %, kept between launches; ⌘+ and ⌘− do the same (the Talk menu)
enum ChatScale {
    static let key = "chatScale29"
    static let range = 0.7...2.5
    static var value: Double { let v = UserDefaults.standard.double(forKey: key); return v == 0 ? 1 : v }
    static func step(_ d: Int) {
        let v = (value * 10).rounded() / 10 + Double(d) * 0.1
        UserDefaults.standard.set(min(range.upperBound, max(range.lowerBound, (v * 10).rounded() / 10)), forKey: key)
    }
}

/// v30 (Marko, 14.12.2026: "plus and minus should be just font plus and minus, without looking like buttons, like a text ...
/// I don't have percentage in between"): two characters in the guide's own font, size and colour; copper under the pointer
struct ScaleKey: View {
    let s: String, label: String, id: String, d: Int
    @State private var hover = false
    var body: some View {
        Text(s).font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(hover ? Ink.orange : Ink.dim)
            .padding(.horizontal, 3)                                   // a slightly bigger target, nothing drawn
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture { ChatScale.step(d) }
            .axButton(label, id: id, value: String(format: "%.0f %%", ChatScale.value * 100)) { ChatScale.step(d) }
    }
}

struct ScaleButtons: View {
    @AppStorage(ChatScale.key) private var scale: Double = 1.0          // redraws the value read by Accessibility
    var body: some View {
        HStack(spacing: 6) {
            ScaleKey(s: "−", label: "Smaller chat text", id: "chat-smaller", d: -1)      // Marko: "Minus is always first, of course."
            ScaleKey(s: "+", label: "Bigger chat text", id: "chat-bigger", d: +1)
        }
        .help("Chat text size  ·  ⌘+ bigger  ·  ⌘− smaller")
    }
}

// ---------------------------------------------------------------- the pane
struct ChatPanel: View {
    @ObservedObject var chat = Chat.shared
    @State private var confirm = false
    @State private var dropping = false
    @AppStorage("composerHeight28") private var boxHeight: Double = 62        // v28: the divider above the box moves it

    func button(_ word: String, id: String, color: Color = Ink.grey, _ action: @escaping () -> Void) -> some View {
        Text(word).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(color).word(word.capitalized, id: id, action)
    }

    var head: some View {
        HStack(spacing: 12) {
            Text("Messenger").font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.dim)      // v28: proportional titles, no wide tracking
            Spacer()
            button("DECISIONS", id: "decisions", color: chat.showDecisions ? Ink.orange : Ink.grey) { chat.showDecisions.toggle(); chat.exportNote = "" }
            if !chat.items.isEmpty {
                button(confirm ? "CLEAR ALL? CLICK AGAIN" : "CLEAR", id: "chat-clear", color: confirm ? Ink.amber : Ink.grey) {
                    if confirm { chat.clear(); confirm = false }
                    else { confirm = true; DispatchQueue.main.asyncAfter(deadline: .now() + 4) { confirm = false } }
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 4)
    }

    func rows(_ list: [ChatItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(list.enumerated()), id: \.element.id) { n, item in
                if n == 0 || list[n - 1].session != item.session {
                    Text("— " + item.session + " —").font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Ink.dim).frame(maxWidth: .infinity)
                }
                Group { if item.isAsk { AskCard(item: item) } else { Bubble(item: item) } }.id(item.id)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 10)
    }

    var empty: some View {
        Text("Press Space and ask, or type below. Your words, the session's spoken answers, its pictures and its questions appear here.")
            .font(.system(size: 13)).foregroundStyle(Ink.dim).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true).padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var decisions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Decisions").font(.system(size: 18, weight: .semibold))
                Spacer()
                button("EXPORT AS MARKDOWN", id: "decisions-export", color: Ink.text) { chat.exportDecisions() }
                button("CLOSE", id: "decisions-close") { chat.showDecisions = false }
            }
            if !chat.exportNote.isEmpty { Text(chat.exportNote).font(.system(size: 12)).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true) }
            let all = chat.decisions
            if all.isEmpty { Text("No question answered yet.").foregroundStyle(Ink.dim) }
            ForEach(all) { s in
                VStack(alignment: .leading, spacing: 6) {
                    Text(s.series.uppercased()).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Ink.orange)
                    ForEach(s.items) { i in
                        Text(i.answerLine).font(.system(size: 14)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 6)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }

    var list: some View {
        Group {
            if chat.showDecisions {
                if App.shot != nil { decisions.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped() } else { ScrollView { decisions } }
            } else if chat.items.isEmpty { empty }
            else if App.shot != nil {                        // a scroll view draws nothing off screen: the newest, from the bottom
                rows(Array(chat.items.suffix(12))).frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .bottom).clipped()
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) { rows(chat.items) }
                        .onAppear { if let l = chat.items.last { proxy.scrollTo(l.id, anchor: .bottom) } }
                        .onChange(of: chat.items) { _ in
                            if let l = chat.items.last { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(l.id, anchor: .bottom) } }
                        }
                        // v29: the bubble being read comes into view (v28 left it half under the box)
                        .onReceive(Reader.shared.$playingID) { id in
                            if let id { DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .bottom) } } }
                        }
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            head
            list.frame(minHeight: 0, maxHeight: .infinity)          // v27: never taller than the window gives (it pushed the box out)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(dropping ? Ink.orange : .clear, lineWidth: 2))
                .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { providers in
                    for p in providers {
                        _ = p.loadObject(ofClass: URL.self) { u, _ in
                            if let u, NSImage(contentsOf: u) != nil { DispatchQueue.main.async { chat.dropped(u) } }
                        }
                    }
                    return true
                }
            SplitHandle(axis: .vertical, value: $boxHeight, range: 40...320, sign: -1, id: "divider-box")   // v28: drag up = taller box
            Composer(height: CGFloat(boxHeight))
        }
        .overlay {
            if let p = chat.enlarged, let img = Pictures.image(p) {
                ZStack {
                    Color.black.opacity(0.88)
                    Image(nsImage: img).resizable().scaledToFit().padding(20)
                        .onDrag { NSItemProvider(contentsOf: URL(fileURLWithPath: p)) ?? NSItemProvider() }
                    VStack { HStack { Spacer(); Text("CLOSE").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Ink.text)
                        .word("Close the picture", id: "picture-close") { chat.enlarged = nil } }; Spacer() }.padding(12)
                }
                .onTapGesture { chat.enlarged = nil }
            }
        }
        .accessibilityIdentifier("chat")
    }
}
