// The cancel and typing logic alone (app/Cancel.swift, app/Typing.swift), run by the workflow before the build.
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
        exit(failed == 0 && passed >= 26 ? 0 : 1)
    }
}
