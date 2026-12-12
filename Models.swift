import SwiftUI
import UIKit
import AVFoundation

enum ParticleKind: String, Codable, CaseIterable, Identifiable {
    case off, snow, rain, leaves, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Off"
        case .snow: return "Snow"
        case .rain: return "Rain"
        case .leaves: return "Leaves"
        case .custom: return "Custom picture"
        }
    }
}

enum TapEffect: String, Codable, CaseIterable, Identifiable {
    case none, sparkles, snow, hearts, stars, confetti, bubbles
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct ParticleConfig: Codable {
    var wind: Double, intensity: Double, size: Double, count: Double, speed: Double, opacity: Double
    var color: String
    static func defaults(_ k: ParticleKind) -> ParticleConfig {
        switch k {
        case .rain: return .init(wind: 10, intensity: 0.3, size: 3, count: 220, speed: 750, opacity: 0.6, color: "#9CC8FF")
        case .leaves: return .init(wind: 25, intensity: 0.7, size: 12, count: 40, speed: 90, opacity: 0.95, color: "#D9822B")
        case .custom: return .init(wind: 0, intensity: 0.5, size: 24, count: 25, speed: 110, opacity: 1, color: "#FFFFFF")
        default: return .init(wind: 0, intensity: 0.5, size: 6, count: 120, speed: 80, opacity: 0.9, color: "#FFFFFF")
        }
    }
}

struct AppSettings: Codable {
    var bgColor = "#1B2A49"
    var bgFile: String? = nil
    var bgIsVideo = false
    var particleKind: ParticleKind = .off
    var configs: [String: ParticleConfig] = [:]
    var particleImage: String? = nil
    var petOn = false
    var petSize = 64.0
    var petImage: String? = nil
    var bubbleEvery = 5.0
    var bubbleText = ""
    var tapEffect: TapEffect = .sparkles
    var backend = ""
    func config(_ k: ParticleKind) -> ParticleConfig { configs[k.rawValue] ?? .defaults(k) }
}

final class SettingsStore: ObservableObject {
    @Published var s: AppSettings {
        didSet { if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: "settings") } }
    }
    init() {
        if let d = UserDefaults.standard.data(forKey: "settings"),
           let v = try? JSONDecoder().decode(AppSettings.self, from: d) { s = v } else { s = AppSettings() }
    }
    func cfg(_ k: ParticleKind) -> Binding<ParticleConfig> {
        Binding(get: { self.s.config(k) }, set: { self.s.configs[k.rawValue] = $0 })
    }
}

enum Media {
    static var dir: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Media")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func url(_ n: String) -> URL { dir.appendingPathComponent(n) }
    static func store(_ src: URL, prefix: String) -> String? {
        let ext = src.pathExtension.isEmpty ? "dat" : src.pathExtension
        let name = prefix + UUID().uuidString + "." + ext
        do { try FileManager.default.copyItem(at: src, to: url(name)); return name } catch { return nil }
    }
    static func remove(_ n: String?) { if let n { try? FileManager.default.removeItem(at: url(n)); cache[n] = nil } }
    static var cache: [String: UIImage] = [:]
    static func image(_ n: String?) -> UIImage? {
        guard let n else { return nil }
        if let c = cache[n] { return c }
        let i = UIImage(contentsOfFile: url(n).path); cache[n] = i; return i
    }
}

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        self.init(.sRGB, red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
    var hex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}
