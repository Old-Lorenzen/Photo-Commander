import SwiftUI

struct PhotoComandorDarktableScopeCanvas: View {
    @ObservedObject var analyzer: DarktableScopeAnalyzer
    let mode: DarktableScopeMode
    let isLogScale: Bool
    let showR: Bool
    let showG: Bool
    let showB: Bool

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height

            // Reference graticule
            var grid = Path()
            if mode == .vectorscope {
                let r = min(w, h) * 0.46
                let cx = w * 0.5, cy = h * 0.5
                grid.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
                grid.addEllipse(in: CGRect(x: cx - r * 0.5, y: cy - r * 0.5, width: r, height: r))
                grid.move(to: CGPoint(x: cx - r, y: cy)); grid.addLine(to: CGPoint(x: cx + r, y: cy))
                grid.move(to: CGPoint(x: cx, y: cy - r)); grid.addLine(to: CGPoint(x: cx, y: cy + r))
                context.stroke(grid, with: .color(.white.opacity(0.14)), lineWidth: 0.75)

                // Darktable skin-tone indicator line (~123° in Cb/Cr space)
                var skinLine = Path()
                skinLine.move(to: CGPoint(x: cx, y: cy))
                skinLine.addLine(to: CGPoint(x: cx - r * 0.54, y: cy - r * 0.84))
                context.stroke(skinLine, with: .color(.orange.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            } else {
                for i in 1..<4 {
                    let x = w * CGFloat(i) / 4.0
                    grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: h))
                }
                for j in 1..<4 {
                    let y = h * CGFloat(j) / 4.0
                    grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: w, y: y))
                }
                context.stroke(grid, with: .color(.white.opacity(0.09)), lineWidth: 0.75)
            }

            switch mode {
            case .histogram:
                drawHistogram(context: &context, size: size)
            case .waveform:
                drawWaveform(context: &context, size: size, parade: false)
            case .parade:
                drawWaveform(context: &context, size: size, parade: true)
            case .vectorscope:
                drawVectorscope(context: &context, size: size)
            }
        }
    }

    private func scaleVal(_ v: Float, maxV: Float) -> CGFloat {
        guard maxV > 0, v > 0 else { return 0 }
        if isLogScale {
            return CGFloat(log1p(v) / log1p(maxV))
        }
        return CGFloat(v / maxV)
    }

    private func drawHistogram(context: inout GraphicsContext, size: CGSize) {
        let channels: [(Bool, [Float], Color)] = [
            (true, analyzer.lumaBins, Color.white.opacity(0.28)),
            (showR, analyzer.rBins, Color(red: 1.0, green: 0.25, blue: 0.25).opacity(0.55)),
            (showG, analyzer.gBins, Color(red: 0.22, green: 0.90, blue: 0.38).opacity(0.55)),
            (showB, analyzer.bBins, Color(red: 0.28, green: 0.58, blue: 1.0).opacity(0.60))
        ]
        let globalMax = max(1.0, [analyzer.rBins, analyzer.gBins, analyzer.bBins].flatMap { $0 }.max() ?? 1.0)

        for (enabled, bins, color) in channels where enabled {
            guard bins.count > 1 else { continue }
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height))
            for i in 0..<bins.count {
                let x = size.width * CGFloat(i) / CGFloat(bins.count - 1)
                let y = size.height * (1.0 - min(1.0, scaleVal(bins[i], maxV: globalMax)))
                path.addLine(to: CGPoint(x: x, y: y))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()

            var layer = context
            layer.blendMode = .screen
            layer.fill(path, with: .color(color))
            layer.stroke(path, with: .color(color.opacity(0.9)), lineWidth: 0.9)
        }
    }

    private func drawWaveform(context: inout GraphicsContext, size: CGSize, parade: Bool) {
        let cols = 64, rows = 32
        let planes: [(Bool, [[Float]], Color, Int)] = [
            (showR, analyzer.waveR, Color(red: 1.0, green: 0.28, blue: 0.28), 0),
            (showG, analyzer.waveG, Color(red: 0.25, green: 0.92, blue: 0.42), 1),
            (showB, analyzer.waveB, Color(red: 0.30, green: 0.62, blue: 1.0), 2)
        ]

        var layer = context
        layer.blendMode = .screen

        for (enabled, grid, color, slot) in planes where enabled {
            let xOffset = parade ? (size.width / 3.0) * CGFloat(slot) : 0
            let slotW = parade ? (size.width / 3.0) : size.width
            let cellW = slotW / CGFloat(cols)
            let cellH = size.height / CGFloat(rows)

            for c in 0..<cols {
                for r in 0..<rows {
                    let count = grid[c][r]
                    guard count > 0 else { continue }
                    let alpha = min(0.95, Double(scaleVal(count, maxV: 14.0)) * 0.9 + 0.12)
                    let rect = CGRect(
                        x: xOffset + CGFloat(c) * cellW,
                        y: size.height - CGFloat(r + 1) * cellH,
                        width: max(1.2, cellW),
                        height: max(1.2, cellH)
                    )
                    layer.fill(Path(rect), with: .color(color.opacity(alpha)))
                }
            }
        }
    }

    private func drawVectorscope(context: inout GraphicsContext, size: CGSize) {
        let dim = min(size.width, size.height) * 0.92
        let ox = (size.width - dim) * 0.5
        let oy = (size.height - dim) * 0.5
        let cell = dim / 48.0

        var layer = context
        layer.blendMode = .screen

        for x in 0..<48 {
            for y in 0..<48 {
                let v = analyzer.vectorGrid[x][y]
                guard v > 0 else { continue }
                let dx = Double(x - 24) / 24.0
                let dy = Double(24 - y) / 24.0
                let sat = min(1.0, hypot(dx, dy) * 1.4)
                var hue = atan2(dy, dx) / (2.0 * .pi)
                if hue < 0 { hue += 1.0 }
                let alpha = min(0.95, Double(scaleVal(v, maxV: 24.0)) * 0.9 + 0.15)
                let rect = CGRect(x: ox + CGFloat(x) * cell, y: oy + CGFloat(y) * cell, width: cell + 0.5, height: cell + 0.5)
                layer.fill(Path(rect), with: .color(Color(hue: hue, saturation: max(0.25, sat), brightness: 0.95).opacity(alpha)))
            }
        }
    }
}
