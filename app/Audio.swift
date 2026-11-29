// Audio.swift: the ears of Talk Mode. The Mac's chosen input (never a virtual device, never the camera's audio path),
// 16 kHz mono, and the WAV that goes to the transcription engine.
import AVFoundation
import CoreAudio

struct InputDevice: Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum Devices {
    /// names that belong to a camera or a phone camera: never listened to (the Second Take on the Sony body stays untouched)
    static let cameraWords = ["sony", "camera", "webcam", "iriun", "ilce", "zv-", "alpha", "fx3", "fx30", "a7"]

    static func isCamera(_ name: String) -> Bool {
        let n = name.lowercased()
        return cameraWords.contains { n.contains($0) }
    }

    private static func addr(_ sel: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func string(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = addr(sel)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func uint(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> UInt32 {
        var a = addr(sel)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v)
        return v
    }

    static func inputChannels(_ id: AudioObjectID) -> Int {
        var a = addr(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func isVirtual(_ id: AudioObjectID) -> Bool {
        let t = uint(id, kAudioDevicePropertyTransportType)
        return t == kAudioDeviceTransportTypeVirtual || t == kAudioDeviceTransportTypeAggregate
            || t == kAudioDeviceTransportTypeAutoAggregate || t == 0
    }

    /// real microphones only: no BlackHole, NDI, Zoom, aggregate, and nothing that belongs to a camera
    static func inputs() -> [InputDevice] {
        var a = addr(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard inputChannels(id) > 0, !isVirtual(id) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? "Input \(id)"
            guard !isCamera(name) else { return nil }
            return InputDevice(id: id, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "\(id)", name: name)
        }
    }

    static func defaultInputID() -> AudioDeviceID {
        uint(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
    }

    /// v20 (24.11.2026): Talk Mode listens to the Mac's DEFAULT input, always; the MICROPHONE line in the window sets it for the
    /// whole Mac (kit system-audio). The old saved choice (micUID) pinned the AUHAL to one device, and AVAudioEngine dropped that
    /// pin at the first default-device change (it rebuilt its default aggregate: BlackHole's silence came in, 24.11.2026).
    static func systemDefault() -> SystemAudio.Device? { SystemAudio.current(input: true) }

    /// why the default input cannot be listened to ("" = it can)
    static func unusable(_ d: SystemAudio.Device?) -> String {
        guard let d else { return "the Mac has no input device: click MICROPHONE and choose one" }
        if d.virtual { return "the Mac's input is \(d.name), a virtual loop, not a microphone: click MICROPHONE and choose yours" }
        if isCamera(d.name) { return "the Mac's input is \(d.name), a camera's sound: click MICROPHONE and choose your microphone" }
        return ""
    }
}

/// The microphone, converted to 16 kHz mono Float32. A fresh AVAudioEngine for every start (a device change is a restart).
/// v20: no device is pinned: the engine takes the Mac's default input. When macOS changes the engine's hardware (the default input
/// or output changed, a device was plugged in or out) AVAudioEngine stops by itself and posts AVAudioEngineConfigurationChange:
/// `onConfigChange` asks Talk to start the ears again (before v20 nobody listened for it and the ears stayed deaf or on silence).
final class Ears {
    static let rate = 16000.0
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    var onSamples: (([Float]) -> Void)?
    var onConfigChange: (() -> Void)?
    private(set) var running = false

    func start() throws {
        stop()
        let e = AVAudioEngine()
        let input = e.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            throw NSError(domain: "Ears", code: 1, userInfo: [NSLocalizedDescriptionKey: "the microphone gives no sound (permission?)"])
        }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Ears.rate, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: fmt, to: target) else {
            throw NSError(domain: "Ears", code: 2, userInfo: [NSLocalizedDescriptionKey: "no converter for \(fmt)"])
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, _ in
            guard let self else { return }
            let cap = AVAudioFrameCount(Double(buf.frameLength) * Ears.rate / fmt.sampleRate + 64)
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
            var fed = false
            var err: NSError?
            conv.convert(to: out, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true; status.pointee = .haveData; return buf
            }
            guard err == nil, out.frameLength > 0, let p = out.floatChannelData?[0] else { return }
            self.onSamples?(Array(UnsafeBufferPointer(start: p, count: Int(out.frameLength))))
        }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self] _ in
            guard let self else { return }
            NSLog("[Ears] the audio hardware changed (AVAudioEngineConfigurationChange)")
            self.onConfigChange?()
        }
        e.prepare()
        try e.start()
        engine = e
        running = true
    }

    func stop() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        if let e = engine { e.inputNode.removeTap(onBus: 0); e.stop() }
        engine = nil
        running = false
    }
}

enum WAV {
    /// 16-bit PCM mono at 16 kHz, what /hear takes as audio/wav
    static func data(_ s: [Float], rate: Int = 16000) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let bytes = UInt32(s.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + bytes); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(bytes)
        var pcm = [Int16](repeating: 0, count: s.count)
        for (i, x) in s.enumerated() { pcm[i] = Int16(max(-1, min(1, x)) * 32767) }
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

}

/// v10: the archive format of TTT (MaEncoder.kt): AAC in MP4, mono, 32 kbit/s, from the 16 kHz take
enum AAC {
    static func write(_ s: [Float], to url: URL) -> Bool {
        guard !s.isEmpty, let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Ears.rate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(s.count)), let p = buf.floatChannelData?[0] else { return false }
        s.withUnsafeBufferPointer { src in p.update(from: src.baseAddress!, count: s.count) }
        buf.frameLength = AVAudioFrameCount(s.count)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Ears.rate, AVNumberOfChannelsKey: 1,
                                       AVEncoderBitRateKey: 32000]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buf)
            return true                                    // the file is closed when `file` goes away
        } catch { try? FileManager.default.removeItem(at: url); return false }
    }
}
