// Cancel.swift (v21): Escape cancels the recording and everything pending of that turn.
// The logic alone, Foundation only (tested by tests/CancelTests.swift in the workflow): what there is to cancel, one take on
// its way (Job: transcription, then the send), the quiet the detector waits for afterwards, and a request that can be stopped.
import Foundation

/// everything Escape would stop right now; `any` false = Escape is not ours and goes to the other apps
struct Pending: Equatable {
    var recording = false      // a Space take is being recorded
    var capturing = false      // the detector is recording a sentence that would be sent (talk mode on, AUTO)
    var jobs = 0               // takes being turned into text, or not yet typed into the session
    var replying = false       // talk mode on and the voice is speaking the answer
    var any: Bool { recording || capturing || jobs > 0 || replying }
}

/// One take on its way. It ends one of two ways, whichever comes first: cancel() (its files are deleted, its requests
/// stopped, nothing is sent) or commit() (the words are being typed into the session; from here nothing can be taken back).
final class Job: @unchecked Sendable {
    private let lock = NSLock()
    private var dead = false
    private var sent = false
    private var stops: [() -> Void] = []
    private var files: [URL] = []
    var text = ""                       // the words, once known (main thread)

    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return dead }
    /// still cancellable
    var open: Bool { lock.lock(); defer { lock.unlock() }; return !dead && !sent }

    /// the last gate before the words leave; false = cancelled, do not send
    func commit() -> Bool { lock.lock(); defer { lock.unlock() }; if dead { return false }; sent = true; return true }

    @discardableResult
    func cancel() -> Bool {
        lock.lock()
        if dead || sent { lock.unlock(); return false }
        dead = true
        let s = stops, f = files; stops = []; files = []
        lock.unlock()
        s.forEach { $0() }
        f.forEach { try? FileManager.default.removeItem(at: $0) }
        return true
    }

    /// run at cancel (at once when already cancelled)
    func onCancel(_ stop: @escaping () -> Void) {
        lock.lock()
        if dead { lock.unlock(); stop(); return }
        stops.append(stop); lock.unlock()
    }

    /// a file of this take (the AAC archive): deleted at cancel, or at once when the cancel came first; false = deleted
    @discardableResult
    func attach(_ file: URL) -> Bool {
        lock.lock()
        if dead { lock.unlock(); try? FileManager.default.removeItem(at: file); return false }
        files.append(file); lock.unlock()
        return true
    }
}

/// After a cancel in the middle of a sentence the detector stays deaf until the room has been quiet for the whole pause,
/// so the rest of the cancelled sentence never becomes a new message.
struct QuietHold {
    private(set) var held = false
    private var quiet = 0.0
    mutating func hold() { held = true; quiet = 0 }
    /// one frame; true = swallow it
    mutating func swallow(voice: Bool, secs: Double, pause: Double) -> Bool {
        guard held else { return false }
        quiet = voice ? 0 : quiet + secs
        if quiet >= pause - 0.0001 { held = false }
        return true
    }
}

/// one synchronous request (off the main thread) that a cancelled Job stops at once
enum Wire {
    static func send(_ r: URLRequest, timeout: Double, job: Job?) -> (Data?, Int) {
        if job?.cancelled == true { return (nil, 0) }
        let sem = DispatchSemaphore(value: 0)
        var data: Data?, code = 0
        let task = URLSession.shared.dataTask(with: r) { d, resp, _ in
            data = d; code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }
        task.resume()
        job?.onCancel { task.cancel() }
        if sem.wait(timeout: .now() + timeout) == .timedOut { task.cancel(); return (nil, 0) }
        if job?.cancelled == true { return (nil, 0) }
        return (data, code)
    }
}
