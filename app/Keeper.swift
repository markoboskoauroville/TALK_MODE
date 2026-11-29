// Keeper.swift (v23): keeps the Mac's input and output on the devices chosen in Talk Mode's settings, while Talk Mode
// runs. Nothing is pinned inside the audio engine (v20): the Mac's DEFAULT devices are put back, so the spoken answers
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

    private var realSet: Set<String>?
    private var lastPlug = Date.distantPast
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

    func start() {
        let all = SystemAudio.devices()
        for isInput in [true, false] {
            let list = all.filter { isInput ? $0.inputs > 0 : $0.outputs > 0 }
            let cur = list.first { $0.id == SystemAudio.defaultID(input: isInput) }?.uid
            let devs = list.map { Keeper.dev($0, input: isInput) }
            if isInput { input.launched(list: devs, current: cur) } else { output.launched(list: devs, current: cur) }
        }
        for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            _ = AudioObjectAddPropertyListenerBlock(SystemAudio.system, &a, DispatchQueue.main) { [weak self] _, _ in self?.soon() }
        }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(t, forMode: .common); timer = t
        look(launch: true)
    }

    /// several notifications come together: one look, a moment later
    private func soon() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.look() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: w)
    }

    /// the device another Mantra app's picker just made the Mac's (the kit's shared record)
    private func otherPick(input isInput: Bool, current: SystemAudio.Device?) -> String? {
        let s = SystemAudio.readState()
        guard let c = current, let by = s["last_change_by"], by != APP_NAME, by != ProcessInfo.processInfo.processName,
              let line = s["last_change"], line.hasPrefix(isInput ? "Input:" : "Output:"), line.hasSuffix("→ " + c.name),
              let t = s["last_change_time"], let when = ISO8601DateFormatter().date(from: t),
              Date().timeIntervalSince(when) < 5 else { return nil }
        return c.uid
    }

    private func look(launch: Bool = false) {
        let all = SystemAudio.devices()
        // only real devices count as a plug: the engine's own private aggregate and loops that apps add do not
        let real = Set(all.filter { !$0.virtual }.map(\.uid))
        if let before = realSet, before != real { lastPlug = Date() }
        realSet = real
        let plugged = launch || Date().timeIntervalSince(lastPlug) < 5
        for isInput in [true, false] {
            let list = all.filter { isInput ? $0.inputs > 0 : $0.outputs > 0 }
            let devs = list.map { Keeper.dev($0, input: isInput) }
            let id = SystemAudio.defaultID(input: isInput)
            let cur = list.first { $0.id == id }
            var choice = isInput ? input : output
            let back = choice.look(list: devs, current: cur?.uid, plugged: plugged, otherPick: otherPick(input: isInput, current: cur))
            var nowUID = cur?.uid
            if let back, let d = list.first(where: { $0.uid == back }) {
                if put(d, input: isInput, instead: id) { nowUID = d.uid }
                NSLog("[Keeper] %@ put back: %@ -> %@", isInput ? "input" : "output", cur?.name ?? "none", d.name)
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
