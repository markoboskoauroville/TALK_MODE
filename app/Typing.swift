// Typing.swift (v22): the one switch, AUTO SEND. ON: the words are typed into the chat and sent (Return). OFF: typed into
// the chat only; he presses Return himself. Foundation only (tested by tests/CancelTests.swift in the workflow).
import Foundation

enum Typing {
    /// the characters typed: one line; a take that is only typed ends with a space, so the next take does not run into it
    static func line(_ text: String, submit: Bool) -> String {
        let one = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.isEmpty || submit ? one : one + " "
    }
    /// one word for a remote shell: 'it'\''s' quoting
    static func sq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    /// the tmux command on chromium-vm
    static func tmux(session: String, line: String, submit: Bool) -> String {
        let n = sq(session)
        return "tmux send-keys -t \(n) -l -- \(sq(line))" + (submit ? " && sleep 0.6 && tmux send-keys -t \(n) Enter" : "")
    }
    /// the words on the button that ends a take
    static func stopWord(submit: Bool) -> String { submit ? "STOP AND SEND" : "STOP AND TYPE" }
}
