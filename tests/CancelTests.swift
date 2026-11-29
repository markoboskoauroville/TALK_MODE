// The logic alone (app/Cancel.swift, Typing.swift, DeviceChoice.swift, EngineTruth.swift), run by the workflow before the build.
import Foundation

@main
enum CancelTests {
    static var failed = 0, passed = 0
    static func check(_ ok: Bool, _ what: String) { if ok { passed += 1 } else { failed += 1; print("FAIL \(what)") } }
    static func tmp() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("cancel-\(UUID().uuidString).m4a")
        try! Data([1, 2, 3]).write(to: u); return u
    }
    static func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

    // ------------------------------------------------------------ the microphone and speaker stay as chosen
    static func devices() {
        let builtin = AudioDev(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", real: true)
        let rode = AudioDev(uid: "rode", name: "RODE", real: true)
        let new = AudioDev(uid: "new", name: "New Mic", real: true)
        let loop = AudioDev(uid: "loop", name: "BlackHole", real: false)
        let all = [loop, builtin, rode]
        var t = Date(timeIntervalSince1970: 1000)
        func look(_ c: inout DeviceChoice, _ list: [AudioDev], _ cur: String, _ plugged: Bool, other: String? = nil) -> String? {
            t = t.addingTimeInterval(30)
            return c.look(list: list, current: cur, plugged: plugged, otherPick: other, now: t)
        }
        var c = DeviceChoice()
        c.launched(list: all, current: "rode")
        check(look(&c, all, "rode", true) == nil && c.uid == "rode", "first run: the real device in use, nothing switched")
        var v = DeviceChoice()
        v.launched(list: all, current: "loop")
        check(look(&v, all, "loop", true) == nil && v.uid == "BuiltInMicrophoneDevice", "first run on a loop: never the loop, nothing switched")
        check(look(&c, all + [new], "new", true) == "rode", "a new microphone plugged in: back to the choice")
        check(look(&c, all + [new], "rode", false) == nil, "and then quiet")
        check(look(&c, [loop, builtin, new], "new", true) == "BuiltInMicrophoneDevice", "the choice unplugged: the built-in stands in")
        check(c.note(list: [loop, builtin, new], current: "BuiltInMicrophoneDevice").contains("unplugged"), "and it says so")
        let other = AudioDev(uid: "other", name: "Other", real: true)
        check(look(&c, [loop, builtin, new, other], "other", true) == "BuiltInMicrophoneDevice", "another plug while away: the stand-in stays")
        check(look(&c, all, "BuiltInMicrophoneDevice", true) == "rode", "the choice is back: returned to")
        check(c.note(list: all, current: "rode") == "", "nothing to say on the choice")
        check(look(&c, all, "BuiltInMicrophoneDevice", false) == nil && c.uid == "rode", "a change without a plug is left alone, not adopted")
        check(c.note(list: all, current: "BuiltInMicrophoneDevice").contains("changed outside"), "and shown")
        check(look(&c, all + [new], "new", true) == "BuiltInMicrophoneDevice", "a plug after it: what was in use is put back")
        check(look(&c, all, "loop", false) == nil, "a recording switches to a loop: left alone")
        check(look(&c, all + [new], "new", true) == "loop", "a plug during it: the loop stays")
        check(look(&c, all, "rode", false) == nil, "the recording gives the choice back")
        check(look(&c, all, "BuiltInMicrophoneDevice", false, other: "BuiltInMicrophoneDevice") == nil && c.uid == "BuiltInMicrophoneDevice", "a pick in another Mantra app is taken over")
        c.pick(rode)
        check(c.uid == "rode" && c.name == "RODE", "a pick in the settings")
        check(look(&c, all + [new], "new", true) == "rode", "and it stays")
        var l = DeviceChoice(uid: "rode", name: "RODE")
        l.launched(list: all, current: "BuiltInMicrophoneDevice")
        check(look(&l, all, "BuiltInMicrophoneDevice", true) == "rode", "at the start the choice is put back")
        var r = DeviceChoice(uid: "rode", name: "RODE")
        r.launched(list: all, current: "loop")
        check(look(&r, all, "loop", true) == nil, "at the start a loop in use stays")
        var f = DeviceChoice(); f.pick(rode)
        var n = 0, when = Date(timeIntervalSince1970: 5000)
        for _ in 0..<10 { when = when.addingTimeInterval(1); if f.look(list: all + [new], current: "new", plugged: true, now: when) != nil { n += 1 } }
        check(n == 4, "no tug of war with another program: four times, then it yields")
    }

    // ------------------------------------------------------------ the truth about the engine
    static func engines() {
        let ok = LastTake(road: .vox, used: "Deepgram EN", usedID: "deepgram", chosen: "Deepgram", chosenID: "deepgram", route: "Frankfurt", secs: 1.1)
        check(!ok.substituted && ok.warning == "", "the chosen engine: no warning")
        check(ok.line == "Deepgram EN · Frankfurt · 1.1 s", "the line")
        var s = ok; s.used = "AssemblyAI EN"; s.usedID = "assemblyai"
        check(s.substituted && s.warning.contains("Deepgram"), "another engine is said")
        let g = LastTake(road: .vox, used: "Groq turbo EN", usedID: "", chosen: "Groq", chosenID: "groq_v3")
        check(g.substituted, "Groq turbo is not Groq")
        let w = LastTake(road: .voice, used: "MANTRA_VOICE Whisper", chosen: "Deepgram")
        check(w.substituted && w.warning.contains("Vox to Txt could not be used"), "the fallback road is said")
        let b = LastTake(road: .voxBinary, used: "Deepgram EN", chosen: "Deepgram", chosenID: "deepgram")
        check(!b.substituted && b.line.contains("its own program"), "its own program is said")
        var e = ok; e.error = "no key"
        check(e.warning.contains("failed: no key"), "a failure is said")
        check(EngineText.split("Groq · 0.8 s · ★★★★★") == (name: "Groq", tag: "0.8 s · ★★★★★"), "the card name and tag")
        check(EngineText.sub(local: false, paid: false, price: 0.1, freeSeconds: 28800, reset: "daily", keys: 4, id: "groq_v3", available: true) == "free · 480 min/day · 4 keys", "the card's second line")
        check(EngineText.sub(local: true, paid: false, price: 0, freeSeconds: 0, reset: "none", keys: nil, id: "whisper", available: true) == "free · offline, no limit · on this Mac", "a local engine")
        check(EngineText.sub(local: false, paid: true, price: 0.22, freeSeconds: 0, reset: "none", keys: 1, id: "elevenlabs", available: true) == "paid · $0.22/h, only when picked · 1 key", "a paid engine")
        check(EngineText.rank("groq_v3") < EngineText.rank("deepgram"), "best first")
    }

    static func main() {
        // what arms Escape
        check(!Pending().any, "idle: Escape is not ours")
        check(Pending(recording: true).any, "a take arms")
        check(Pending(jobs: 1).any, "a take in flight arms")

        // cancel during transcription: files deleted, requests stopped, never sent
        let a = Job(), f = tmp(); var stopped = 0
        check(a.attach(f), "an open job keeps its file")
        a.onCancel { stopped += 1 }
        check(a.cancel(), "cancel takes an open job")
        check(a.cancelled && !a.open, "it is cancelled")
        check(!exists(f), "the audio is deleted")
        check(stopped == 1, "the request is stopped once")
        check(!a.commit(), "a cancelled take is never sent")
        check(!a.cancel() && stopped == 1, "a second cancel does nothing")
        let late = tmp()
        check(!a.attach(late) && !exists(late), "a file written after the cancel is deleted")
        a.onCancel { stopped += 1 }
        check(stopped == 2, "a request started after the cancel is stopped at once")

        // the words already leaving: nothing is taken back
        let b = Job(), g = tmp()
        b.attach(g)
        check(b.commit(), "an open job commits")
        check(!b.open && !b.cancel() && !b.cancelled, "after commit there is nothing to cancel")
        check(exists(g), "the archive of a sent take stays")
        try? FileManager.default.removeItem(at: g)

        // the one switch: AUTO SEND
        check(Typing.line(" hello\nthere ", submit: true) == "hello there", "sent: one line")
        check(Typing.line("hello", submit: false) == "hello ", "typed only: a space after it")
        check(Typing.line("  ", submit: false) == "", "nothing stays nothing")
        let on = Typing.tmux(session: "s", line: "it's", submit: true), off = Typing.tmux(session: "s", line: "it's ", submit: false)
        check(on.hasSuffix("tmux send-keys -t 's' Enter"), "AUTO SEND on presses Enter")
        check(!off.contains("Enter"), "AUTO SEND off never presses Enter")
        check(off == "tmux send-keys -t 's' -l -- 'it'\\''s '", "quoting")
        check(Typing.stopWord(submit: true) == "STOP AND SEND", "button, on")
        check(Typing.stopWord(submit: false) == "STOP AND TYPE", "button, off")

        devices()
        engines()

        // an in-flight request stops at once (an address that never answers)
        let c = Job()
        var r = URLRequest(url: URL(string: "http://10.255.255.1:9/hear")!, timeoutInterval: 30)
        r.httpMethod = "POST"
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { c.cancel() }
        let t0 = Date()
        let (d, code) = Wire.send(r, timeout: 30, job: c)
        check(d == nil && code == 0, "a cancelled request has no answer")
        check(Date().timeIntervalSince(t0) < 5, "and returns at once")
        check(Wire.send(r, timeout: 30, job: c).0 == nil, "a cancelled job asks nothing more")

        print("cancel tests: \(passed) passed, \(failed) failed")
        exit(failed == 0 && passed >= 55 ? 0 : 1)
    }
}
