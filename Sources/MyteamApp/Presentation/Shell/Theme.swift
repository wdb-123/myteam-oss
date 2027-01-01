import SwiftUI
import MyteamCore

enum Palette {
    static let canvas = Color(red: 0.957, green: 0.944, blue: 0.915)
    static let paper = Color(red: 0.995, green: 0.978, blue: 0.935)
    static let page = Color(red: 0.999, green: 0.991, blue: 0.964)
    static let rule = Color(red: 0.67, green: 0.55, blue: 0.41)
    static let tan = Color(red: 0.94, green: 0.88, blue: 0.77)
    static let ink = Color(red: 0.19, green: 0.16, blue: 0.13)
    static let fine = Color(red: 0.39, green: 0.33, blue: 0.27)
    static let blue = Color(red: 0.12, green: 0.35, blue: 0.78)
}

struct CutFrame: Shape {
    var corner: CGFloat = 7
    func path(in r: CGRect) -> Path {
        let c = min(corner, r.width / 2, r.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY))
        for point in [CGPoint(x: r.maxX - c, y: r.minY), CGPoint(x: r.maxX, y: r.minY + c),
                      CGPoint(x: r.maxX, y: r.maxY - c), CGPoint(x: r.maxX - c, y: r.maxY),
                      CGPoint(x: r.minX + c, y: r.maxY), CGPoint(x: r.minX, y: r.maxY - c),
                      CGPoint(x: r.minX, y: r.minY + c)] { p.addLine(to: point) }
        p.closeSubpath()
        return p
    }
}

extension View {
    func RPGFrame(_ fill: Color = Palette.paper, visible: Bool = true) -> some View {
        self.background(visible ? fill : Color.clear, in: CutFrame())
            .overlay { if visible { CutFrame().strokeBorderApproximation().allowsHitTesting(false) } }
    }
}

private extension CutFrame {
    func strokeBorderApproximation() -> some View {
        self.stroke(Palette.rule.opacity(0.82), lineWidth: 1)
            .overlay { self.stroke(Palette.rule.opacity(0.22), lineWidth: 1).padding(3) }
    }
}

/// Display a clipped rectangle of the approved concept as a portrait, without
/// modifying the source image. Coords are for the bundled 1585 × 992 art sheet.
struct Portrait: View {
    let index: Int
    let edge: CGFloat
    private var running = false
    init(role: Role, edge: CGFloat, running: Bool = false) {
        self.init(index: role.index, edge: edge)
        self.running = running
    }
    init(index: Int, edge: CGFloat) {
        self.index = index
        self.edge = edge
    }
    // Both signed app and SwiftPM command-line builds locate resources beside the app.
    static let resources = Bundle.main.url(forResource: "Myteam_MyteamApp", withExtension: "bundle").flatMap(Bundle.init(url:))
        ?? Bundle(url: Bundle.main.bundleURL.appendingPathComponent("Myteam_MyteamApp.bundle"))
        ?? Bundle.main
    private static func artwork(_ name: String) -> NSImage? {
        resources.url(forResource: name, withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }
    private static let sheet = artwork("role-art")
    static let pokemonImages = Dictionary(uniqueKeysWithValues: EmployeeAvatar.pokemon.compactMap { avatar in
        artwork(avatar.asset).map { (avatar.id, $0) }
    })

    var body: some View {
        if running {
            RunningPortrait(index: index, edge: edge)
        } else {
            still
        }
    }

    fileprivate var still: some View {
        ZStack(alignment: .topLeading) {
            if let image = Self.pokemonImages[index] {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: edge, height: edge)
            } else if EmployeeAvatar.robots.contains(index), let sheet = Self.sheet {
                let ys: [CGFloat] = [73, 226, 374, 521, 665, 808]
                let x: CGFloat = index < 6 ? 21 : 1191
                let y = ys[index % 6]
                let scale = edge / 106
                Image(nsImage: sheet).resizable().interpolation(.high)
                    .frame(width: 1585 * scale, height: 992 * scale)
                    .offset(x: -x * scale, y: -y * scale)
            } else {
                Image(systemName: "person.crop.square").scaledFont(.title2).padding(8)
            }
        }
        .frame(width: edge, height: edge, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

struct RunningPortrait: View {
    let index: Int
    let edge: CGFloat
    var draft: Data? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        // Still worth watching beside another app. A minimised window stops.
        let active = phase != .background && !reduceMotion
        Group {
            let motion = AvatarMotion.forAvatar(index)
            // An empty draft means the user's own picture is about to be removed.
            let own = (draft ?? motion.data).flatMap { $0.isEmpty ? nil : $0 }
            if active, let data = own ?? motion.bundled {
                ZStack {
                    // For these avatars the bundled animation is only the job prop; the picture stays as it is.
                    if own == nil, !EmployeeAvatar.robots.contains(index) { Portrait(index: index, edge: edge).still }
                    AnimatedPortrait(data: data)
                }
                .frame(width: edge, height: edge)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Portrait(index: index, edge: edge).still
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "bolt.circle.fill")
                            .font(.system(size: max(12, edge * 0.32)))
                            .foregroundStyle(.white, Palette.blue)
                            .symbolEffect(.pulse, options: .repeating.speed(0.65), isActive: active)
                            .background(Palette.paper, in: Circle())
                    }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
