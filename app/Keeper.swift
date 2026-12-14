// Keeper.swift (v23, v31): follows Marko's LAST pick of the Mac's input and output (DeviceChoice.swift; v31 never a stand-in,
// never a saved device at launch, every step in ~/.mantra/talkmode_keeper.log). Before v31 it kept the devices chosen in
// Talk Mode's settings, while Talk Mode runs. Nothing is pinned inside the audio engine (v20): the Mac's DEFAULT devices are put back, so the spoken answers
// (they play on the default output) and every app that follows the system stay on them. The rule: app/DeviceChoice.swift.
// The kit (SystemAudio.swift) is used unchanged; restores are not written into its shared Undo record.
import AppKit
import CoreAudio

final class Keeper: ObservableObject {
    static let shared = Keeper()
    @Published private(set) var input = DeviceChoice()
    @Published private(set) var output = DeviceChoice()
    @Published private(set) var inputNote = ""
    @Published private(set) var outputNote = ""
    @Published private(set) var inputs: [SystemAudio.Device] = []        // what the settings offer
    @Published private(set) var outputs: [SystemAudio.Device] = []

    private var pending: DispatchWorkItem?
    private var timer: Timer?

    private init() {
        let d = UserDefaults.standard
        input = DeviceChoice(uid: d.string(forKey: "chosenInputUID"), name: d.string(forKey: "chosenInputName") ?? "")
        output = DeviceChoice(uid: d.string(forKey: "chosenOutputUID"), name: d.string(forKey: "chosenOutputName") ?? "")
    }

    static func dev(_ d: SystemAudio.Device, input: Bool) -> AudioDev {
        AudioDev(uid: d.uid, name: d.name, real: !d.virtual && !(input && Devices.isCamera(d.name)))
    }

    /// v31: every step with its reason, ~/.mantra/talkmode_keeper.log
    static func log(_ line: String) {
        NSLog("[Keeper] %@", line)
        let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".mantra/talkmode_keeper.log")
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; f.timeZone = .current
        let d = (f.string(from: Date()) + " " + line + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write(d); try? h.close() }
        else { try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try? d.write(to: u) }
    }

    func start() {
        // v31 (Marko: "when it opens, it basically checks the audio device, which is default, and picks it up"): nothing saved is applied
        let all = SystemAudio.devices()
        for isInput in [true, false] {
            let list = all.filter { isInput ? $0.inputs > 0 : $0.outputs > 0 }
            let cur = list.first { $0.id == SystemAudio.defaultID(input: isInput) }
            let devs = list.map { Keeper.dev($0, input: isInput) }
            if isInput { input.launched(list: devs, current: cur?.uid); save(input, "Input") }
            else { output.launched(list: devs, current: cur?.uid); save(output, "Output") }
            Keeper.log("launch: \(isInput ? "input" : "output") is \(cur?.name ?? "none") (the Mac's default, adopted)")
        }
        for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            _ = AudioObjectAddPropertyListenerBlock(SystemAudio.system, &a, DispatchQueue.main) { [weak self] _, _ in self?.soon() }
        }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(t, forMode: .common); timer = t
        look()
    }

    /// several notifications come together: one look, a moment later
    private func soon() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.look() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: w)
    }

    private func look() {
        let all = SystemAudio.devices()
        for isInput in [true, false] {
            let word = isInput ? "input" : "output"
            let list = all.filter { isInput ? $0.inputs > 0 : $0.outputs > 0 }
            let devs = list.map { Keeper.dev($0, input: isInput) }
            let id = SystemAudio.defaultID(input: isInput)
            let cur = list.first { $0.id == id }
            var choice = isInput ? input : output
            var nowUID = cur?.uid
            func nm(_ u: String) -> String { list.first { $0.uid == u }?.name ?? u }
            switch choice.look(list: devs, current: cur?.uid) {
            case .adopted(let u)?: Keeper.log("\(word): \(nm(u)) became the default without Talk Mode: adopted as the choice")
            case .away(let u)?: Keeper.log("\(word): \(choice.name) went away; macOS chose \(nm(u)): left alone, not adopted")
            case .back(let u)?:
                if let d = list.first(where: { $0.uid == u }), put(d, input: isInput, instead: id) {
                    nowUID = d.uid
                    Keeper.log("\(word) PUT BACK: \(cur?.name ?? "none") -> \(d.name) (the choice came back and nothing else was picked while it was away)")
                }
            case nil: break
            }
            let note = choice.note(list: devs, current: nowUID)
            let offered = list.filter { Keeper.dev($0, input: isInput).real }
            if isInput {
                if choice != input { save(choice, "Input"); input = choice }
                if note != inputNote { inputNote = note }
                if offered != inputs { inputs = offered }
            } else {
                if choice != output { save(choice, "Output"); output = choice }
                if note != outputNote { outputNote = note }
                if offered != outputs { outputs = offered }
            }
        }
    }

    private func put(_ d: SystemAudio.Device, input isInput: Bool, instead before: AudioDeviceID) -> Bool {
        if isInput { return SystemAudio.setDefault(d.id, kAudioHardwarePropertyDefaultInputDevice) }
        // the alert sound moves along only when it was on the same device (as System Settings does)
        let alertsToo = SystemAudio.uint32(SystemAudio.system, kAudioHardwarePropertyDefaultSystemOutputDevice) == before
        let ok = SystemAudio.setDefault(d.id, kAudioHardwarePropertyDefaultOutputDevice)
        if ok && alertsToo { SystemAudio.setDefault(d.id, kAudioHardwarePropertyDefaultSystemOutputDevice) }
        return ok
    }

    private func save(_ c: DeviceChoice, _ word: String) {
        guard let u = c.uid else { return }
        UserDefaults.standard.set(u, forKey: "chosen\(word)UID")
        UserDefaults.standard.set(c.name, forKey: "chosen\(word)Name")
    }

    /// the choice in Talk Mode's settings: stored, and the Mac switched to it now
    func pick(_ d: SystemAudio.Device, input isInput: Bool) {
        var c = isInput ? input : output
        c.pick(Keeper.dev(d, input: isInput))
        save(c, isInput ? "Input" : "Output")
        if isInput { input = c; inputNote = "" } else { output = c; outputNote = "" }
        SystemAudio.choose(d, input: isInput, by: APP_NAME)
        Keeper.log("\(isInput ? "input" : "output"): \(d.name) picked in Talk Mode's gear")
        soon()
    }

    /// screenshots only: examples, nothing is read or switched
    func preview() {
        let a = SystemAudio.Device(id: 1, uid: "m1", name: "RØDE NT1 5th Gen", inputs: 1, outputs: 0, virtual: false)
        let b = SystemAudio.Device(id: 2, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", inputs: 1, outputs: 0, virtual: false)
        let c = SystemAudio.Device(id: 3, uid: "s1", name: "ADAM Audio D3V", inputs: 0, outputs: 2, virtual: false)
        let e = SystemAudio.Device(id: 4, uid: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers", inputs: 0, outputs: 2, virtual: false)
        inputs = [a, b]; outputs = [c, e]
        input = DeviceChoice(uid: "m1", name: a.name); output = DeviceChoice(uid: "s1", name: c.name)
    }
}
