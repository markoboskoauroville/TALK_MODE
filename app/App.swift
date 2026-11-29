// Talk Mode (Mantra): push to talk with a Claude Code session. Press Space in the window, speak, press Space again: the
// words are written down and typed into the chosen session (iTerm2 `write text`, nothing comes to the front, no keystroke
// into any other app). One switch (v22), AUTO SEND: on = Return is pressed too; off = typed only. Escape cancels
// everything pending (v21). The window says where we are in one word big enough to read from three metres.
// `open -g talkmode://show|repeat|cancel`. "Say the Last Answer Again" (menu) plays the last answer (/speak/replay).
// Debug path (no window): TalkMode --list-sessions; --deliver <id> [--type-only] "text" (only into a throwaway session).
import AppKit
import Carbon
import SwiftUI

let VERSION = 22
let APP_NAME = "Talk Mode (Mantra)"

enum Ink {
    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
    static let ground = hex(0x0B0B0D)
    static let line = hex(0x2E2E33)
    static let text = hex(0xECECEC)
    static let dim = hex(0x8E8E96)
    static let green = hex(0x33D17A)
    static let grey = hex(0x7A8087)
    static let amber = hex(0xF0A030)
    static let red = hex(0xFF5A4F)
    static let violet = hex(0x9B8CFF)
    static let orange = hex(0xE8743B)

    /// v20: the same colours as plain sRGB NSColors for AppKit drawing (the menu bar band): an NSColor made from a SwiftUI Color
    /// was in the attributes when Talk Mode crashed in StatusBand.draw (24.11.2026, NSInvalidArgumentException, nil in the copy)
    static func nsHex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    static func ns(_ s: TalkState) -> NSColor {
        switch s {
        case .manual: return nsHex(0xFF5A4F)
        case .sending: return nsHex(0x9B8CFF)
        case .ready: return nsHex(0x7A8087)
        case .noMic, .noTarget: return nsHex(0xF0A030)
        }
    }

    static func of(_ s: TalkState) -> Color {
        switch s {
        case .manual: return red
        case .sending: return violet
        case .ready: return grey
        case .noMic, .noTarget: return amber
        }
    }
}

struct PressHover: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var hot = false
    func body(content: Content) -> some View {
        let on = hot && enabled
        content
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(on ? 0.12 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(on ? 0.55 : 0), lineWidth: 1))
            .animation(.easeOut(duration: 0.12), value: on)
            .onHover { inside in hot = inside
                if enabled { if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } } }
    }
}

extension View {
    func pressHover() -> some View { modifier(PressHover()) }
    func axButton(_ label: String, id: String, value: String? = nil, _ action: @escaping () -> Void) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
            .accessibilityValue(value ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
    /// a word that is a button: tap, hover highlight, Accessibility button
    func word(_ label: String, id: String, value: String? = nil, _ action: @escaping () -> Void) -> some View {
        self.pressHover().contentShape(Rectangle()).onTapGesture(perform: action).axButton(label, id: id, value: value, action)
    }
}

/// words laid out in rows that wrap: nothing is cut at the minimum width
struct Flow: Layout {
    var spacing: CGFloat = 12
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 800
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxW: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > w { y += row + 8; x = 0; row = 0 }
            x += s.width + spacing; row = max(row, s.height); maxW = max(maxW, x - spacing)
        }
        return CGSize(width: min(w, maxW), height: y + row)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > b.minX && x + s.width > b.maxX { y += row + 8; x = b.minX; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; row = max(row, s.height)
        }
    }
}

/// v11 (Marko, 15.11.2026: "a typical switch in the Mac OS ... looks like ellipse and inside is a small circle ... I want
/// to see them everywhere"): every on/off choice is the macOS switch (SwiftUI Toggle, .switch style = NSSwitch), its
/// name beside it, and under it what ON means now. MANTRA_MANIFEST modules/workflow-interface.md.
struct OnOff: View {
    let title: String
    let caption: String
    let id: String
    @Binding var isOn: Bool
    var tint: Color = Ink.green
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch).controlSize(.large).labelsHidden().tint(tint)
                .accessibilityLabel(title).accessibilityIdentifier(id)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .bold, design: .monospaced)).foregroundStyle(isOn ? Ink.text : Ink.grey)
                Text(caption).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle()).onTapGesture { isOn.toggle() }
            .accessibilityHidden(true)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct Hairline: View { var body: some View { Rectangle().fill(Ink.line).frame(height: 1) } }

/// a horizontal hairline that fills: the level of the microphone
struct Fill: View {
    let value: Double
    var color: Color = Ink.green
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Ink.line)
                Rectangle().fill(color).frame(width: g.size.width * max(0, min(1, value)))
            }
        }.frame(height: 1)
    }
}

/// the round number of a workflow step
struct StepNumber: View {
    let n: Int
    var body: some View {
        Text("\(n)").font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(Ink.text)
            .frame(width: 24, height: 24).overlay(Circle().stroke(Ink.dim, lineWidth: 1))
    }
}

struct Cell<V: View>: View {
    let label: String
    @ViewBuilder var value: V
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.dim)
            value.font(.system(size: 15, weight: .bold, design: .monospaced))
        }
    }
}

// ---------------------------------------------------------------- the window
struct TopRow: View {
    @AppStorage("onTop") private var onTop = false
    var body: some View {
        GeometryReader { tg in ZStack {
            if tg.size.width >= 520 {          // a narrow window has no room for the title between the words (the window is small, not cut)
            (Text("Talk Mode").fontWeight(.bold) + Text(" (Mantra)").fontWeight(.regular))
                .font(.system(size: 15)).foregroundStyle(Ink.text).frame(width: tg.size.width, height: tg.size.height) }
            HStack(spacing: 10) {
                Spacer().frame(width: 4)
                Text("ON").foregroundStyle(Ink.green)
                Text("OFF").foregroundStyle(Ink.grey).word("Off, quit Talk Mode", id: "off") { DispatchQueue.main.async { NSApp.terminate(nil) } }
                Spacer()
                Text("v\(VERSION)").foregroundStyle(Ink.dim)
                Text("TOP").foregroundStyle(onTop ? Ink.green : Ink.grey)
                    .word("Top", id: "top", value: onTop ? "on" : "off") { onTop.toggle(); TopRow.float(onTop) }
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.grey)
                    .frame(width: 22, height: 22)
                    .word("Close window", id: "close") { App.shared.window?.performClose(nil) }
            }
            .font(.system(size: 12, weight: .bold, design: .monospaced))
        } }
        .frame(height: 32)
        .onAppear { DispatchQueue.main.async { TopRow.float(onTop) } }
    }
    static func float(_ on: Bool) { App.shared.window?.level = on ? .floating : .normal; App.shared.enforceOneTitle()
    }
}

/// ① the sessions: a folder per device (newest activity first), inside each its sessions (newest first)
struct SessionPicker: View {
    @ObservedObject var talk: Talk

    func folderTitle(_ f: DeviceFolder) -> String {
        guard f.online else { return f.name + "  ·  offline" }
        let n = f.sessions.count
        return f.name + "  ·  " + String(n) + (n == 1 ? " session" : " sessions")
    }

    func rowTitle(_ s: Target) -> String {
        let mark = s.id == talk.target?.id ? "✓ " : ""
        let tail: String = s.deliverable ? (s.detail.isEmpty ? "" : "  ·  " + s.detail) : "  ·  " + s.reason
        return mark + s.name + "  ·  " + Roster.ago(s.active) + tail
    }

    var label: String {
        guard let t = talk.target else { return "CHOOSE THE SESSION" }
        return t.device + "  ›  " + t.name
    }

    var body: some View {
        Menu {
            ForEach(talk.folders) { (f: DeviceFolder) in
                Menu(folderTitle(f)) { folderItems(f) }
            }
            Divider()
            Button(talk.scanning ? "Looking for sessions…" : "Look for sessions again") { talk.refreshSessions() }
        } label: {
            Text(label).foregroundStyle(talk.target == nil ? Ink.amber : Ink.text)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel("Talk to session")
    }

    @ViewBuilder func folderItems(_ f: DeviceFolder) -> some View {
        if !f.note.isEmpty { Text(f.note) }
        ForEach(f.sessions) { (s: Target) in
            Button(rowTitle(s)) { talk.choose(s) }.disabled(!s.deliverable)
        }
    }
}

/// the one button of the take: RECORD, then STOP AND SEND (or STOP AND TYPE when AUTO SEND is off); CANCEL beside it
struct TakeButton: View {
    @ObservedObject var talk: Talk
    let size: CGFloat
    func control(_ word: String, color: Color, line: Color) -> some View {
        Text(word)
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 18).padding(.vertical, 6)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(line, lineWidth: 1))
            .fixedSize()
    }
    var body: some View {
        let stop = Typing.stopWord(submit: talk.shownAutoSend)
        let then = talk.shownAutoSend ? "send" : "type"
        VStack(spacing: 6) {
            Flow(spacing: 12) {
                control(talk.manual ? stop : "RECORD", color: talk.manual ? Ink.red : Ink.text, line: talk.manual ? Ink.red : Ink.dim)
                    .word(talk.manual ? stop.capitalized : "Record", id: "record") { talk.spacePressed() }
                if talk.cancellable {                  // v21: while there is something to cancel
                    control("CANCEL", color: Ink.amber, line: Ink.amber)
                        .word("Cancel", id: "cancel") { talk.cancelAll("button") }
                }
            }
            Text((talk.manual ? "SPACE  ·  stop and \(then)" : "SPACE  ·  record, Space again to \(then)") + (talk.cancellable ? "     ESC  ·  cancel" : ""))
                .font(.system(size: max(12, size * 0.45), weight: .semibold, design: .monospaced))
                .foregroundStyle(Ink.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// v8: the ENGINES panel: every engine of Voice to Text for the language, big enough for the camera; a click (or ↑ ↓ and
/// Return while the window is in front) makes it the engine of Voice to Text for that language. Esc closes.
struct EnginePanel: View {
    @ObservedObject var talk: Talk
    let size: CGFloat

    func sortWord(_ key: String, _ word: String) -> some View {
        Text(word).foregroundStyle(talk.engineSort == key ? Ink.green : Ink.grey)
            .word("Sort by \(word.lowercased())", id: "sort-\(key)", value: talk.engineSort == key ? "on" : "off") { talk.engineSort = key }
    }

    func row(_ r: EngineRow, _ i: Int) -> some View {
        let here = i == talk.engineCursor
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Text(r.selected ? "●" : "○").foregroundStyle(r.selected ? Ink.green : Ink.dim)
                Text(r.short).fontWeight(.heavy).foregroundStyle(r.available ? Ink.text : Ink.grey)
                Text(r.secs.map { String(format: "%.1f s", $0) } ?? "no time yet").foregroundStyle(Ink.dim)
                Text(String(repeating: "★", count: r.stars) + String(repeating: "☆", count: max(0, 5 - r.stars)))
                    .foregroundStyle(Ink.amber)
                if let q = r.quality { Text("\(q) %").foregroundStyle(Ink.dim) }
            }
            .font(.system(size: size, weight: .semibold, design: .rounded))
            Text((r.available ? r.credit : "no key or not installed on this Mac") + "  ·  " + r.route)
                .font(.system(size: max(12, size * 0.55), weight: .medium, design: .monospaced))
                .foregroundStyle(Ink.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, size * 1.2)
        }
        .padding(.vertical, 6).padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(r.selected ? Ink.green.opacity(0.12) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(here ? Ink.text.opacity(0.6) : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { talk.engineCursor = i; if r.available { talk.pickEngine(r.id) } }
        .axButton("\(r.short), \(r.selected ? "in use" : "not in use")", id: "engine-\(r.id)", value: r.credit) {
            if r.available { talk.pickEngine(r.id) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text("ENGINES · " + (talk.panelLang == "hr" ? "CROATIAN" : "ENGLISH"))
                    .font(.system(size: size * 1.2, weight: .black, design: .rounded)).fixedSize()
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    sortWord("best", "BEST"); Text("|").foregroundStyle(Ink.dim)
                    sortWord("stars", "STARS"); Text("|").foregroundStyle(Ink.dim)
                    sortWord("time", "TIME")
                }
                .font(.system(size: max(13, size * 0.6), weight: .bold, design: .monospaced)).fixedSize()
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.grey)
                    .frame(width: 24, height: 24).word("Close the engines", id: "engines-close") { talk.closeEngines() }
            }
            if !talk.engineNote.isEmpty {
                Text(talk.engineNote).font(.system(size: max(13, size * 0.6))).foregroundStyle(Ink.amber)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(Array(talk.engines.enumerated()), id: \.element.id) { (i: Int, r: EngineRow) in
                            row(r, i).id(r.id)
                        }
                    }
                }
                .onChange(of: talk.engineCursor) { c in
                    if talk.engines.indices.contains(c) { withAnimation { proxy.scrollTo(talk.engines[c].id) } }
                }
            }
            Text("↑ ↓ choose  ·  RETURN use it  ·  ESC close  ·  credit from this Mac's own records")
                .font(.system(size: max(11, size * 0.5), weight: .medium, design: .monospaced)).foregroundStyle(Ink.dim)
        }
        .padding(.horizontal, 22).padding(.vertical, 12)
        .background(Ink.ground)
    }
}

struct Root: View {
    @ObservedObject var talk = Talk.shared

    var body: some View {
        // v12: the whole window scrolls when the screen is too small for it (the bottom, the switches, is then one scroll away);
        // on every normal size the content fills the window exactly and nothing scrolls
        GeometryReader { win in
            ScrollView(.vertical, showsIndicators: false) {
                content.frame(minHeight: win.size.height)
            }
        }
        .background(Ink.ground)
        .foregroundStyle(Ink.text)
    }

    var content: some View {
        VStack(spacing: 0) {
            TopRow(); Hairline()
            // v20 (Marko, 24.11.2026: "In the main user interface in front, I want to see microphone and speak[er]"): the Mac's
            // default input with its live level and the default output; a click opens the picker, which sets them for the whole Mac
            SystemAudioLines(size: 15).padding(.horizontal, 18).padding(.vertical, 8)
            Hairline()
            GeometryReader { g in
                let big = max(20, min(g.size.width / 7.5, g.size.height / 3.4, 170))
                VStack(spacing: big * 0.22) {
                    Spacer(minLength: 0)
                    Text(talk.state.word)
                        .font(.system(size: big, weight: .black, design: .rounded))
                        .foregroundStyle(Ink.of(talk.state))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.2)
                        .frame(maxHeight: max(40, g.size.height * 0.5))
                        .accessibilityIdentifier("state")
                    Text(talk.state.hint)
                        .font(.system(size: max(12, big * 0.13), weight: .medium)).foregroundStyle(Ink.dim)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("state-hint")
                    TakeButton(talk: talk, size: max(12, big * 0.2))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, g.size.width < 500 ? 10 : 28)
                .frame(width: g.size.width, height: g.size.height)
                .opacity(talk.enginesOpen ? 0 : 1)
                .overlay { if talk.enginesOpen { EnginePanel(talk: talk, size: max(17, big * 0.17)).frame(width: g.size.width, height: g.size.height) } }
            }
            .frame(minHeight: 150, maxHeight: .infinity)
            Hairline()
            steps.padding(.horizontal, 18).padding(.vertical, 12)
        }
        .background(Ink.ground)
        .foregroundStyle(Ink.text)
    }

    /// ① the session, ② the one switch (v22)
    var steps: some View {
        VStack(alignment: .leading, spacing: 12) {
            Flow(spacing: 30) {
                HStack(spacing: 8) {
                    StepNumber(n: 1)
                    Cell(label: "TALK TO") { SessionPicker(talk: talk) }
                }
                HStack(spacing: 8) {
                    StepNumber(n: 2)
                    OnOff(title: "AUTO SEND", caption: "on: typed and sent  ·  off: typed only, you press Return",
                          id: "auto-send", isOn: Binding(get: { talk.shownAutoSend }, set: { talk.autoSend = $0 }))
                }
            }
            if !talk.note.isEmpty {
                Text(talk.note).font(.system(size: 13)).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("note")
            }
        }
    }
}

// ---------------------------------------------------------------- the app
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    static let shared = App()
    /// --preview <state> --shot <file.png> [--size WxH]: the window drawn off screen into a picture, then the app quits
    static let shot: String? = CommandLine.arguments.firstIndex(of: "--shot").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
    var window: NSWindow?
    private var status: NSStatusItem?
    private var activity: NSObjectProtocol?
    private var observer: Any?
    private var spaceMonitor: Any?

    func applicationWillFinishLaunching(_ n: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        mainMenu()
        if App.shot == nil { makeStatusItem() }
        makeWindow()
        if let i = CommandLine.arguments.firstIndex(of: "--preview") {      // the window alone, for a screenshot: no ears, no sessions
            let a = CommandLine.arguments
            let sw = a.firstIndex(of: "--auto-send").flatMap { $0 + 1 < a.count ? a[$0 + 1] == "on" : nil }
            Talk.shared.preview(i + 1 < a.count ? a[i + 1] : "ready", autoSend: sw)
            if let j = a.firstIndex(of: "--size"), j + 1 < a.count {
                let p = a[j + 1].split(separator: "x").compactMap { Double($0) }
                if p.count == 2 { window?.setContentSize(NSSize(width: p[0], height: p[1])) }
            }
            if let path = App.shot {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard let v = self.window?.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(1) }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    print("shot \(path)"); exit(0)
                }
            }
            return
        }
        // a take goes on with the window behind others (no App Nap)
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "recording for Marko")
        Talk.shared.start()
        // v6: Space records and sends, only while this window is in front (a local monitor never sees other apps' keys)
        spaceMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if Talk.shared.enginesOpen, NSApp.isActive, self?.window?.isKeyWindow == true,
               e.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                switch e.keyCode {
                case 126: Talk.shared.moveEngineCursor(-1); return nil      // ↑
                case 125: Talk.shared.moveEngineCursor(1); return nil       // ↓
                case 36, 76: Talk.shared.pickAtCursor(); return nil          // Return
                case 53: Talk.shared.closeEngines(); return nil              // Esc
                default: break
                }
            }
            guard e.keyCode == 49, !e.isARepeat,
                  e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  NSApp.isActive, let w = self?.window, w.isKeyWindow, !(w.firstResponder is NSTextView) else { return e }
            Talk.shared.spacePressed()
            return nil
        }
        observer = Talk.shared.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.refreshStatusItem() } }
        Updater.checkAtStart()
    }

    @objc func handleURL(_ e: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = e.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue, let u = URL(string: s) else { return }
        let what = (u.host ?? u.path).lowercased()
        switch what {
        case "repeat": Talk.shared.repeatLast()
        case "cancel": Talk.shared.cancelAll("url")
        case "show": showWindow()
        default: NSLog("[Talk] unknown url %@", s)
        }
    }

    func makeWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = APP_NAME
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.tabbingMode = .disallowed
        w.collectionBehavior.insert(.fullScreenPrimary)
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.backgroundColor = NSColor(red: 0.043, green: 0.043, blue: 0.051, alpha: 1)
        w.contentMinSize = NSSize(width: 360, height: 240)
        let host = NSHostingView(rootView: Root())
        host.sizingOptions = []            // v13: the content never dictates the window's size or minimum (it jumped and would not shrink)
        w.contentView = host
        w.delegate = self
        window = w
        enforceOneTitle(w)
        if App.shot != nil {                       // --shot: drawn off every screen, nothing comes to the front
            w.setFrameOrigin(NSPoint(x: -20000, y: -20000)); w.orderFront(nil)
        } else {
            if !w.setFrameUsingName("TalkModeMain13") { w.center() }       // v13: a standard window: AppKit's own autosave and constrainFrameRect
            w.setFrameAutosaveName("TalkModeMain13")
            w.makeKeyAndOrderFront(nil)
        }
        DispatchQueue.main.async { self.enforceOneTitle(w) }
    }

    func showWindow() {
        if window == nil { makeWindow() }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// ONE TITLE ONLY (Marko 15.11.2026). The app draws its own title (TopRow); the system title stays hidden in every
    /// state: creation, key, resize, full screen, TOP. MANTRA_MANIFEST modules/one-title-only.md.
    func enforceOneTitle(_ w: NSWindow? = nil) {
        guard let w = w ?? window else { return }
        w.title = APP_NAME
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        func walk(_ v: NSView) {
            if v === w.contentView { return }
            if let t = v as? NSTextField, t.stringValue == APP_NAME { t.isHidden = true; t.alphaValue = 0 }
            v.subviews.forEach(walk)
        }
        if let frame = w.contentView?.superview { walk(frame) }
    }
    func windowDidBecomeKey(_ n: Notification) { enforceOneTitle() }
    func windowDidResignKey(_ n: Notification) { enforceOneTitle() }
    func windowDidResize(_ n: Notification) { enforceOneTitle() }
    func windowDidEndLiveResize(_ n: Notification) { enforceOneTitle() }
    func windowDidEnterFullScreen(_ n: Notification) { enforceOneTitle() }
    func windowDidExitFullScreen(_ n: Notification) { enforceOneTitle() }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }   // ✕ closes the window, listening goes on
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return true }

    // ------------------------------------------------------------ the menu bar item
    private let band = StatusBand(frame: .zero)
    private func makeStatusItem() {
        // v16: always present, next to Voice to Text's display: autosaveName + a preferred position right beside its slot (0)
        let key = "NSStatusItem Preferred Position TalkModeBar"
        if UserDefaults.standard.object(forKey: key) == nil { UserDefaults.standard.set(1, forKey: key) }
        let s = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        s.autosaveName = "TalkModeBar"
        let m = NSMenu(); m.delegate = self
        s.menu = m
        s.button?.setAccessibilityLabel("Talk Mode (Mantra) status")
        s.button?.addSubview(band)
        status = s
        HoverCard.attach(to: s) { [weak self] in self?.hoverContent() ?? HoverCard.Content(name: "Talk Mode (Mantra)", what: "", state: "") }
        refreshStatusItem()
    }

    /// the hover card (kit menubar-hover): what it is, the state, what it is doing now
    func hoverContent() -> HoverCard.Content {
        let t = Talk.shared
        var lines = ["Auto send: " + (t.autoSend ? "ON, a take is sent" : "OFF, typed only")]
        let live = SystemAudioLive.shared
        lines.append("Microphone: " + (live.input?.name ?? "none") + (live.inputWarning.isEmpty ? "" : " · " + live.inputWarning))
        lines.append("Speaker: " + (live.output?.name ?? "none"))
        return HoverCard.Content(name: "Talk Mode (Mantra)", what: "Talk to a Claude session by voice",
                                 state: t.state.word, stateColor: Ink.ns(t.state), lines: lines)
    }

    /// the one-word state with the live VU meter, the same words and colours as the window
    func refreshStatusItem() {
        let t = Talk.shared
        band.word = t.state.word
        band.wordColor = Ink.ns(t.state)
        band.meterDB = t.state == .manual ? t.levelDB : nil
        guard let s = status, let button = s.button else { return }
        let w = band.wantedWidth
        if abs(s.length - (w + 6)) > 0.5 { s.length = w + 6 }
        let h = max(18, button.bounds.height - 4)
        band.frame = NSRect(x: 3, y: (button.bounds.height - h) / 2, width: w, height: h)
        button.toolTip = t.state.hint
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        let t = Talk.shared
        m.removeAllItems()
        m.addItem(withTitle: t.state.word, action: nil, keyEquivalent: "")
        m.addItem(.separator())
        let rec = NSMenuItem(title: t.manual ? Typing.stopWord(submit: t.autoSend).capitalized : "Record (Space in the window)", action: #selector(menuSpace), keyEquivalent: "")
        rec.target = self; m.addItem(rec)
        let cancel = NSMenuItem(title: "Cancel (Esc)", action: t.cancellable ? #selector(menuCancel) : nil, keyEquivalent: "")
        cancel.target = self; m.addItem(cancel)
        let eng = NSMenuItem(title: "Engines… (Voice to Text)", action: #selector(menuEngines), keyEquivalent: ""); eng.target = self; m.addItem(eng)
        let again = NSMenuItem(title: "Say the Last Answer Again", action: #selector(menuRepeat), keyEquivalent: ""); again.target = self; m.addItem(again)
        m.addItem(.separator())
        let ses = NSMenuItem(title: "Talk To", action: nil, keyEquivalent: ""), sm = NSMenu()
        for f in t.folders {
            let fi = NSMenuItem(title: f.name + "  ·  " + (f.online ? "\(f.sessions.count)" : "offline"), action: nil, keyEquivalent: ""), fm = NSMenu()
            if !f.note.isEmpty { fm.addItem(withTitle: f.note, action: nil, keyEquivalent: "") }
            for s in f.sessions {
                let i = NSMenuItem(title: s.name + "  ·  " + Roster.ago(s.active) + (s.deliverable ? "" : "  ·  " + s.reason),
                                   action: s.deliverable ? #selector(menuSession(_:)) : nil, keyEquivalent: "")
                i.target = self; i.representedObject = s.id; i.state = s.id == t.target?.id ? .on : .off; fm.addItem(i)
            }
            fi.submenu = fm; sm.addItem(fi)
        }
        ses.submenu = sm; m.addItem(ses)
        // v20: the kit's pickers: they set the Mac's default input and output (Talk Mode follows the default input)
        let live = SystemAudioLive.shared
        let mic = NSMenuItem(title: "Microphone · " + (live.input?.name ?? "none"), action: nil, keyEquivalent: "")
        mic.submenu = SystemAudio.menu(input: true); m.addItem(mic)
        let spk = NSMenuItem(title: "Speaker · " + (live.output?.name ?? "none"), action: nil, keyEquivalent: "")
        spk.submenu = SystemAudio.menu(input: false); m.addItem(spk)
        m.addItem(withTitle: "Language: " + (t.lang == "auto" ? "Auto" : t.lang.uppercased()) + " (set in Voice to Text)", action: nil, keyEquivalent: "")
        m.addItem(.separator())
        let show = NSMenuItem(title: "Show Window", action: #selector(menuShow), keyEquivalent: ""); show.target = self; m.addItem(show)
        m.addItem(withTitle: "Quit \(APP_NAME)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        t.refreshSessions()
    }

    @objc func menuSpace() { Talk.shared.spacePressed() }
    @objc func menuCancel() { Talk.shared.cancelAll("menu") }
    @objc func menuEngines() { showWindow(); Talk.shared.openEngines() }
    @objc func menuRepeat() { Talk.shared.repeatLast() }
    @objc func menuShow() { showWindow() }
    @objc func menuSession(_ i: NSMenuItem) {
        if let id = i.representedObject as? String, let s = Talk.shared.folders.flatMap(\.sessions).first(where: { $0.id == id }) { Talk.shared.choose(s) }
    }
    private func mainMenu() {
        let m = NSMenu()
        let appItem = NSMenuItem(), appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit \(APP_NAME)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; m.addItem(appItem)
        let talkItem = NSMenuItem(), talkMenu = NSMenu(title: "Talk")
        let r = NSMenuItem(title: "Say the Last Answer Again", action: #selector(menuRepeat), keyEquivalent: "r")
        r.target = self; talkMenu.addItem(r)
        talkItem.submenu = talkMenu; m.addItem(talkItem)
        NSApp.mainMenu = m
    }
}

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--list-sessions") {
            let all = Roster.scan()
            for f in all {
                print("\(f.name)  [\(f.online ? "online" : "offline")]\(f.note.isEmpty ? "" : "  " + f.note)")
                for s in f.sessions {
                    print("    \(s.deliverable ? " " : "x") \(s.name)  ·  \(Roster.ago(s.active))  ·  \(s.detail)  ·  id \(s.id)\(s.deliverable ? "" : "  ·  " + s.reason)")
                }
            }
            if let d = Roster.pickDefault(all) { print("default: \(d.device) › \(d.name)") }
            exit(0)
        }
        if let i = args.firstIndex(of: "--deliver"), i + 1 < args.count {     // --deliver <target id> [--type-only] "text"
            guard let t = Roster.scan().flatMap(\.sessions).first(where: { $0.id == args[i + 1] }) else { print("no such target"); exit(1) }
            let submit = !args.contains("--type-only")
            let (ok, why) = Deliver.send(args.last ?? "", to: t, submit: submit)
            print(ok ? "\(submit ? "sent" : "typed, not sent,") to \(t.device) › \(t.name)" : "NOT delivered: \(why)"); exit(ok ? 0 : 1)
        }
        if args.contains("--escape-check") {      // v21: can Escape be taken as a global key on this Mac? Taken and given back at once
            _ = NSApplication.shared
            EscapeKey.shared.set(true)
            let ok = EscapeKey.shared.armed, st = EscapeKey.shared.lastStatus
            EscapeKey.shared.set(false)
            print("escape key: register \(ok ? "ok" : "FAILED") (status \(st)), released \(!EscapeKey.shared.armed)"); exit(ok ? 0 : 1)
        }
        if args.contains("--list-mics") {
            // v20: Talk Mode listens to the Mac's default input (*); a virtual one or a camera is refused (the reason is printed)
            let cur = SystemAudio.defaultID(input: true)
            for d in SystemAudio.list(input: true) { print("\(d.id == cur ? "*" : " ") \(d.name)\t\(d.uid)\(d.virtual ? "\tvirtual" : "")") }
            let why = Devices.unusable(Devices.systemDefault())
            print(why.isEmpty ? "listens to the default input" : "refused: " + why)
            exit(0)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(args.contains("--shot") ? .accessory : .regular)
        app.delegate = App.shared
        app.run()
    }
}
