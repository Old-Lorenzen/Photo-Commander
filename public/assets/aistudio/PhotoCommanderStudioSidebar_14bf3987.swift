import SwiftUI

struct StudioEVHistogramView: View {
    @ObservedObject var store: LibraryStore

    private var evOffsetNormalized: CGFloat {
        let clamped = max(-2.2, min(2.2, store.recipe.exposure))
        return CGFloat((clamped + 2.2) / 4.4)
    }

    var body: some View {
        VStack(spacing: 4) {
            // Measured cause of the "flapping": the panel itself never moves — the tab pill's
            // right edge is at the same pixel in every frame. Only the pill's contents reflow,
            // because this header row was HStack{ Spacer(); Text(); Spacer() } and a Spacer has
            // no intrinsic size, so the row had no stable ideal width. Give the two side slots
            // equal fixed widths and pin the row to the panel width: nothing can re-measure it.
            HStack(spacing: 6) {
                Button(action: { store.showShadowClipping.toggle(); store.renderPreview() }) {
                    HStack(spacing: 3) {
                        Image(systemName: "triangle.fill").font(.system(size: 7))
                        Text("SHD").font(.system(size: 8.5, weight: .bold))
                    }.foregroundColor(store.showShadowClipping ? .cyan : .secondary)
                }.buttonStyle(.plain)
                .frame(width: 34, alignment: .leading)
                Text("EXPOSURE & RGB HISTOGRAM")
                    .font(.system(size: 8.5, weight: .bold)).tracking(0.8)
                    .foregroundColor(.white.opacity(0.55))
                    .lineLimit(1).fixedSize()
                Button(action: { store.showHighlightClipping.toggle(); store.renderPreview() }) {
                    HStack(spacing: 3) {
                        Text("HI").font(.system(size: 8.5, weight: .bold))
                        Image(systemName: "triangle.fill").font(.system(size: 7))
                    }.foregroundColor(store.showHighlightClipping ? .red : .secondary)
                }.buttonStyle(.plain)
                .frame(width: 34, alignment: .trailing)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)

            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(white: 0.10))
                GeometryReader { geo in
                    let w = geo.size.width, h = geo.size.height
                    Path { p in
                        for i in 1..<6 { let x = w * CGFloat(i) / 6.0; p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h)) }
                        for j in 1..<4 { let y = h * CGFloat(j) / 4.0; p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y)) }
                    }.stroke(Color.white.opacity(0.08), lineWidth: 0.75)
                }
                // Fixed to the box on both axes. Without an explicit frame the Image takes the
                // NSImage's own size, which changes with every histogram render, so the ZStack and
                // everything beside it re-measured — the panel flapping on each adjustment.
                if let hist = store.histogramImage {
                    Image(nsImage: hist)
                        .resizable()
                        .interpolation(.medium)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .opacity(0.95)
                }
            }
            .onAppear { store.histogramPanelVisible = true; store.requestHistogramRefresh() }
            .onDisappear { store.histogramPanelVisible = false }
            .frame(height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 1))

            HStack {
                Text("-2").frame(maxWidth: .infinity)
                Text("-1").frame(maxWidth: .infinity)
                Text("0").frame(maxWidth: .infinity).foregroundColor(.white.opacity(0.75))
                Text("1").frame(maxWidth: .infinity)
                Text("2").frame(maxWidth: .infinity)
            }.font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundColor(.white.opacity(0.45))

            GeometryReader { geo in
                let w = geo.size.width, markerX = max(4, min(w - 4, w * evOffsetNormalized))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.12))
                    HStack(spacing: 0) {
                        Rectangle().fill(Color.white.opacity(0.18)).frame(width: w * 0.08)
                        Rectangle().fill(Color(red: 0.36, green: 0.72, blue: 0.18)).frame(width: w * 0.78)
                        Rectangle().fill(Color(red: 0.78, green: 0.22, blue: 0.22))
                    }.clipShape(RoundedRectangle(cornerRadius: 2))
                    RoundedRectangle(cornerRadius: 1).fill(Color.white).frame(width: 2.5, height: 11).offset(x: markerX - 1.25)
                }
            }.frame(height: 7)
        }
        .padding(7)
        .frame(height: 112, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(white: 0.135)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }
}
