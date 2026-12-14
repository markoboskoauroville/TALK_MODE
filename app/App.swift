// Talk Mode (Mantra): push to talk with a Claude Code session. Press Space in the window, speak, press Space again: the
// words are written down and typed into the chosen session (iTerm2 `write text`, nothing comes to the front, no keystroke
// into any other app). One switch (v22), AUTO SEND: on = Return is pressed too; off = typed only. Escape cancels
// everything pending (v21). v23: the session under the title, the microphone and speaker in the settings (gear) and they stay
// as chosen (Keeper.swift); the bottom is a status line. The window says where we are in one word big enough to read from three metres.
// `open -g talkmode://show|repeat|cancel`. "Say the Last Answer Again" (menu) plays the last answer (/speak/replay).
// Debug path (no window): TalkMode --list-sessions; --deliver <id> [--type-only] "text" (only into a throwaway session).
import AppKit
import Carbon
import SwiftUI

let VERSION = 30
let APP_NAME = "Talk Mode (Mantra)"

enum Ink {
    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
    // v26 WARM (Marko, 14.12.2026: "make everything in orange color, not blue. I want warm palettes to relax my eyes"): warm
    // off-white on warm dark grey, orange and amber accents, no blue; green and red only for good and bad states
    // v29 COPPER (Marko, 14.12.2026: "From now on, Copper is our design language"; MANTRA_MANIFEST modules/copper-design-language.md):
    // charcoal ground, dark panels, copper accent, off-white text, light grey labels, red only for errors and the recording
    static let ground = hex(0x151517)       // charcoal (--bg)
    static let card = hex(0x252528)         // panels, cards and bubbles (--panel), a hairline border
    static let line = hex(0x3A3A3F)
    static let text = hex(0xECE8E4)
    static let dim = hex(0x9A9CA0)
    static let green = hex(0x33D17A)
    static let grey = hex(0x8A8C90)
    static let amber = hex(0xF2C0A2)        // copper light (--accent-2)
    static let red = hex(0xFF4A3A)
    static let violet = hex(0xF2C0A2)      // THINKING: copper light (was violet before v26; the name stays for the code)
    static let orange = hex(0xE8A07A)      // COPPER, the accent (the name stays for the code)

    /// v20: the same colours as plain sRGB NSColors for AppKit drawing (the menu bar band): an NSColor made from a SwiftUI Color
    /// was in the attributes when Talk Mode crashed in StatusBand.draw (24.11.2026, NSInvalidArgumentException, nil in the copy)
    static func nsHex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    static func ns(_ s: TalkState) -> NSColor {
        switch s {
        case .manual: return nsHex(0xFF4A3A)
        case .sending, .waiting: return nsHex(0xF2C0A2)
        case .replying: return nsHex(0xE8A07A)
        case .ready: return nsHex(0x8A8C90)
        case .noMic, .noTarget: return nsHex(0xF2C0A2)
        }
    }

    static func of(_ s: TalkState) -> Color {
        switch s {
        case .manual: return red
        case .sending, .waiting: return violet
        case .replying: return orange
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
            .background(RoundedRectangle(cornerRadius: 5).fill(Ink.text.opacity(on ? 0.12 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Ink.text.opacity(on ? 0.55 : 0), lineWidth: 1))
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
    var tint: Color = Ink.orange          // v26 warm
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
    }                      // the caption wraps in a narrow window (a fixed width pushed the gear off the edge in v23)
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

/// the live level of the microphone (read only)
struct MicLevel: View {
    @ObservedObject var live = SystemAudioLive.shared
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(Ink.text.opacity(0.15))
                if live.levelActive, live.levelDB > -60 {
                    let d = live.levelDB
                    RoundedRectangle(cornerRadius: 2).fill(d > -3 ? Color.red : d > -12 ? Color.orange : Ink.green)
                        .frame(width: g.size.width * CGFloat(max(0, min(1, (d + 60) / 60))))
                }
            }
        }
        .frame(width: 80, height: 5)
        .accessibilityIdentifier("system-input-level")
        .accessibilityValue(live.levelActive ? String(format: "%.0f dB", live.levelDB) : "not measured")
    }
}

// ---------------------------------------------------------------- the window
struct TopRow: View {
    @AppStorage("onTop") private var onTop = false
    @ObservedObject var talk = Talk.shared
    var body: some View {
        GeometryReader { tg in ZStack {
            if tg.size.width >= 520 {          // a narrow window has no room for the title between the words (the window is small, not cut)
            (Text("Talk Mode").fontWeight(.semibold) + Text(" (Mantra)").fontWeight(.regular))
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
                Image(systemName: "gearshape.fill").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(talk.settingsOpen ? Ink.orange : Ink.text)
                    .frame(width: 26, height: 26)
                    .word("Settings", id: "settings", value: talk.settingsOpen ? "open" : "closed") { talk.toggleSettings() }
            }
            .font(.system(size: 12, weight: .bold, design: .monospaced))
        } }
        .frame(height: 32)
        .onAppear { DispatchQueue.main.async { TopRow.float(onTop) } }
    }
    static func float(_ on: Bool) { App.shared.window?.level = on ? .floating : .normal; App.shared.enforceOneTitle()
    }
}

/// the session he talks to, under the title: the whole name, a click opens every session by device
struct SessionPicker: View {
    @ObservedObject var talk: Talk
    @State private var hot = false

    var body: some View {
        VStack(spacing: 3) {
            Text("TALKING TO" + (talk.target.map { "  ·  " + $0.device } ?? ""))
                .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.dim)
            (Text(talk.target?.name ?? "CHOOSE THE SESSION").foregroundColor(talk.target == nil ? Ink.amber : Ink.text)
             + Text("  ▾").foregroundColor(Ink.dim))
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Ink.text.opacity(hot ? 0.12 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(talk.target == nil ? Ink.amber : Ink.text.opacity(hot ? 0.55 : 0.25), lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { inside in hot = inside; if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
        .onTapGesture { App.shared.popSessions() }
        .axButton("Talk to session", id: "session", value: talk.target?.name ?? "none") { App.shared.popSessions() }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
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

/// one engine as Voice to Text's own card (app/EngineCards.swift, the same file as there)
struct EngineCardView: NSViewRepresentable {
    let id: String, lang: String, name: String, tag: String, sub: String
    let usable: Bool, chosen: Bool
    let pick: () -> Void
    func makeNSView(context: Context) -> NSView {
        let box = NSView(), card = EngineCard(id: id, lang: lang)
        box.addSubview(card)
        NSLayoutConstraint.activate([card.leadingAnchor.constraint(equalTo: box.leadingAnchor), card.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                                     card.topAnchor.constraint(equalTo: box.topAnchor)])
        return box
    }
    func updateNSView(_ box: NSView, context: Context) {
        guard let card = box.subviews.first as? EngineCard else { return }
        card.name = name; card.pct = tag; card.sub = sub; card.usable = usable; card.chosen = chosen
        card.toolTip = name + " " + tag + "\n" + sub
        card.onPick = { _, _ in pick() }
    }
}

struct ColumnHeadView: NSViewRepresentable {
    let letter: String, engine: String, tag: String
    func makeNSView(context: Context) -> NSView {
        let box = NSView(), head = ColumnHead(frame: .zero)
        box.addSubview(head)
        NSLayoutConstraint.activate([head.leadingAnchor.constraint(equalTo: box.leadingAnchor), head.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                                     head.topAnchor.constraint(equalTo: box.topAnchor)])
        return box
    }
    func updateNSView(_ box: NSView, context: Context) {
        guard let head = box.subviews.first as? ColumnHead else { return }
        head.letter = letter; head.engine = engine; head.pct = tag; head.needsDisplay = true
    }
}

/// the ENGINE section of the settings: the next take's engine, the last take's real one, and Voice to Text's two columns
struct EngineSection: View {
    @ObservedObject var talk: Talk
    static let muted = Color(nsColor: Host.muted)

    func column(_ lang: String, _ letter: String, _ title: String) -> some View {
        let chosen = talk.engines.first { lang == "hr" ? $0.chosenHR : $0.chosenEN }
        let head = chosen.map { lang == "hr" ? $0.hr : $0.en }
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(EngineSection.muted)
            ColumnHeadView(letter: letter, engine: head?.name ?? "", tag: head?.tag ?? "").frame(height: 38).padding(.bottom, 4)
            ForEach(talk.engines) { (e: VoxEngine) in
                let c = lang == "hr" ? e.hr : e.en
                EngineCardView(id: e.id, lang: lang, name: c.name, tag: c.tag, sub: e.sub, usable: e.usable,
                               chosen: lang == "hr" ? e.chosenHR : e.chosenEN) { talk.pickEngine(e.id, lang: lang) }
                    .frame(height: EngineCard.H)
            }
        }
        .frame(maxWidth: .infinity)
    }

    func fact(_ title: String, _ text: String, color: Color = Ink.text, id: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Ink.dim)
            Text(text).font(.system(size: 15, weight: .bold)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id)
        }
    }

    var languageWord: String { talk.lang == "hr" ? "Croatian" : talk.lang == "en" ? "English" : "Auto (Croatian and English)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ENGINE  ·  Vox to Txt").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Ink.dim)
            fact("NEXT TAKE  ·  " + languageWord.uppercased(),
                 talk.voxUp ? talk.nextEngine : "Vox to Txt is not answering: its own program is tried with \(talk.nextEngine), then MANTRA_VOICE Whisper",
                 color: talk.voxUp ? Ink.text : Ink.amber, id: "engine-next")
            if let t = talk.lastEngine {
                fact("LAST TAKE  ·  " + t.time.formatted(date: .abbreviated, time: .shortened),
                     t.line + (t.warning.isEmpty ? "" : "\n" + t.warning), color: t.warning.isEmpty ? Ink.text : Ink.amber, id: "engine-last")
            } else {
                fact("LAST TAKE", "none yet", color: Ink.dim, id: "engine-last")
            }
            if talk.lang == "auto" {
                Text("Auto has its own engine, chosen in Vox to Txt.").font(.system(size: 12)).foregroundStyle(Ink.amber)
            }
            if !talk.engineNote.isEmpty { Text(talk.engineNote).font(.system(size: 12)).foregroundStyle(Ink.amber) }
            if !talk.engines.isEmpty {
                HStack(alignment: .top, spacing: 14) {
                    column("hr", "H", "Croatian")
                    column("en", "E", "English")
                }
                .disabled(!talk.voxUp)
            }
            Text("The language is Vox to Txt's. A card chosen here is chosen in Vox to Txt too.")
                .font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// the gear: the microphone and the speaker (they stay as chosen), and the transcription engine
struct SettingsPanel: View {
    @ObservedObject var talk: Talk
    @ObservedObject var keeper = Keeper.shared

    func group(_ title: String, _ list: [SystemAudio.Device], _ choice: DeviceChoice, input: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Ink.dim)
            ForEach(list) { (d: SystemAudio.Device) in row(d, chosen: d.uid == choice.uid, input: input) }
            if let u = choice.uid, !list.contains(where: { $0.uid == u }) {
                Text("●  \(choice.name)  ·  unplugged, comes back by itself").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Ink.amber).padding(.horizontal, 10).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func row(_ d: SystemAudio.Device, chosen: Bool, input: Bool) -> some View {
        HStack(spacing: 10) {
            Text(chosen ? "●" : "○").foregroundStyle(chosen ? Ink.orange : Ink.dim)
            Text(d.name).fontWeight(chosen ? .bold : .regular).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 15))
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(chosen ? Ink.orange.opacity(0.12) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { keeper.pick(d, input: input) }
        .axButton(d.name, id: (input ? "mic-" : "speaker-") + d.uid, value: chosen ? "chosen" : "") { keeper.pick(d, input: input) }
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("SETTINGS").font(.system(size: 22, weight: .black, design: .rounded))
                Spacer()
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.grey)
                    .frame(width: 24, height: 24).word("Close the settings", id: "settings-close") { talk.toggleSettings() }
            }
            HStack(alignment: .top, spacing: 14) {
                group("MICROPHONE", keeper.inputs, keeper.input, input: true)
                group("SPEAKER", keeper.outputs, keeper.output, input: false)
            }
            Text("These are the Mac's own input and output, so the spoken answers and other apps use them too. What you choose stays while Talk Mode runs: plugging something in does not change it.")
                .font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            Hairline()
            EngineSection(talk: talk)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .frame(maxWidth: 860, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        Group {
            if App.shot != nil { content.frame(maxHeight: .infinity, alignment: .top) }      // a scroll view draws nothing off screen
            else { ScrollView { content } }
        }
        .background(Ink.ground)
    }
}

/// the bottom: which microphone and speaker are in use (read only; they are chosen under the gear)
struct StatusLine: View {
    @ObservedObject var keeper = Keeper.shared
    @ObservedObject var live = SystemAudioLive.shared

    func part(_ title: String, _ name: String, _ warn: String, id: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Ink.dim).fixedSize()
            Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id)
            if title == "MIC" { MicLevel() }
            if !warn.isEmpty { Text(warn).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id + "-warning") }
        }
    }

    var body: some View {
        let shot = App.shot != nil
        let mic = shot ? keeper.input.name : live.input?.name ?? "none"
        let spk = shot ? keeper.output.name : live.output?.name ?? "none"
        let micWarn = shot ? "" : [live.inputWarning, keeper.inputNote].filter { !$0.isEmpty }.joined(separator: " · ")
        let spkWarn = shot ? "" : [live.outputWarning, keeper.outputNote].filter { !$0.isEmpty }.joined(separator: " · ")
        Flow(spacing: 26) {
            part("MIC", mic, micWarn, id: "system-input")
            part("SPEAKER", spk, spkWarn, id: "system-output")
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .frame(maxWidth: .infinity)
    }
}

struct Root: View {
    @ObservedObject var talk = Talk.shared
    @AppStorage("leftPaneWidth28") private var leftWidth: Double = 400        // v28: the divider between the panes moves it

    var body: some View {
        GeometryReader { win in
            if talk.settingsOpen {                         // the settings take the whole window under the title row
                VStack(spacing: 0) { TopRow(); Hairline(); SettingsPanel(talk: talk) }
                    .frame(width: win.size.width, height: win.size.height, alignment: .top)
            } else {
                // v25: no outer scroll view any more: the chat scrolls by itself and fills what the window has
                content(width: win.size.width, height: win.size.height)
                    .frame(width: win.size.width, height: win.size.height, alignment: .top)
            }
        }
        .background(ZStack { Ink.ground; Honeycomb(tint: Ink.text, strength: 0.05) })      // v28: the soft honeycomb (kits/honeycomb)
        .foregroundStyle(Ink.text)
        .tint(Ink.orange)                    // v26: no system blue anywhere (switches, spinners, focus)
    }

    /// the big word, its hint and the take's button
    var stateArea: some View {
        GeometryReader { g in
            let big = max(20, min(g.size.width / 7.5, g.size.height / 3.0, 150))
            VStack(spacing: big * 0.18) {
                Spacer(minLength: 0)
                Text(talk.state.word)
                    .font(.system(size: big, weight: .black, design: .rounded))
                    .foregroundStyle(Ink.of(talk.state))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.2).lineLimit(1)
                    .accessibilityIdentifier("state")
                Text(talk.state.hint)
                    .font(.system(size: max(12, big * 0.13), weight: .medium)).foregroundStyle(Ink.dim)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("state-hint")
                TakeButton(talk: talk, size: max(12, big * 0.2))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, g.size.width < 500 ? 10 : 24)
            .frame(width: g.size.width, height: g.size.height)
        }
    }

    var bottom: some View {
        VStack(spacing: 8) {
            OnOff(title: "AUTO SEND", caption: "on: typed and sent  ·  off: typed only, you press Return",
                  id: "auto-send", isOn: Binding(get: { talk.shownAutoSend }, set: { talk.autoSend = $0 }))
            ForEach([talk.note, talk.engineWarning].filter { !$0.isEmpty }, id: \.self) { n in
                Text(n).font(.system(size: 13)).foregroundStyle(Ink.amber)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("note")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    /// v25 (Marko, 14.12.2026: "There is just one left pane, and on the right pane ... something like a Messenger app"):
    /// wide = Talk Mode compact on the left, the messenger on the right; narrow = the state above the messenger
    func content(width: CGFloat, height: CGFloat) -> some View {
        let wide = width >= 760
        return VStack(spacing: 0) {
            TopRow()
            Hairline()
            if wide {
                // v28 (Marko, 14.12.2026: "make resizable panels"): a real split, the divider dragged, kept between launches;
                // Talk Mode at least 300, the messenger at least 380
                let maxLeft = max(300, Double(width) - 380)
                HStack(spacing: 0) {
                    VStack(spacing: 0) { SessionPicker(talk: talk); Hairline(); stateArea; bottom }
                        .frame(width: CGFloat(min(maxLeft, max(300, leftWidth))))
                        .contentShape(Rectangle())
                        .onTapGesture { App.shared.window?.makeFirstResponder(nil) }      // a click beside the box: Space records again
                    SplitHandle(axis: .horizontal, value: $leftWidth, range: 300...maxLeft, id: "divider-panes")
                    ChatPanel()
                }
                .frame(minHeight: 0, maxHeight: .infinity)
            } else {
                SessionPicker(talk: talk)
                stateArea.frame(height: max(150, min(height * 0.26, 260)))
                    .contentShape(Rectangle()).onTapGesture { App.shared.window?.makeFirstResponder(nil) }
                bottom
                Hairline()
                ChatPanel().frame(minHeight: 0, maxHeight: .infinity)
            }
            Hairline()
            StatusLine()
        }
        .background(ZStack { Ink.ground; Honeycomb(tint: Ink.text, strength: 0.05) })      // v28: the soft honeycomb (kits/honeycomb)
        .foregroundStyle(Ink.text)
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
            if Talk.shared.settingsOpen, e.keyCode == 53, self?.window?.isKeyWindow == true { Talk.shared.toggleSettings(); return nil }   // Esc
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
        w.backgroundColor = .black     // v26 warm
        w.contentMinSize = NSSize(width: 380, height: 560)     // v25: the chat needs room under the state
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { w.makeFirstResponder(nil) }   // v25: Space records until he clicks the typing box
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
        let eng = NSMenuItem(title: "Settings…", action: #selector(menuEngines), keyEquivalent: ""); eng.target = self; m.addItem(eng)
        let again = NSMenuItem(title: "Say the Last Answer Again", action: #selector(menuRepeat), keyEquivalent: ""); again.target = self; m.addItem(again)
        m.addItem(.separator())
        let ses = NSMenuItem(title: "Talk To", action: nil, keyEquivalent: "")
        ses.submenu = sessionsMenu(); m.addItem(ses)
        m.addItem(withTitle: "Language: " + (t.lang == "auto" ? "Auto" : t.lang.uppercased()) + " (set in Voice to Text)", action: nil, keyEquivalent: "")
        m.addItem(.separator())
        let show = NSMenuItem(title: "Show Window", action: #selector(menuShow), keyEquivalent: ""); show.target = self; m.addItem(show)
        m.addItem(withTitle: "Quit \(APP_NAME)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        t.refreshSessions()
    }

    @objc func menuSpace() { Talk.shared.spacePressed() }
    @objc func menuCancel() { Talk.shared.cancelAll("menu") }
    @objc func menuEngines() { showWindow(); if !Talk.shared.settingsOpen { Talk.shared.toggleSettings() } }
    /// every session by device (a menu at the mouse): the picker under the title, and "Talk To" in the menu bar
    func sessionsMenu() -> NSMenu {
        let t = Talk.shared, sm = NSMenu()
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
        sm.addItem(.separator())
        let again = NSMenuItem(title: t.scanning ? "Looking for sessions…" : "Look for sessions again", action: #selector(menuScan), keyEquivalent: "")
        again.target = self; sm.addItem(again)
        return sm
    }
    func popSessions() { sessionsMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
    @objc func menuScan() { Talk.shared.refreshSessions() }
    @objc func menuRepeat() { Talk.shared.repeatLast() }
    @objc func menuShow() { showWindow() }
    @objc func menuBigger() { ChatScale.step(+1) }
    @objc func menuSmaller() { ChatScale.step(-1) }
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
        // v29: the chat's text size (Marko, 14.12.2026: "Plus is enlarging the font in the chat stream, and minus is reducing")
        let big = NSMenuItem(title: "Bigger Chat Text", action: #selector(menuBigger), keyEquivalent: "+"); big.target = self; talkMenu.addItem(big)
        let big2 = NSMenuItem(title: "Bigger Chat Text", action: #selector(menuBigger), keyEquivalent: "="); big2.target = self
        big2.isAlternate = false; big2.isHidden = true; big2.allowsKeyEquivalentWhenHidden = true; talkMenu.addItem(big2)
        let small = NSMenuItem(title: "Smaller Chat Text", action: #selector(menuSmaller), keyEquivalent: "-"); small.target = self; talkMenu.addItem(small)
        talkItem.submenu = talkMenu; m.addItem(talkItem)
        // v28: THE CAUSE of "I cannot type in a box ... I cannot talk with Speechify to that box": there was no Edit menu, and an
        // NSTextView gets ⌘V ⌘C ⌘X ⌘A ⌘Z only through the main menu's key equivalents. Speechify's dictation pastes (⌘V), so
        // nothing arrived. The standard Edit menu, first responder actions (target nil).
        let editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z"); redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let pm = edit.addItem(withTitle: "Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), keyEquivalent: "v")
        pm.keyEquivalentModifierMask = [.command, .option, .shift]
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit; m.addItem(editItem)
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
        if args.contains("--devices") {      // v23: the stored choice and what the Mac uses now (reads only, switches nothing)
            for input in [true, false] {
                let word = input ? "Input" : "Output"
                let d = UserDefaults.standard
                print("\(word): Mac uses \(SystemAudio.current(input: input)?.name ?? "none"); chosen \(d.string(forKey: "chosen\(word)Name") ?? "not yet")")
            }
            exit(0)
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
