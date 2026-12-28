import SwiftUI

struct PhotoComandorToneCurveCanvas: View {
    @Binding var curves: RenderEdit.GcCurves
    let mode: PhotoComandorCurveMode
    var histogramImage: NSImage? = nil
    @Binding var selectedPointIndex: Int?
    var onInteractive: () -> Void
    var onCommit: () -> Void

    @State private var draggingSplitIndex: Int?

    private var activePoints: [[Double]] {
        switch mode {
        case .parametric, .rgb: return curves.rgb
        case .red:   return curves.red
        case .green: return curves.green
        case .blue:  return curves.blue
        }
    }

    private func setActivePoints(_ pts: [[Double]]) {
        let sorted = pts.sorted { $0[0] < $1[0] }
        switch mode {
        case .parametric, .rgb: curves.rgb = sorted
        case .red:   curves.red = sorted
        case .green: curves.green = sorted
        case .blue:  curves.blue = sorted
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.11, green: 0.11, blue: 0.11))

                if let hist = histogramImage {
                    Image(nsImage: hist)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: w, height: h)
                        .opacity(0.45)
                        .blendMode(.screen)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }

                if mode == .parametric {
                    let s0 = CGFloat(curves.parametric.splits.count >= 3 ? curves.parametric.splits[0] : 0.25)
                    let s1 = CGFloat(curves.parametric.splits.count >= 3 ? curves.parametric.splits[1] : 0.50)
                    let s2 = CGFloat(curves.parametric.splits.count >= 3 ? curves.parametric.splits[2] : 0.75)

                    HStack(spacing: 0) {
                        Color.white.opacity(0.02).frame(width: w * s0)
                        Color.white.opacity(0.05).frame(width: w * max(0, s1 - s0))
                        Color.white.opacity(0.02).frame(width: w * max(0, s2 - s1))
                        Color.white.opacity(0.05).frame(width: w * max(0, 1.0 - s2))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }

                Path { path in
                    for i in 1..<4 {
                        let gx = w * CGFloat(i) / 4.0
                        let gy = h * CGFloat(i) / 4.0
                        path.move(to: CGPoint(x: gx, y: 0))
                        path.addLine(to: CGPoint(x: gx, y: h))
                        path.move(to: CGPoint(x: 0, y: gy))
                        path.addLine(to: CGPoint(x: w, y: gy))
                    }
                    path.move(to: CGPoint(x: 0, y: h))
                    path.addLine(to: CGPoint(x: w, y: 0))
                }
                .stroke(Color.white.opacity(0.12), lineWidth: 0.8)

                if mode != .parametric {
                    ForEach([PhotoComandorCurveMode.red, .green, .blue].filter { $0 != mode }, id: \.self) { ch in
                        let pts = ch == .red ? curves.red : (ch == .green ? curves.green : curves.blue)
                        curvePath(width: w, height: h) { x in PhotoComandorSpline.evaluate(points: pts, at: x) }
                            .stroke(ch.strokeColor.opacity(0.28), lineWidth: 1.0)
                    }
                }

                curvePath(width: w, height: h) { x in
                    mode == .parametric
                        ? PhotoComandorSpline.evaluateParametric(curves.parametric, at: x)
                        : PhotoComandorSpline.evaluate(points: activePoints, at: x)
                }
                .stroke(mode.strokeColor, lineWidth: 1.8)

                if mode == .parametric {
                    let splits = curves.parametric.splits.count >= 3 ? curves.parametric.splits : [0.25, 0.50, 0.75]
                    ForEach(0..<3, id: \.self) { idx in
                        let sx = w * CGFloat(splits[idx])
                        Path { p in
                            p.move(to: CGPoint(x: sx, y: h - 10))
                            p.addLine(to: CGPoint(x: sx - 5, y: h))
                            p.addLine(to: CGPoint(x: sx + 5, y: h))
                            p.closeSubpath()
                        }
                        .fill(draggingSplitIndex == idx ? Color.orange : Color.white.opacity(0.75))
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { g in
                                    draggingSplitIndex = idx
                                    var updated = curves.parametric.splits.count >= 3 ? curves.parametric.splits : [0.25, 0.50, 0.75]
                                    let minB = idx == 0 ? 0.08 : updated[idx - 1] + 0.08
                                    let maxB = idx == 2 ? 0.92 : updated[idx + 1] - 0.08
                                    updated[idx] = min(maxB, max(minB, Double(g.location.x / w)))
                                    curves.parametric.splits = updated
                                    curves.enabled = true
                                    onInteractive()
                                }
                                .onEnded { _ in draggingSplitIndex = nil; onCommit() }
                        )
                    }
                }

                if mode != .parametric {
                    ForEach(Array(activePoints.enumerated()), id: \.offset) { idx, pt in
                        let px = w * CGFloat(pt[0])
                        let py = h * CGFloat(1.0 - pt[1])
                        let isSel = selectedPointIndex == idx

                        Circle()
                            .fill(isSel ? Color.orange : Color(white: 0.15))
                            .frame(width: isSel ? 9 : 7.5, height: isSel ? 9 : 7.5)
                            .overlay(Circle().stroke(mode.strokeColor, lineWidth: 1.5))
                            .position(x: px, y: py)
                            .onTapGesture(count: 2) {
                                guard idx > 0 && idx < activePoints.count - 1 else { return }
                                var copy = activePoints
                                copy.remove(at: idx)
                                selectedPointIndex = nil
                                setActivePoints(copy)
                                onCommit()
                            }
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { g in
                                        selectedPointIndex = idx
                                        var copy = activePoints
                                        let nx = min(1.0, max(0.0, Double(g.location.x / w)))
                                        let ny = min(1.0, max(0.0, 1.0 - Double(g.location.y / h)))
                                        let minX = idx == 0 ? 0.0 : copy[idx - 1][0] + 0.015
                                        let maxX = idx == copy.count - 1 ? 1.0 : copy[idx + 1][0] - 0.015
                                        copy[idx] = [min(maxX, max(minX, nx)), ny]
                                        curves.enabled = true
                                        setActivePoints(copy)
                                        onInteractive()
                                    }
                                    .onEnded { _ in onCommit() }
                            )
                    }
                }

                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard mode != .parametric else { return }
                let nx = min(0.98, max(0.02, Double(location.x / w)))
                let ny = min(1.0, max(0.0, 1.0 - Double(location.y / h)))
                var copy = activePoints
                if let nearIdx = copy.firstIndex(where: { hypot(($0[0] - nx) * Double(w), ($0[1] - ny) * Double(h)) < 10.0 }) {
                    selectedPointIndex = nearIdx
                } else {
                    copy.append([nx, ny])
                    copy.sort { $0[0] < $1[0] }
                    selectedPointIndex = copy.firstIndex(where: { abs($0[0] - nx) < 1e-5 })
                    curves.enabled = true
                    setActivePoints(copy)
                    onCommit()
                }
            }
        }
        .frame(height: 188)
    }

    private func curvePath(width: CGFloat, height: CGFloat, eval: (Double) -> Double) -> Path {
        Path { p in
            for i in 0...64 {
                let t = Double(i) / 64.0
                let pt = CGPoint(x: width * CGFloat(t), y: height * CGFloat(1.0 - eval(t)))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
        }
    }
}
