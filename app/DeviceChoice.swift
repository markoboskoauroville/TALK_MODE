// DeviceChoice.swift (v31): the microphone and the speaker follow MARKO'S LAST PICK. The rule alone, Foundation only (tested
// by tests/CancelTests.swift in the workflow); app/Keeper.swift feeds it CoreAudio, applies its answer and logs every step.
// Marko, 14.12.2026: "why is my audio device every few minutes going back to the Mac? I want Adam as the default one ... You
// remember the last device I selected, and don't annoy me." and "when it opens, it basically checks the audio device, which is
// default, and picks it up. Then I can override this. But while launching, it doesn't remember its old setting."
// MANTRA_MANIFEST modules/audio-device-last-pick.md.
//   At launch: the Mac's current default IS the choice (nothing saved is applied).
//   Any change of the default that Talk Mode did not make (the Sound menu, Control Centre, System Settings, another app, the gear)
//   becomes the new choice at once.
//   Never a stand-in: when the chosen device goes away, whatever macOS picks is left alone (and not adopted).
//   When it comes back, it is put back once, only if the default is still what macOS picked while it was away.
import Foundation

struct AudioDev: Equatable {
    let uid: String
    let name: String
    let real: Bool             // a real microphone or speaker: no virtual loop, and as a microphone no camera
}

struct DeviceChoice: Equatable {
    enum Step: Equatable {
        case adopted(String)   // a change somebody made: the new choice
        case away(String)      // the choice went away; macOS chose this, left alone
        case back(String)      // the choice is back: put back (Keeper sets it)
    }
    var uid: String?           // the chosen device
    var name = ""
    private(set) var awayDefault: String?      // what macOS put in while the choice was away

    init(uid: String? = nil, name: String = "") { self.uid = uid; self.name = name }

    /// a pick in Talk Mode's gear
    mutating func pick(_ d: AudioDev) { uid = d.uid; name = d.name; awayDefault = nil }

    /// at launch: the Mac's current default is the choice
    mutating func launched(list: [AudioDev], current: String?) {
        if let c = list.first(where: { $0.uid == current }) { pick(c) }
    }

    /// looked at after every change (and every 2 s). The step taken, or nil when nothing happened.
    mutating func look(list: [AudioDev], current: String?) -> Step? {
        guard let cur = current, let c = list.first(where: { $0.uid == cur }) else { return nil }
        guard let u = uid else { pick(c); return .adopted(cur) }
        if let n = list.first(where: { $0.uid == u })?.name { name = n }
        if cur == u { awayDefault = nil; return nil }
        let present = list.contains { $0.uid == u }
        if !present {
            if awayDefault == nil { awayDefault = cur; return .away(cur) }       // macOS's own fallback: not his pick
            if cur == awayDefault { return nil }
            pick(c); return .adopted(cur)                                         // he picked something while it was away
        }
        if let a = awayDefault, cur == a { awayDefault = nil; return .back(u) }   // it came back, nothing else picked since
        pick(c); return .adopted(cur)
    }

    /// the words in the status line ("" = the Mac is on the chosen device)
    func note(list: [AudioDev], current: String?) -> String {
        guard let u = uid, u != current else { return "" }
        if !list.contains(where: { $0.uid == u }) { return "\(name) is away: the Mac chose another, \(name) comes back when plugged" }
        return ""
    }
}
