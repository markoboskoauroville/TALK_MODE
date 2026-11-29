// DeviceChoice.swift (v23): the microphone and the speaker stay as chosen. The rule alone, Foundation only (tested by
// tests/CancelTests.swift in the workflow); app/Keeper.swift feeds it CoreAudio and applies its answer.
//   Plugging or unplugging never changes the Mac's device: what it was is put back (the choice, or what was in use).
//   The chosen device away: a built-in one stands in (else any real one); the choice comes back when the device is back.
//   A change somebody makes without a plug (System Settings, a recording that switches to a loop) is left alone.
//   A choice made in another Mantra app's device picker is taken over as the choice.
import Foundation

struct AudioDev: Equatable {
    let uid: String
    let name: String
    let real: Bool             // a real microphone or speaker: no virtual loop, and as a microphone no camera
}

struct DeviceChoice: Equatable {
    var uid: String?           // the chosen device
    var name = ""
    private(set) var settled: String?          // what the Mac's device rightly is now
    private var wasPresent = false
    private var restores: [Date] = []
    private(set) var yieldUntil = Date.distantPast

    static let standIns = ["BuiltInMicrophoneDevice", "BuiltInSpeakerDevice"]
    static func standIn(_ list: [AudioDev]) -> AudioDev? {
        list.first { $0.real && standIns.contains($0.uid) } ?? list.first(where: \.real)
    }

    init(uid: String? = nil, name: String = "") { self.uid = uid; self.name = name }

    /// the choice made in Talk Mode's settings
    mutating func pick(_ d: AudioDev) { uid = d.uid; name = d.name; settled = d.uid; wasPresent = true; restores = []; yieldUntil = .distantPast }

    /// at the app's start: a loop that is in use now stays
    mutating func launched(list: [AudioDev], current: String?) {
        if let c = list.first(where: { $0.uid == current }), !c.real { settled = c.uid }
        wasPresent = list.contains { $0.uid == uid }
    }

    /// Looked at after a change (and every 2 s). `plugged`: the set of real devices changed in the last seconds.
    /// `otherPick`: another Mantra app's picker just made this device the Mac's. Returns the device to put back, or nil.
    mutating func look(list: [AudioDev], current: String?, plugged: Bool, otherPick: String? = nil, now: Date = Date()) -> String? {
        guard uid != nil else {                                    // first run: the real device in use, never a loop
            let use = list.first(where: { $0.uid == current && $0.real }) ?? DeviceChoice.standIn(list)
            if let u = use { uid = u.uid; name = u.name; wasPresent = true; settled = current }
            return nil
        }
        func has(_ u: String?) -> AudioDev? { list.first { $0.uid == u } }
        let present = has(uid) != nil
        let returned = present && !wasPresent
        wasPresent = present
        if let n = has(uid)?.name { name = n }
        if let o = otherPick, o == current, let d = has(o), d.real { pick(d); return nil }
        guard plugged || returned else { settled = current; return nil }         // somebody's own change: left alone
        let target: String?
        if let s = has(settled), !s.real { target = s.uid }        // a loop in use stays, whatever is plugged
        else if returned || (present && settled == uid) { target = uid }
        else if has(settled) != nil { target = settled }
        else if present { target = uid }
        else { target = DeviceChoice.standIn(list)?.uid }
        guard let t = target else { return nil }
        settled = t
        guard t != current else { return nil }
        if now < yieldUntil { settled = current; return nil }
        restores = restores.filter { now.timeIntervalSince($0) < 20 } + [now]
        if restores.count > 4 { yieldUntil = now.addingTimeInterval(60); restores = []; settled = current; return nil }   // no tug of war
        return t
    }

    /// the words in the status line ("" = the Mac is on the chosen device)
    func note(list: [AudioDev], current: String?) -> String {
        guard let u = uid, u != current else { return "" }
        if !list.contains(where: { $0.uid == u }) { return "\(name) unplugged: standing in until it is back" }
        return "your choice is \(name) (changed outside Talk Mode)"
    }
}
