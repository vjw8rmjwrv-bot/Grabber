import SwiftUI
import AVFoundation

@main
struct GrabberApp: App {
    @StateObject private var settings = SettingsStore()
    @StateObject private var pet = PetModel()
    @StateObject private var bursts = BurstModel()
    @StateObject private var snow = SnowStore()
    @StateObject private var dl = DownloadManager()

    init() { try? AVAudioSession.sharedInstance().setCategory(.ambient) }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings).environmentObject(pet).environmentObject(bursts)
                .environmentObject(snow).environmentObject(dl)
        }
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case home, history, settings
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .history: return "clock.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var pet: PetModel
    @EnvironmentObject var snow: SnowStore
    @State private var tab: AppTab = .home
    private let ticker = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            BackgroundView()
            ParticlesView()
            ZStack {
                VStack(spacing: 0) {
                    Group {
                        switch tab {
                        case .home: HomeView()
                        case .history: HistoryView()
                        case .settings: SettingsView()
                        }
                    }
                    TabBar(tab: $tab)
                }
                if settings.s.petOn { PetView() }
                BurstView()
            }
            .coordinateSpace(name: "root")
            .onPreferenceChange(FrameKey.self) { pet.platforms = $0 }
        }
        .preferredColorScheme(.dark)
        .foregroundColor(.white)
        .onReceive(ticker) { _ in
            if settings.s.particleKind == .snow { snow.grow(settings.s.config(.snow).intensity) }
        }
        .onChange(of: settings.s.particleKind) { k in if k != .snow { snow.amounts = [:] } }
    }
}

struct TabBar: View {
    @Binding var tab: AppTab
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var pet: PetModel
    @EnvironmentObject var bursts: BurstModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(AppTab.allCases) { t in
                Button {
                    withAnimation(.spring(response: 0.3)) { tab = t }
                    if let r = pet.platforms["tab-\(t.rawValue)"] {
                        bursts.emit(at: CGPoint(x: r.midX, y: r.midY), kind: settings.s.tapEffect)
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.system(size: 20, weight: .semibold))
                        Text(t.title).font(.caption2.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background { if tab == t { Capsule().fill(Color.white.opacity(0.22)) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .surface("tab-\(t.rawValue)")
            }
        }
        .padding(6)
        .glass(Capsule())
        .surface("bar", snow: false)
        .padding(.horizontal, 20).padding(.bottom, 6)
    }
}
