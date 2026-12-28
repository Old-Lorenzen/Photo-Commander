import SwiftUI

enum PhotoComandorCurveMode: String, CaseIterable, Identifiable {
    case parametric = "Parametric"
    case rgb = "RGB"
    case red = "Red"
    case green = "Green"
    case blue = "Blue"
    var id: String { rawValue }

    var strokeColor: Color {
        switch self {
        case .parametric, .rgb: return .white
        case .red:   return Color(red: 0.95, green: 0.30, blue: 0.30)
        case .green: return Color(red: 0.25, green: 0.85, blue: 0.42)
        case .blue:  return Color(red: 0.32, green: 0.60, blue: 0.98)
        }
    }
}

enum PhotoComandorSpline {
    static func evaluate(points raw: [[Double]], at x: Double) -> Double {
        let pts = raw.filter { $0.count >= 2 }.sorted { $0[0] < $1[0] }
        guard let first = pts.first, let last = pts.last else { return x }
        if x <= first[0] { return first[1] }
        if x >= last[0] { return last[1] }
        if pts.count == 2 {
            let t = (x - pts[0][0]) / max(1e-6, pts[1][0] - pts[0][0])
            return pts[0][1] + t * (pts[1][1] - pts[0][1])
        }

        let n = pts.count
        var dx = [Double](repeating: 0, count: n - 1)
        var m = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            dx[i] = max(1e-6, pts[i + 1][0] - pts[i][0])
            m[i] = (pts[i + 1][1] - pts[i][1]) / dx[i]
        }

        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = m[0]
        tangents[n - 1] = m[n - 2]
        for i in 1..<(n - 1) {
            tangents[i] = (m[i - 1] * m[i] <= 0) ? 0 : (m[i - 1] + m[i]) * 0.5
        }

        for i in 0..<(n - 1) {
            if abs(m[i]) < 1e-6 {
                tangents[i] = 0
                tangents[i + 1] = 0
            } else {
                let a = tangents[i] / m[i]
                let b = tangents[i + 1] / m[i]
                let h = hypot(a, b)
                if h > 3.0 {
                    let tau = 3.0 / h
                    tangents[i] = tau * a * m[i]
                    tangents[i + 1] = tau * b * m[i]
                }
            }
        }

        var idx = 0
        for i in 0..<(n - 1) {
            if x >= pts[i][0] && x <= pts[i + 1][0] { idx = i; break }
        }
        let h = dx[idx]
        let t = (x - pts[idx][0]) / h
        let t2 = t * t, t3 = t2 * t
        let y0 = pts[idx][1], y1 = pts[idx + 1][1]
        let m0 = tangents[idx], m1 = tangents[idx + 1]
        let val = (2*t3 - 3*t2 + 1)*y0 + (t3 - 2*t2 + t)*h*m0 + (-2*t3 + 3*t2)*y1 + (t3 - t2)*h*m1
        return min(1.0, max(0.0, val))
    }

    static func evaluateParametric(_ p: RenderEdit.GcParametric, at x: Double) -> Double {
        let s0 = p.splits.count >= 3 ? p.splits[0] : 0.25
        let s1 = p.splits.count >= 3 ? p.splits[1] : 0.50
        let s2 = p.splits.count >= 3 ? p.splits[2] : 0.75
        func bell(_ t: Double, center: Double) -> Double {
            let d = (t - center) / 0.24
            return exp(-d * d * 2.2)
        }
        let delta =
            p.shadows * 0.25 * bell(x, center: s0 * 0.5) +
            p.darks * 0.25 * bell(x, center: (s0 + s1) * 0.5) +
            p.lights * 0.25 * bell(x, center: (s1 + s2) * 0.5) +
            p.highlights * 0.25 * bell(x, center: (s2 + 1.0) * 0.5)
        let edgeFade = sin(.pi * min(1.0, max(0.0, x)))
        return min(1.0, max(0.0, x + delta * edgeFade))
    }
}
