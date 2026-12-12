import SwiftUI
import AVFoundation

// MARK: - Layout / glass helpers

struct FrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func glass<S: Shape>(_ shape: S) -> some View {
        self.background(.ultraThinMaterial, in: shape)
            .overlay(shape.fill(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.02)], startPoint: .top, endPoint: .center)).allowsHitTesting(false))
            .overlay(shape.stroke(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.08), .white.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.2), radius: 14, y: 8)
    }
    /// Registers the view as a platform for the pet and (optionally) a snow collector.
    func surface(_ id: String, snow: Bool = true) -> some View { modifier(SurfaceMod(id: id, snow: snow)) }
}

struct GlassButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold)).foregroundColor(.white)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .glass(Capsule())
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25), value: configuration.isPressed)
    }
}

// MARK: - Snow accumulation

final class SnowStore: ObservableObject {
    @Published var amounts: [String: Double] = [:]
    var known = Set<String>()
    func grow(_ intensity: Double) {
        for id in known { amounts[id] = min(1, (amounts[id] ?? 0) + 0.02 + 0.04 * intensity) }
    }
}

struct SnowMound: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.maxY - 2 * r.height))
        p.closeSubpath(); return p
    }
}

struct SurfaceMod: ViewModifier {
    let id: String
    let snow: Bool
    @EnvironmentObject var store: SnowStore
    @State private var falling = false

    func body(content: Content) -> some View {
        let amt = snow ? (store.amounts[id] ?? 0) : 0
        let h = 4 + 16 * amt
        content
            .background(GeometryReader { g in
                Color.clear.preference(key: FrameKey.self, value: [id: g.frame(in: .named("root"))])
            })
            .overlay(alignment: .top) {
                if amt > 0.03 {
                    SnowMound()
                        .fill(LinearGradient(colors: [.white, Color(white: 0.86)], startPoint: .top, endPoint: .bottom))
                        .frame(height: h).padding(.horizontal, 6)
                        .shadow(color: .white.opacity(0.5), radius: 3)
                        .offset(y: -h + 2 + (falling ? 110 : 0))
                        .rotationEffect(.degrees(falling ? 8 : 0))
                        .opacity(falling ? 0 : 1)
                        .allowsHitTesting(false)
                }
            }
            .onAppear { if snow { store.known.insert(id) } }
            .onDisappear { store.known.remove(id); store.amounts[id] = nil }
            .simultaneousGesture(TapGesture().onEnded {
                guard (store.amounts[id] ?? 0) > 0.03, !falling else { return }
                withAnimation(.easeIn(duration: 0.55)) { falling = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    store.amounts[id] = 0
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { falling = false }
                }
            })
    }
}

// MARK: - Ambient particles (snow / rain / leaves / custom)

final class Ambient: ObservableObject {
    struct P { var x: CGFloat, y: CGFloat, r: CGFloat, phase: Double, rot: Double, spin: Double }
    var ps: [P] = []
    var last = 0.0
    var lastKind: ParticleKind?

    private func spawn(_ s: CGSize, anywhere: Bool) -> P {
        P(x: .random(in: -40...(s.width + 40)), y: anywhere ? .random(in: 0...s.height) : -20,
          r: .random(in: 0.5...1.3), phase: .random(in: 0...6.28), rot: .random(in: 0...6.28), spin: .random(in: -2...2))
    }

    func render(_ ctx: inout GraphicsContext, size: CGSize, date: Date, kind: ParticleKind, cfg: ParticleConfig, image: UIImage?) {
        let t = date.timeIntervalSinceReferenceDate
        let dt = CGFloat(min(max(t - last, 0), 0.05)); last = t
        if kind != lastKind { ps = []; lastKind = kind }
        let target = Int(cfg.count)
        while ps.count < target { ps.append(spawn(size, anywhere: true)) }
        if ps.count > target { ps.removeLast(ps.count - target) }
        let ang = cfg.wind * .pi / 180
        let sx = CGFloat(sin(ang)), sy = CGFloat(cos(ang))
        let color = Color(hex: cfg.color)
        let res = image.map { ctx.resolve(Image(uiImage: $0)) }
        let sz = CGFloat(cfg.size)

        for i in ps.indices {
            var p = ps[i]
            let speed = CGFloat(cfg.speed) * (kind == .snow ? 0.6 + 0.5 * p.r : 0.8 + 0.3 * p.r)
            let gust = CGFloat(sin(t * 0.8 + p.phase) * cfg.intensity) * (kind == .rain ? 8 : 45)
            p.x += (sx * speed + gust) * dt
            p.y += sy * speed * dt
            p.rot += p.spin * Double(dt)
            if p.y > size.height + 20 { p.y = -20; p.x = .random(in: -40...(size.width + 40)) }
            if p.x > size.width + 40 { p.x = -40 } else if p.x < -40 { p.x = size.width + 40 }
            ps[i] = p

            switch kind {
            case .snow:
                let d = sz * p.r
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(color.opacity(cfg.opacity)))
            case .rain:
                var path = Path(); path.move(to: CGPoint(x: p.x, y: p.y))
                path.addLine(to: CGPoint(x: p.x - sx * sz * 4, y: p.y - sy * sz * 4))
                ctx.stroke(path, with: .color(color.opacity(cfg.opacity)), lineWidth: max(0.8, sz * 0.2))
            case .leaves:
                var c = ctx
                c.translateBy(x: p.x, y: p.y); c.rotate(by: .radians(p.rot))
                c.scaleBy(x: 1, y: CGFloat(abs(cos(p.rot * 0.7 + p.phase))) * 0.7 + 0.3)
                let L = sz * p.r * 2
                c.fill(Path(ellipseIn: CGRect(x: -L / 2, y: -L / 4, width: L, height: L / 2)), with: .color(color.opacity(cfg.opacity * Double(0.7 + 0.3 * p.r))))
            case .custom:
                var c = ctx
                c.opacity = cfg.opacity
                c.translateBy(x: p.x, y: p.y); c.rotate(by: .radians(p.rot * 0.5))
                let d = sz * p.r
                if let res { c.draw(res, in: CGRect(x: -d / 2, y: -d / 2, width: d, height: d)) }
                else { c.fill(Path(ellipseIn: CGRect(x: -d / 4, y: -d / 4, width: d / 2, height: d / 2)), with: .color(.white)) }
            case .off: break
            }
        }
    }
}

struct ParticlesView: View {
    @EnvironmentObject var settings: SettingsStore
    @StateObject private var engine = Ambient()
    var body: some View {
        let s = settings.s
        let kind = s.particleKind
        if kind != .off {
            let cfg = s.config(kind)
            let img = kind == .custom ? Media.image(s.particleImage) : nil
            TimelineView(.animation(minimumInterval: 1.0 / 40)) { tl in
                Canvas { ctx, size in engine.render(&ctx, size: size, date: tl.date, kind: kind, cfg: cfg, image: img) }
            }
            .ignoresSafeArea().allowsHitTesting(false)
        }
    }
}

// MARK: - Tap bursts

final class BurstModel: ObservableObject {
    struct B { var p: CGPoint; var v: CGVector; var life: Double; var maxLife: Double; var size: CGFloat
        var glyph: String?; var shape: Int; var color: Color; var g: CGFloat; var rot: Double }
    @Published var active = false
    var bs: [B] = []
    var last = 0.0

    func emit(at p: CGPoint, kind: TapEffect) {
        guard kind != .none else { return }
        last = Date().timeIntervalSinceReferenceDate
        for _ in 0..<16 {
            let a = Double.random(in: 0...(2 * .pi)), sp = CGFloat.random(in: 70...240), m = Double.random(in: 0.6...1.1)
            var b = B(p: p, v: CGVector(dx: CGFloat(cos(a)) * sp, dy: CGFloat(sin(a)) * sp - 60), life: m, maxLife: m,
                      size: .random(in: 10...18), glyph: nil, shape: 0, color: .white, g: 0, rot: .random(in: 0...6))
            switch kind {
            case .sparkles: b.glyph = "✦"; b.color = [Color.yellow, .white, .cyan, .pink].randomElement()!
            case .snow: b.size = .random(in: 3...6); b.g = 160; b.v.dx *= 0.4; b.v.dy = abs(b.v.dy) * 0.3
            case .hearts: b.glyph = "♥"; b.color = [Color.pink, .red].randomElement()!; b.g = -60
            case .stars: b.glyph = "★"; b.color = .yellow
            case .confetti: b.shape = 2; b.g = 320; b.color = [Color.red, .blue, .green, .yellow, .purple, .orange].randomElement()!
            case .bubbles: b.shape = 1; b.size = .random(in: 6...14); b.g = -90; b.color = .cyan; b.v.dx *= 0.4
            case .none: break
            }
            bs.append(b)
        }
        active = true
    }

    func render(_ ctx: inout GraphicsContext, date: Date) {
        let t = date.timeIntervalSinceReferenceDate
        let dt = CGFloat(min(max(t - last, 0), 0.05)); last = t
        for i in bs.indices {
            bs[i].life -= Double(dt); bs[i].v.dy += bs[i].g * dt
            bs[i].p.x += bs[i].v.dx * dt; bs[i].p.y += bs[i].v.dy * dt; bs[i].rot += Double(dt) * 6
        }
        bs.removeAll { $0.life <= 0 }
        for b in bs {
            var c = ctx
            c.opacity = max(0, b.life / b.maxLife)
            if let g = b.glyph {
                c.draw(c.resolve(Text(g).font(.system(size: b.size)).foregroundColor(b.color)), at: b.p)
            } else if b.shape == 1 {
                c.stroke(Path(ellipseIn: CGRect(x: b.p.x - b.size / 2, y: b.p.y - b.size / 2, width: b.size, height: b.size)), with: .color(b.color), lineWidth: 1.5)
            } else if b.shape == 2 {
                c.translateBy(x: b.p.x, y: b.p.y); c.rotate(by: .radians(b.rot))
                c.fill(Path(CGRect(x: -b.size * 0.3, y: -b.size * 0.15, width: b.size * 0.6, height: b.size * 0.3)), with: .color(b.color))
            } else {
                c.fill(Path(ellipseIn: CGRect(x: b.p.x - b.size / 2, y: b.p.y - b.size / 2, width: b.size, height: b.size)), with: .color(b.color))
            }
        }
        if bs.isEmpty { DispatchQueue.main.async { if self.bs.isEmpty { self.active = false } } }
    }
}

struct BurstView: View {
    @EnvironmentObject var m: BurstModel
    var body: some View {
        TimelineView(.animation(paused: !m.active)) { tl in
            Canvas { ctx, _ in m.render(&ctx, date: tl.date) }
        }.allowsHitTesting(false)
    }
}

// MARK: - Pet

final class PetModel: ObservableObject {
    enum St { case ground(String), air, climb(Bool) }
    var platforms: [String: CGRect] = [:]
    var st: St = .air
    var pos = CGPoint(x: 100, y: 100)
    var vel = CGVector.zero
    var facing: CGFloat = 1
    var hop: CGFloat = 0
    var placed = false
    var bubble: String?
    private var walk: CGFloat = 0
    private var climbDir: CGFloat = -1
    private var nextAction = 0.0, climbUntil = 0.0, last = 0.0, nextBubble = 0.0, bubbleUntil = 0.0
    private let g: CGFloat = 1800

    var rotation: Double { if case .climb(let left) = st { return left ? 90 : -90 }; return 0 }

    private func pick(_ text: String) -> String {
        let list = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (list.isEmpty ? ["grrr", "mhh"] : list).randomElement()!
    }

    func step(now: Double, area: CGSize, size: CGFloat, every: Double, text: String) {
        let W = area.width, H = area.height, half = size / 2, floorY = H - 4
        if !placed {
            placed = true; pos = CGPoint(x: W / 2, y: 120); vel = .zero; st = .air
            last = now; nextBubble = now + max(1, every); return
        }
        let dt = CGFloat(min(max(now - last, 0), 0.05)); last = now
        guard dt > 0 else { return }

        if bubble != nil && now > bubbleUntil { bubble = nil }
        if now >= nextBubble {
            nextBubble = now + max(1, every); bubble = pick(text); bubbleUntil = now + min(2.5, max(1, every * 0.8))
        }
        hop = 0

        switch st {
        case .ground(let id):
            let rect: CGRect
            if id == "floor" { rect = CGRect(x: 0, y: floorY, width: W, height: 10) }
            else if let r = platforms[id] { rect = r }
            else { st = .air; vel = .zero; return }
            pos.y = rect.minY
            pos.x += walk * 70 * dt
            if walk != 0 { facing = walk; hop = -abs(sin(CGFloat(now) * 12)) * 5 }
            if id == "floor" {
                pos.x = min(max(pos.x, half), W - half)
                if walk != 0 && (pos.x <= half || pos.x >= W - half) {
                    if Bool.random() { st = .climb(pos.x <= half); climbDir = -1; climbUntil = now + .random(in: 1.5...3.5); return }
                    walk = -walk
                }
            } else if pos.x < rect.minX || pos.x > rect.maxX {
                st = .air; vel = CGVector(dx: walk * 70, dy: 0); return
            }
            if now >= nextAction {
                nextAction = now + .random(in: 1.0...2.8)
                if Double.random(in: 0..<1) < 0.35 { walk = [-1, 0, 1].randomElement()! } else { jump(area, half) }
            }
        case .air:
            vel.dy += g * dt
            let prevY = pos.y
            pos.x += vel.dx * dt; pos.y += vel.dy * dt
            if vel.dx != 0 { facing = vel.dx > 0 ? 1 : -1 }
            if pos.x <= half || pos.x >= W - half {
                let left = pos.x <= half
                pos.x = left ? half : W - half
                if Bool.random() && pos.y > 140 && pos.y < H - 20 {
                    st = .climb(left); climbDir = Bool.random() ? -1 : 1; climbUntil = now + .random(in: 1.5...3.5); vel = .zero; return
                }
                vel.dx = -vel.dx * 0.5
            }
            if vel.dy > 0 {
                for (id, r) in platforms where r.width >= 20 && prevY <= r.minY + 1 && pos.y >= r.minY && pos.x >= r.minX && pos.x <= r.maxX {
                    st = .ground(id); pos.y = r.minY; vel = .zero; nextAction = now + .random(in: 0.5...1.5); return
                }
                if pos.y >= floorY { pos.y = floorY; st = .ground("floor"); vel = .zero; nextAction = now + 1 }
            }
        case .climb(let left):
            pos.x = left ? half : W - half
            pos.y += climbDir * 70 * dt
            if pos.y < 140 { pos.y = 140; climbDir = 1 }
            if pos.y >= floorY { pos.y = floorY; st = .ground("floor"); walk = left ? 1 : -1; return }
            if now >= climbUntil {
                vel = CGVector(dx: left ? 300 : -300, dy: -520); facing = left ? 1 : -1; st = .air
            }
        }
    }

    private func jump(_ area: CGSize, _ half: CGFloat) {
        walk = 0
        var targets: [CGPoint] = []
        for (id, r) in platforms where r.width >= 40 && r.minY > 80 && r.minY < area.height {
            if case .ground(let cur) = st, cur == id { continue }
            let tx = CGFloat.random(in: (r.minX + 15)...(r.maxX - 15))
            if abs(tx - pos.x) < 330 && r.minY - pos.y > -330 { targets.append(CGPoint(x: tx, y: r.minY)) }
        }
        targets.append(CGPoint(x: half, y: max(160, pos.y - .random(in: 40...200))))
        targets.append(CGPoint(x: area.width - half, y: max(160, pos.y - .random(in: 40...200))))
        targets.append(CGPoint(x: .random(in: half...(area.width - half)), y: area.height - 4))
        let t = targets.randomElement()!, T: CGFloat = 0.7
        vel = CGVector(dx: (t.x - pos.x) / T, dy: max(((t.y - pos.y) - 0.5 * g * T * T) / T, -1250))
        facing = vel.dx >= 0 ? 1 : -1
        st = .air
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.closeSubpath(); return p
    }
}

struct PetView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var pet: PetModel
    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 45)) { tl in
                let s = settings.s
                let size = CGFloat(s.petSize)
                let _ = pet.step(now: tl.date.timeIntervalSinceReferenceDate, area: geo.size, size: size, every: s.bubbleEvery, text: s.bubbleText)
                let c = CGPoint(x: pet.pos.x, y: pet.pos.y - size / 2 + pet.hop)
                ZStack {
                    Group {
                        if let img = Media.image(s.petImage) { Image(uiImage: img).resizable().scaledToFit() }
                        else { Text("🐱").font(.system(size: size * 0.85)) }
                    }
                    .frame(width: size, height: size)
                    .scaleEffect(x: pet.facing, y: 1)
                    .rotationEffect(.degrees(pet.rotation))
                    .position(c)
                    if let b = pet.bubble {
                        Text(b).font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundColor(.black)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(alignment: .bottom) { Triangle().fill(Color.white).frame(width: 12, height: 7).offset(y: 6) }
                            .position(x: min(max(c.x, 50), geo.size.width - 50), y: max(c.y - size / 2 - 22, 30))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .onDisappear { pet.placed = false }
    }
}

// MARK: - Background

final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct LoopingVideo: UIViewRepresentable {
    let url: URL
    final class Coord { var player: AVQueuePlayer?; var looper: AVPlayerLooper? }
    func makeCoordinator() -> Coord { Coord() }
    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView(), p = AVQueuePlayer()
        p.isMuted = true
        context.coordinator.looper = AVPlayerLooper(player: p, templateItem: AVPlayerItem(url: url))
        context.coordinator.player = p
        v.playerLayer.player = p; v.playerLayer.videoGravity = .resizeAspectFill
        p.play(); return v
    }
    func updateUIView(_ v: PlayerUIView, context: Context) {}
    static func dismantleUIView(_ v: PlayerUIView, coordinator: Coord) { coordinator.player?.pause() }
}

struct BackgroundView: View {
    @EnvironmentObject var settings: SettingsStore
    var body: some View {
        let s = settings.s
        ZStack {
            Color(hex: s.bgColor)
            if let f = s.bgFile {
                if s.bgIsVideo { LoopingVideo(url: Media.url(f)).id(f) }
                else if let img = Media.image(f) {
                    Color.clear.overlay(Image(uiImage: img).resizable().scaledToFill()).clipped()
                }
            }
        }.ignoresSafeArea()
    }
}
