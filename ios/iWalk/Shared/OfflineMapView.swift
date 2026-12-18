import MapKit
import SwiftUI
import iWalkCore

/// A saved map image with the route, track and live position drawn on it. Pinch to zoom, drag to
/// pan, double-tap to reset.
struct OfflineMapView: View {
    let entry: OfflineMaps.Entry
    let image: UIImage
    var route: [Coordinate] = []
    var routeColor: Color = RouteStyle.saved
    var track: [Coordinate] = []
    var current: Coordinate?

    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let content = fillSize(geo.size)
            let scale = min(max(zoom * pinch, 1), 6)
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: content.width, height: content.height)
                Canvas { ctx, size in draw(in: &ctx, size: size, zoom: scale) }
                    .frame(width: content.width, height: content.height)
            }
            .scaleEffect(scale)
            .offset(clamped(CGSize(width: offset.width + drag.width, height: offset.height + drag.height),
                            content: content, frame: geo.size, scale: scale))
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .clipped()
            .gesture(
                MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { value in zoom = min(max(zoom * value.magnification, 1), 6) }
                    .simultaneously(with: DragGesture()
                        .updating($drag) { value, state, _ in state = value.translation }
                        .onEnded { value in
                            offset = clamped(CGSize(width: offset.width + value.translation.width,
                                                    height: offset.height + value.translation.height),
                                             content: content, frame: geo.size, scale: zoom)
                        })
            )
            .onTapGesture(count: 2) {
                withAnimation(reduceMotion ? nil : .snappy) { zoom = 1; offset = .zero }
            }
        }
        .overlay(alignment: .topLeading) {
            Label("Offline map", systemImage: "icloud.slash")
                .font(.caption2.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .floatingGlass(in: Capsule(), interactive: false)
                .padding(8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Saved map of the route")
    }

    /// The image scaled to fill the frame, keeping its shape.
    private func fillSize(_ frame: CGSize) -> CGSize {
        let aspect = image.size.width / max(image.size.height, 1)
        return frame.width / max(frame.height, 1) > aspect
            ? CGSize(width: frame.width, height: frame.width / aspect)
            : CGSize(width: frame.height * aspect, height: frame.height)
    }

    private func clamped(_ offset: CGSize, content: CGSize, frame: CGSize, scale: CGFloat) -> CGSize {
        let maxX = max((content.width * scale - frame.width) / 2, 0)
        let maxY = max((content.height * scale - frame.height) / 2, 0)
        return CGSize(width: min(max(offset.width, -maxX), maxX), height: min(max(offset.height, -maxY), maxY))
    }

    private func point(_ c: Coordinate, in size: CGSize) -> CGPoint {
        let p = MKMapPoint(c.clCoordinate), r = entry.rect
        return CGPoint(x: (p.x - r.minX) / r.width * size.width, y: (p.y - r.minY) / r.height * size.height)
    }

    private func path(_ coords: [Coordinate], in size: CGSize) -> Path {
        Path { p in
            guard let first = coords.first else { return }
            p.move(to: point(first, in: size))
            for c in coords.dropFirst() { p.addLine(to: point(c, in: size)) }
        }
    }

    /// Lines keep the same width on screen at any zoom.
    private func draw(in ctx: inout GraphicsContext, size: CGSize, zoom: CGFloat) {
        let w = RouteStyle.lineWidth / zoom
        let round = { (width: CGFloat) in StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
        if route.count > 1 {
            let line = path(route, in: size)
            ctx.stroke(line, with: .color(.white), style: round(w + 3 / zoom))
            ctx.stroke(line, with: .color(routeColor), style: round(w))
        }
        if track.count > 1 {
            let line = path(track, in: size)
            ctx.stroke(line, with: .color(.white), style: round(w + 2 / zoom))
            ctx.stroke(line, with: .color(RouteStyle.walked), style: round(w - 1 / zoom))
        }
        let ends = track.count > 1 ? track : route
        if let start = ends.first, let end = ends.last, ends.count > 1 {
            dot(start, color: .green, radius: 6 / zoom, in: &ctx, size: size)
            dot(end, color: .black, radius: 6 / zoom, in: &ctx, size: size)
        }
        if let current {
            dot(current, color: .blue, radius: 8 / zoom, in: &ctx, size: size)
        }
    }

    private func dot(_ c: Coordinate, color: Color, radius: CGFloat, in ctx: inout GraphicsContext, size: CGSize) {
        let p = point(c, in: size)
        let outer = CGRect(x: p.x - radius - radius / 3, y: p.y - radius - radius / 3,
                           width: (radius + radius / 3) * 2, height: (radius + radius / 3) * 2)
        ctx.fill(Path(ellipseIn: outer), with: .color(.white))
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)),
                 with: .color(color))
    }
}
