import SwiftUI

struct HistoryGridPalette: Equatable {
    let fills: [Color.Resolved]
    let coming: Color.Resolved
    let contrastLine: Color.Resolved?
    let scale: CGFloat

    init(environment: EnvironmentValues) {
        fills = HistoryFocusStep.allCases.map { FocusRamp.fill($0).resolve(in: environment) }
        coming = FocusRamp.toCome.resolve(in: environment)
        contrastLine = environment.colorSchemeContrast == .increased
            ? Tokens.Colour.line.resolve(in: environment) : nil
        scale = environment.displayScale
    }
}

/// Retain one small bitmap per month. Scrolling, spotlight and pointer outlines
/// composite the bitmap without running a drawing closure for its days.
struct HistoryGridMonthInk: View {
    let artwork: Artwork
    let rasterMemo: RasterMemo

    var body: some View {
        if let bitmap = rasterMemo.image(for: artwork) {
            Image(decorative: bitmap, scale: artwork.palette.scale)
                .frame(width: artwork.size.width, height: artwork.size.height, alignment: .topLeading)
        }
    }

    @MainActor
    final class RasterMemo {
        private var entry: (artwork: Artwork, image: CGImage?)?

        func image(for artwork: Artwork) -> CGImage? {
            if let entry, entry.artwork == artwork { return entry.image }
            let image = artwork.rasterize()
            entry = (artwork, image)
            return image
        }
    }

    struct Artwork: Equatable {
        let kinds: [HistoryGridCell.Kind]
        let days: HistoryGridDays
        let cellSize: CGFloat
        let cornerRadius: CGFloat
        let palette: HistoryGridPalette

        var size: CGSize { days.size(count: kinds.count) }

        fileprivate func rasterize() -> CGImage? {
            #if DAYBOOK_VERIFICATION
            HistoryPerformance.count("grid.ink.raster")
            #endif
            let width = Int(ceil(size.width * palette.scale))
            let height = Int(ceil(size.height * palette.scale))
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let linearSpace = CGColorSpace(name: CGColorSpace.linearSRGB),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: palette.scale, y: -palette.scale)

            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let inset = (days.hitSize - cellSize) / 2
            let mark = CGRect(x: inset, y: inset, width: cellSize, height: cellSize)
            let fill = shape.path(in: mark)
            let outline = shape.inset(by: 0.5).path(in: mark)
            var fills = Array(repeating: Path(), count: palette.fills.count)
            var coming = Path()
            var contrastLines = Path()
            for (index, kind) in kinds.enumerated() {
                let origin = days.origin(at: index)
                let offset = CGAffineTransform(translationX: origin.x, y: origin.y)
                switch kind {
                case .recorded(let step):
                    fills[step.rawValue].addPath(fill, transform: offset)
                    if palette.contrastLine != nil, step != .none {
                        contrastLines.addPath(outline, transform: offset)
                    }
                case .toCome:
                    coming.addPath(outline, transform: offset)
                }
            }
            func ink(_ color: Color.Resolved) -> CGColor {
                CGColor(colorSpace: linearSpace, components: [
                    CGFloat(color.linearRed), CGFloat(color.linearGreen), CGFloat(color.linearBlue), CGFloat(color.opacity)
                ]) ?? .clear
            }
            for (path, color) in zip(fills, palette.fills) where !path.isEmpty {
                context.setFillColor(ink(color))
                context.addPath(path.cgPath)
                context.fillPath()
            }
            context.setLineWidth(1)
            context.setStrokeColor(ink(palette.coming))
            context.addPath(coming.cgPath)
            context.strokePath()
            if let line = palette.contrastLine {
                context.setStrokeColor(ink(line))
                context.addPath(contrastLines.cgPath)
                context.strokePath()
            }
            return context.makeImage()
        }
    }
}

struct HistoryGridSpotlight: ViewModifier {
    let lowering: HistoryGridDimming
    let days: HistoryGridDays
    let reduceMotion: Bool

    private var litColumns: [CGRect] {
        guard case .partial(let visible) = lowering else { return [] }
        return days.columnRects(for: visible)
    }

    func body(content: Content) -> some View {
        content.mask(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rectangle().opacity(lowering == .clear ? 1 : 0.4)
                ForEach(litColumns, id: \.origin.x) { rect in
                    Rectangle()
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .transition(.opacity)
                }
            }
            .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion), value: lowering)
        }
    }
}
