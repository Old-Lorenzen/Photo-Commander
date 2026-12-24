import SwiftUI

struct PhotoComandorColorWheel: View {
    var selectedNode: PhotoComandorColorNode?
    var isInteractive: Bool
    var onUpdateWedge: (Double, Double, Double, Double) -> Void

    @State private var dragStartHue: Double?
    @State private var dragStartSpread: Double?

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2.0
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)

            ZStack {
                // Full HSL Spectrum Wheel
                Circle()
                    .fill(
                        AngularGradient(
                            gradient: Gradient(colors: stride(from: 0.0, through: 1.0, by: 0.04).map {
                                Color(hue: $0, saturation: 0.88, brightness: 0.88)
                            }),
                            center: .center
                        )
                    )
                    .overlay(
                        RadialGradient(
                            gradient: Gradient(colors: [Color(pcHex: 0x3A3A3A), .clear]),
                            center: .center,
                            startRadius: 0,
                            endRadius: radius
                        )
                    )
                    .opacity(isInteractive ? 0.88 : 0.06)

                // Outer Studio Ring Bezel
                Circle()
                    .stroke(Color.white.opacity(0.32), lineWidth: 2.2)

                // Active Selection Wedge + Smoothness Falloff Outline (flips when inverted)
                if let node = selectedNode {
                    let half = node.hueRange / 2.0
                    let featherDeg = (node.smoothness / 100.0) * 22.0
                    let startAngle = Angle.degrees(node.isInverted ? node.baseHue + half : node.baseHue - half)
                    let endAngle = Angle.degrees(node.isInverted ? node.baseHue - half + 360.0 : node.baseHue + half)

                    // Outer feather arc (Smoothness indicator)
                    PhotoComandorWedgeShape(
                        startAngle: Angle.degrees(node.baseHue - half - featherDeg),
                        endAngle: Angle.degrees(node.baseHue + half + featherDeg),
                        innerRadiusRatio: max(0.02, node.satMin - 0.05),
                        outerRadiusRatio: min(0.99, node.satMax + 0.04)
                    )
                    .stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    // Core active wedge
                    PhotoComandorWedgeShape(
                        startAngle: startAngle,
                        endAngle: endAngle,
                        innerRadiusRatio: node.satMin,
                        outerRadiusRatio: node.satMax
                    )
                    .fill(Color.white.opacity(0.22))
                    .overlay(
                        PhotoComandorWedgeShape(
                            startAngle: startAngle,
                            endAngle: endAngle,
                            innerRadiusRatio: node.satMin,
                            outerRadiusRatio: node.satMax
                        )
                        .stroke(Color.white, lineWidth: 1.5)
                    )

                    // Center Hue Handle Dot
                    let midRad = node.baseHue * .pi / 180.0
                    let midDist = radius * ((node.satMin + node.satMax) / 2.0)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                        .position(
                            x: center.x + CGFloat(cos(midRad) * midDist),
                            y: center.y + CGFloat(sin(midRad) * midDist)
                        )
                }
            }
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isInteractive, let node = selectedNode else { return }
                        let dx = value.location.x - center.x
                        let dy = value.location.y - center.y
                        var angle = atan2(dy, dx) * 180.0 / .pi
                        if angle < 0 { angle += 360.0 }
                        let dist = min(1.0, hypot(dx, dy) / radius)

                        // Option-drag adjusts wedge angular width; normal drag moves hue & saturation band
                        if NSEvent.modifierFlags.contains(.option) {
                            let newSpan = max(10.0, min(180.0, dist * 160.0))
                            onUpdateWedge(node.baseHue, node.satMin, node.satMax, newSpan)
                        } else {
                            let newMin = max(0.05, dist - 0.24)
                            let newMax = min(0.98, dist + 0.24)
                            onUpdateWedge(angle, newMin, newMax, node.hueRange)
                        }
                    }
            )
        }
    }
}

struct PhotoComandorWedgeShape: Shape {
    var startAngle: Angle
    var endAngle: Angle
    var innerRadiusRatio: Double
    var outerRadiusRatio: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let maxR = min(rect.width, rect.height) / 2.0
        let rIn = maxR * innerRadiusRatio
        let rOut = maxR * outerRadiusRatio

        var p = Path()
        p.addArc(center: center, radius: rOut, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        p.addArc(center: center, radius: rIn, startAngle: endAngle, endAngle: startAngle, clockwise: true)
        p.closeSubpath()
        return p
    }
}

struct PhotoComandorSliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var isEnabled: Bool = true
    var centered: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(isEnabled ? 0.85 : 0.55))
                .frame(width: 72, alignment: .trailing)

            GeometryReader { geo in
                let width = geo.size.width
                let normalized = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
                let thumbX = max(5, min(width - 5, normalized * width))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .frame(height: 2.5)

                    if centered {
                        Rectangle()
                            .fill(Color.white.opacity(0.28))
                            .frame(width: 1, height: 6)
                            .position(x: width / 2, y: geo.size.height / 2)
                    }

                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(isEnabled ? Color(pcHex: 0x7A7A7A) : Color(pcHex: 0x454545))
                        .frame(width: 10, height: 8)
                        .position(x: thumbX, y: geo.size.height / 2)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            guard isEnabled else { return }
                            let pct = max(0, min(1, gesture.location.x / width))
                            value = range.lowerBound + Double(pct) * (range.upperBound - range.lowerBound)
                        }
                )
                .onTapGesture(count: 2) {
                    guard isEnabled else { return }
                    value = centered ? 0 : range.lowerBound
                }
            }
            .frame(height: 14)

            ZStack {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(pcHex: 0x1D1D1D))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                if isEnabled {
                    Text(String(format: "%.1f", value))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.white.opacity(0.85))
                }
            }
            .frame(width: 36, height: 16)
        }
        .padding(.horizontal, 10)
    }
}
