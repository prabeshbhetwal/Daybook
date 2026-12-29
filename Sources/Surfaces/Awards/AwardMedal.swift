import SwiftUI

/// The silhouette, face and metal are shared by the cabinet, the opened medal,
/// the clipboard image and the HUD. The ring is the award's measured progress.
struct AwardMedal: View {
    let design: MedalDesign
    let earned: Bool
    let size: CGFloat
    var progress: Double? = nil
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let outline = MedalOutline(design: design)
        let faceSize = size * (progress == nil ? 0.91 : 0.72)
        let edge = earned ? design.edge : StoryStyle.supportingInk
        let line = contrast == .increased ? 2.zoomed : 1
        ZStack {
            if let progress {
                Circle().strokeBorder(StoryStyle.emptyMark, lineWidth: line)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(StoryStyle.action, style: StrokeStyle(lineWidth: 2.zoomed, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1)
            }
            ZStack {
                outline.fill(earned ? AnyShapeStyle(design.metal) : AnyShapeStyle(Tokens.Colour.elevated))
                outline.stroke(edge, lineWidth: line)
                outline.stroke(earned ? design.engraving.opacity(0.48) : StoryStyle.emptyMark, lineWidth: line)
                    .scaleEffect(0.81)
                Image(systemName: design.symbol)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(earned ? design.engraving : StoryStyle.supportingInk)
                    .frame(width: faceSize * 0.37, height: faceSize * 0.37)
            }
            .frame(width: faceSize, height: faceSize)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct MedalDesign: Equatable {
    enum Outline { case round, oval, shield, arch, cutSquare, sun, seal, hexagon, octagon, diamond, crest, keystone, pennant }
    enum Metal { case brass, silver, bronze, copper, slate, jade, enamel }

    let outline: Outline
    let symbol: String
    let finish: Metal
    /// Goal medals keep a consistent family, with turns of the pennant keyed
    /// to the stable goal ID so different goals can be recognised in the cabinet.
    var pennantTurn = 0

    init(_ outline: Outline, _ symbol: String, _ finish: Metal) {
        self.outline = outline
        self.symbol = symbol
        self.finish = finish
    }

    init(award: Award) {
        switch award.id {
        case "goal-run": self.init(.shield, "target", .enamel)
        case "longest-stretch": self.init(.arch, "flame.fill", .copper)
        case "active-days": self.init(.cutSquare, "calendar", .slate)
        case "steady-focus": self.init(.oval, "calendar.badge.clock", .jade)
        case "credited-day": self.init(.sun, "sun.max.fill", .brass)
        case "perfect-week": self.init(.seal, "checkmark", .silver)
        case Awards.tierID(10): self.init(.round, "leaf.fill", .copper)
        case Awards.tierID(50): self.init(.hexagon, "hammer.fill", .bronze)
        case Awards.tierID(100): self.init(.octagon, "hourglass", .silver)
        case Awards.tierID(250): self.init(.diamond, "mountain.2.fill", .brass)
        case Awards.tierID(500): self.init(.crest, "tree.fill", .jade)
        case Awards.tierID(1_000): self.init(.keystone, "sun.horizon.fill", .brass)
        default:
            self.init(.pennant, award.symbolName, .enamel)
            pennantTurn = award.id.utf8.reduce(0) { ($0 + Int($1)) % 4 }
        }
    }

    static let dailyGoal = MedalDesign(.seal, "checkmark", .brass)
    static let finishLine = MedalDesign(.round, "flag.checkered", .jade)

    private var stops: (Color, Color) {
        switch finish {
        case .brass: return (Color(red: 1, green: 0.91, blue: 0.65), Color(red: 0.78, green: 0.56, blue: 0.25))
        case .silver: return (Color(red: 0.95, green: 0.97, blue: 1), Color(red: 0.61, green: 0.72, blue: 0.81))
        case .bronze: return (Color(red: 0.95, green: 0.81, blue: 0.64), Color(red: 0.68, green: 0.50, blue: 0.31))
        case .copper: return (Color(red: 1, green: 0.89, blue: 0.82), Color(red: 0.80, green: 0.56, blue: 0.45))
        case .slate: return (Color(red: 0.86, green: 0.92, blue: 0.96), Color(red: 0.57, green: 0.71, blue: 0.79))
        case .jade: return (Color(red: 0.87, green: 0.96, blue: 0.88), Color(red: 0.51, green: 0.73, blue: 0.61))
        case .enamel: return (Color(red: 0.92, green: 0.91, blue: 1), Color(red: 0.68, green: 0.67, blue: 0.86))
        }
    }

    var metal: LinearGradient {
        LinearGradient(stops: [.init(color: stops.0, location: 0), .init(color: stops.1, location: 0.56),
                               .init(color: stops.0, location: 0.60), .init(color: stops.1, location: 1)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var edge: Color { Color(red: 0.41, green: 0.33, blue: 0.25) }
    var engraving: Color { Color(red: 0.21, green: 0.17, blue: 0.13) }
}

private struct MedalOutline: Shape {
    let design: MedalDesign

    func path(in rect: CGRect) -> Path {
        let points: [(CGFloat, CGFloat)]
        switch design.outline {
        case .round: return Path(ellipseIn: rect)
        case .oval: return Path(ellipseIn: rect.insetBy(dx: rect.width * 0.14, dy: 0))
        case .shield: points = [(0.06, 0.10), (0.5, 0), (0.94, 0.10), (0.88, 0.62), (0.73, 0.84), (0.5, 1), (0.27, 0.84), (0.12, 0.62)]
        case .arch: points = [(0.5, 0), (0.71, 0.12), (0.86, 0.32), (0.86, 0.91), (0.72, 1), (0.28, 1), (0.14, 0.91), (0.14, 0.32), (0.29, 0.12)]
        case .cutSquare: points = [(0.18, 0.10), (0.82, 0.10), (0.96, 0.24), (0.96, 0.76), (0.82, 0.90), (0.18, 0.90), (0.04, 0.76), (0.04, 0.24)]
        case .sun: points = radial(24, alternating: 0.83)
        case .seal: points = radial(16, alternating: 0.93)
        case .hexagon: points = radial(6, alternating: 1)
        case .octagon: points = radial(8, alternating: 1, offset: .pi / 8)
        case .diamond: points = [(0.5, 0), (0.98, 0.5), (0.5, 1), (0.02, 0.5)]
        case .crest: points = [(0.5, 0), (0.69, 0.12), (0.93, 0.09), (0.90, 0.44), (1, 0.72), (0.78, 0.76), (0.72, 0.93), (0.5, 1), (0.28, 0.93), (0.22, 0.76), (0, 0.72), (0.10, 0.44), (0.07, 0.09), (0.31, 0.12)]
        case .keystone: points = [(0.09, 0.15), (0.32, 0.15), (0.4, 0), (0.6, 0), (0.68, 0.15), (0.91, 0.15), (0.81, 0.80), (0.65, 0.97), (0.35, 0.97), (0.19, 0.80)]
        case .pennant:
            let pennant: [(CGFloat, CGFloat)] = [(0.11, 0.07), (0.91, 0.07), (0.91, 0.88), (0.50, 0.73), (0.11, 0.88)]
            points = pennant.map { point in
                switch design.pennantTurn {
                case 1: return (1 - point.1, point.0)
                case 2: return (1 - point.0, 1 - point.1)
                case 3: return (point.1, 1 - point.0)
                default: return point
                }
            }
        }
        return Path { path in
            path.addLines(points.map { CGPoint(x: rect.minX + $0.0 * rect.width, y: rect.minY + $0.1 * rect.height) })
            path.closeSubpath()
        }
    }

    private func radial(_ count: Int, alternating: CGFloat, offset: CGFloat = 0) -> [(CGFloat, CGFloat)] {
        (0..<count).map { index in
            let angle = CGFloat(index) * 2 * .pi / CGFloat(count) - .pi / 2 + offset
            let radius = 0.5 * (index.isMultiple(of: 2) ? 1 : alternating)
            return (0.5 + radius * cos(angle), 0.5 + radius * sin(angle))
        }
    }
}
