// EngineTruth.swift (v23): which engine writes the words down. The engine is Voice to Text's (Vox to Txt): one slot per
// language, chosen there or here (shared). What is shown is the truth: the engine the next take goes to, and the one that
// really wrote the last take, marked when it is not the chosen one. Foundation only (tested in the workflow).
import Foundation

/// who answered a take
enum TakeRoad: String, Codable {
    case vox            // Voice to Text's API
    case voxBinary      // its own program, because the app did not answer
    case voice          // MANTRA_VOICE's Whisper, because Voice to Text could not be used
}

struct LastTake: Codable, Equatable {
    var road: TakeRoad
    var used = ""              // the engine as it names itself: "Deepgram EN"
    var usedID = ""            // "" when the answer does not say
    var chosen = ""            // the chosen engine's short name when the take was made: "Deepgram"
    var chosenID = ""
    var route = ""             // "Frankfurt · Groq 2/8 · 1.1 s there"
    var secs: Double?
    var error = ""             // "" = it wrote the words down
    var time = Date()

    /// another engine, or another road, than the chosen one
    var substituted: Bool {
        if road == .voice { return true }
        if !usedID.isEmpty && !chosenID.isEmpty && usedID != chosenID { return true }
        if !chosen.isEmpty && !used.isEmpty && !(used == chosen || used.hasPrefix(chosen + " EN") || used.hasPrefix(chosen + " HR")
                                                 || used.hasPrefix(chosen + " AUTO") || used.hasPrefix(chosen + " ·")) { return true }
        return false
    }

    var line: String {
        var parts = [used.isEmpty ? "unknown engine" : used]
        if !route.isEmpty { parts.append(route) }
        if let s = secs { parts.append(String(format: "%.1f s", s)) }
        if road == .voxBinary { parts.append("Vox to Txt not running: its own program") }
        return parts.joined(separator: " · ")
    }

    /// the amber words ("" when the chosen engine did it)
    var warning: String {
        var w: [String] = []
        if substituted {
            w.append((road == .voice ? "Vox to Txt could not be used: " : "") + "not the chosen engine" + (chosen.isEmpty ? "" : " (\(chosen))"))
        }
        if !error.isEmpty { w.append("failed: " + error) }
        return w.joined(separator: " · ")
    }
}

/// the card texts, as Voice to Text writes them (EngineSpec.label and SettingsWindow.showKeys there)
enum EngineText {
    /// "Groq · 0.8 s · ★★★★★" -> ("Groq", "0.8 s · ★★★★★")
    static func split(_ label: String) -> (name: String, tag: String) {
        guard let r = label.range(of: " · ") else { return (label, "") }
        return (String(label[..<r.lowerBound]), String(label[r.upperBound...]))
    }

    static func sub(local: Bool, paid: Bool, price: Double, freeSeconds: Double, reset: String, keys: Int?, id: String, available: Bool) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.groupingSeparator = ","; f.usesGroupingSeparator = true
        let n = f.string(from: NSNumber(value: Int((freeSeconds / 60).rounded()))) ?? "0"
        var label = "free"
        if local { label = "free · offline, no limit" }
        else if paid { label = String(format: "paid · $%.2f/h, only when picked", price) }
        else if reset == "daily" { label = "free · \(n) min/day" }
        else if reset == "monthly" { label = "free · \(n) min/month" }
        else if reset == "hourly" { label = "free · \(n) min/hour" }
        else if reset == "oneOff" { label = "free credit · \(n) min, once" }
        let k: String
        if let c = keys { k = id == "cloudflare" || id == "google_chirp" ? "1 account" : "\(c) key\(c == 1 ? "" : "s")" }
        else { k = available ? "on this Mac" : "not on this Mac" }
        return label + " · " + k
    }

    /// Voice to Text's BEST FIRST order (Catalog.qualityRank there)
    static let best = ["groq_v3", "whisper", "gemini", "google_chirp", "groq_turbo", "cloudflare", "assemblyai",
                       "deepgram", "speechmatics", "parakeet", "google_v1", "soniox", "elevenlabs"]
    static func rank(_ id: String) -> Int { best.firstIndex(of: id) ?? best.count }
}
