// Reader.swift (v28): Claude's replies are read INSIDE Talk Mode, lit like MA Reader Web (sentence yellow, word red).
// Marko, 14.12.2026: "You are basically talking through my voice engine with subtitle on the wrong screen ... We talk through
// this app. Look at my application, Ma Read Web. I want you to highlight the text in this chat while you are reading."
// `talkchat say` makes the Speechify clip and its word marks itself (no /speak, so no subtitle band on another screen) and posts
// them with op "audio"; this plays the clip with AVAudioPlayer and publishes the time, so the bubble draws ReadingText.
// One reading at a time, the others wait in order. STOP ends it and empties the queue; SKIP goes to the next.
// VOICE ENGINE OFF (~/.mantra/voice_engine_state = off): nothing sounds, the text is still shown.
import AVFoundation
import Foundation

final class Reader: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = Reader()
    @Published private(set) var playingID: String?
    @Published private(set) var time: Double = -1
    private var queue: [String] = []
    private var player: AVAudioPlayer?
    private var timer: Timer?

    static var voiceOff: Bool {
        let p = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".mantra/voice_engine_state").path
        return ((try? String(contentsOfFile: p, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "off"
    }

    var playing: Bool { playingID != nil }

    /// read this message (its clip must be in chat.json); queued behind a reading that plays
    func enqueue(_ id: String) {
        guard !Reader.voiceOff else { NSLog("[Reader] voice engine OFF: %@ shown, not read", id); return }
        if playingID == id || queue.contains(id) { return }
        if playingID == nil { start(id) } else { queue.append(id) }
    }

    /// read it now (SAY AGAIN): what plays stops, the queue stays
    func playNow(_ id: String) {
        guard !Reader.voiceOff else { Talk.shared.say("The voice engine is OFF: nothing is read aloud"); return }
        queue.removeAll { $0 == id }
        halt(); start(id)
    }

    func stop() { queue = []; halt() }
    func skip() { halt(); next() }

    private func start(_ id: String) {
        guard let i = Chat.shared.items.first(where: { $0.id == id }), let a = i.audio,
              let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: a)) else { NSLog("[Reader] %@ has no clip", id); next(); return }
        p.delegate = self
        player = p; playingID = id; time = 0
        p.prepareToPlay(); p.play()
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, let p = self.player else { return }
            self.time = p.currentTime
        }
        RunLoop.main.add(t, forMode: .common); timer = t
        NSLog("[Reader] reading %@", id)
    }

    private func halt() {
        timer?.invalidate(); timer = nil
        player?.stop(); player = nil
        playingID = nil; time = -1
    }

    private func next() {
        guard !queue.isEmpty else { return }
        start(queue.removeFirst())
    }

    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) {
        DispatchQueue.main.async { guard p === self.player else { return }; self.halt(); self.next() }
    }
}
