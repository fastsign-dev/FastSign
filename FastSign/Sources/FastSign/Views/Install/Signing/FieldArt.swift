import Metal
import SwiftUI
import simd
import UIKit

/// The pieces for the signing animation: the icon and its glass, and the icon again as lots of dots. Made once for each
/// install.
final class FieldArt: @unchecked Sendable {
    /// Dots on each side. It doesn't mean anything, it just looks right.
    static let points = 72

    let icon, plate, plainPlate: any MTLTexture
    let cells, edge, rimLine, rimLengths: any MTLBuffer
    let cellCount, edgeCount, rimCount: Int
    /// The front edge's length for a side of 1.
    let rimLength: Float

    struct Source: Sendable {
        var image: CGImage?
        /// Same rules as AppIcon.
        var wantsPlate = false, preRounded = false
        var tint = SIMD3<Float>(0.32, 0.32, 0.32)
        var light = false
    }

    init?(_ source: Source, kit: FieldKit, side: CGFloat, scale: CGFloat) {
        let stage = Stage(side: side, scale: scale)
        guard let face = stage.face(source),
              let icon = stage.tile(face).flatMap({ Self.texture($0, kit) }),
              let plate = stage.glass(source.tint, light: source.light).flatMap({ Self.texture($0, kit) }),
              let plainPlate = stage.glass(SIMD3(repeating: 0.505), light: source.light).flatMap({ Self.texture($0, kit) }),
              let points = stage.points(of: face),
              let rim = Self.rim() else { return nil }
        func buffer<T: BitwiseCopyable>(_ values: [T]) -> (any MTLBuffer)? {
            values.withUnsafeBytes { raw in
                raw.baseAddress.flatMap { kit.device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) }
            }
        }
        guard let cells = buffer(points.all), let edge = buffer(points.edge),
              let rimLine = buffer(rim.line), let rimLengths = buffer(rim.lengths) else { return nil }
        self.icon = icon
        self.plate = plate
        self.plainPlate = plainPlate
        self.cells = cells
        self.edge = edge
        self.rimLine = rimLine
        self.rimLengths = rimLengths
        cellCount = points.all.count
        edgeCount = points.edge.count
        rimCount = rim.line.count
        rimLength = rim.length
    }

    // MARK: The sprites

    /// The icon's size and shape, and the tilted plane the sprites are drawn on.
    private struct Stage {
        let side: CGFloat, scale: CGFloat
        let square: CGRect
        let shape: CGPath
        /// How big the app page's measures are here: it draws the icon at 118.
        let k: CGFloat
        let box: CGSize

        init(side: CGFloat, scale: CGFloat) {
            self.side = side
            self.scale = scale
            square = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
            shape = Squircle().path(in: square).cgPath
            k = side / 118
            box = CGSize(width: side * 1.7, height: side * 1.2)
        }

        private func sprite() -> CGContext? {
            FieldArt.context(Int((box.width * scale).rounded()), Int((box.height * scale).rounded()))
        }

        private func onPlane(_ c: CGContext, _ dy: CGFloat, _ body: () -> Void) {
            c.saveGState()
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: box.width / 2, y: box.height / 2 + dy)
            c.concatenate(IconStack.plane)
            body()
            c.restoreGState()
        }

        /// The icon on its own, flat. A bit bigger than `side`, because the plane stretches it.
        func face(_ source: Source) -> CGImage? {
            let pixels = Int((side * scale * 1.2).rounded()), fine = CGFloat(pixels) / side
            guard let c = FieldArt.context(pixels, pixels) else { return nil }
            c.scaleBy(x: fine, y: fine)
            c.translateBy(x: side / 2, y: side / 2)
            c.addPath(shape)
            c.clip()
            c.setFillColor(CGColor(srgbRed: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1))
            c.fill(square)
            if let image = source.image {
                if source.wantsPlate {
                    c.setFillColor(FieldArt.white(1))
                    c.fill(square)
                }
                let room = source.wantsPlate ? side * 0.8 : side * (source.preRounded ? 1.07 : 1)
                let w = CGFloat(image.width), h = CGFloat(image.height)
                let fit = source.wantsPlate ? min(room / w, room / h) : max(room / w, room / h)
                FieldArt.draw(image, in: CGRect(x: -w * fit / 2, y: -h * fit / 2, width: w * fit, height: h * fit), on: c)
            }
            return c.makeImage()
        }

        /// The face, its thickness in the colours of its own edge, and then the light on it.
        func tile(_ face: CGImage) -> CGContext? {
            guard let c = sprite() else { return nil }
            onPlane(c, 0) { FieldArt.draw(face, in: square, on: c) }
            FieldArt.thicken(c, by: Int((9 * k * scale).rounded()))
            onPlane(c, 0) {
                c.saveGState()
                c.addPath(shape)
                c.clip()
                FieldArt.gradient(c, [(0, FieldArt.white(0.22)), (1, FieldArt.white(0))], from: square.origin, to: .zero)
                c.restoreGState()
                c.addPath(shape)
                c.setStrokeColor(FieldArt.white(0.5))
                c.setLineWidth(1)
                c.strokePath()
            }
            return c
        }

        /// The glass under the icon: a light side at the bottom, a dark one on top, and a bright edge.
        func glass(_ tint: SIMD3<Float>, light: Bool) -> CGContext? {
            guard let c = sprite() else { return nil }
            func colour(_ v: SIMD3<Float>, _ alpha: CGFloat) -> CGColor {
                CGColor(srgbRed: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: alpha)
            }
            func lift(_ a: Float) -> SIMD3<Float> { tint + (SIMD3(repeating: 1) - tint) * a }
            func deep(_ a: Float) -> SIMD3<Float> { tint * (1 - a) }
            func rim(_ alpha: CGFloat, _ line: CGFloat) {
                c.saveGState()
                c.addPath(shape)
                c.setLineWidth(line)
                c.replacePathWithStrokedPath()
                c.clip()
                FieldArt.gradient(c, [(0, colour(lift(0.6), alpha)), (0.35, colour(tint, alpha)),
                                      (0.7, colour(lift(0.75), alpha)), (1, colour(tint, 0.6 * alpha))],
                                  from: CGPoint(x: square.minX, y: 0), to: CGPoint(x: square.maxX, y: 0))
                c.restoreGState()
            }
            // The sprite's middle is half way between the two, 1.5 k below the glass's own.
            onPlane(c, 1.5 * k) {
                c.saveGState()
                c.addPath(shape)
                c.clip()
                FieldArt.gradient(c, [(0, colour(tint, 0.95)), (0.5, colour(deep(0.45), 0.9)), (1, colour(tint, 0.85))],
                                  from: square.origin, to: CGPoint(x: square.maxX, y: square.maxY))
                c.restoreGState()
                rim(0.9, 0.8)
            }
            onPlane(c, -1.5 * k) {
                c.addPath(shape)
                c.setFillColor(colour(deep(0.8), light ? 0.8 : 0.74))
                c.fillPath()
                rim(1, 1.2)
            }
            return c
        }

        /// The icon as dots, in the order they show up. `edge` is the ones at the left and the bottom.
        func points(of face: CGImage) -> (all: [FieldCell], edge: [FieldCell])? {
            let n = FieldArt.points
            guard let small = FieldArt.context(n, n) else { return nil }
            small.interpolationQuality = .high
            FieldArt.draw(face, in: CGRect(x: 0, y: 0, width: n, height: n), on: small)
            guard let pixels = small.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var seed: UInt64 = 7
            func random() -> Double { seed = seed &* 16807 % 2_147_483_647; return Double(seed) / 2_147_483_647 }
            // The biggest dot that fits in the shape here, 1 being as far as its neighbours. Only matters at the corners.
            func room(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                func fits(_ size: CGFloat) -> Bool {      // its outer corner is the first to stick out
                    let half = size * side / CGFloat(n) / 2
                    return shape.contains(CGPoint(x: abs(x) + half, y: abs(y) + half))
                }
                var small: CGFloat = 0, big: CGFloat = 0.98      // 1 would touch the straight sides
                if fits(big) { return 1 }
                for _ in 0..<6 {
                    let middle = (small + big) / 2
                    if fits(middle) { small = middle } else { big = middle }
                }
                return small
            }
            var found: [(cell: FieldCell, turn: Double, place: Int)] = []
            for j in 0..<n {
                for i in 0..<n {
                    let x = (CGFloat(i) + 0.5) / CGFloat(n), y = (CGFloat(j) + 0.5) / CGFloat(n)
                    let middle = CGPoint(x: (x - 0.5) * side, y: (y - 0.5) * side)
                    guard shape.contains(middle) else { continue }
                    let colours = FieldArt.colours(of: pixels + j * small.bytesPerRow + i * 4)
                    // A bit less than what fits, or it's on top of the glass's bright edge.
                    let most = max(0, room(middle.x, middle.y) - 0.25)
                    let cell = FieldCell(at: .init(Float(x), Float(y), 0, Float(most)), top: colours.top, loose: colours.loose)
                    found.append((cell, Double(j) + Double(x) + random() * 1.6, j * n + i))
                }
            }
            for (turn, at) in found.indices.sorted(by: { found[$0].turn < found[$1].turn }).enumerated() {
                found[at].cell.at.z = Float(turn) / Float(found.count)
            }
            let taken = Set(found.map(\.place))
            let edge = found.filter { $0.place % n == 0 || !taken.contains($0.place - 1) || !taken.contains($0.place + n) }
            return (found.map(\.cell), edge.map(\.cell))
        }
    }

    /// The dot's colour on the icon and off it. Dark ones get lighter, or you can't see them.
    private static func colours(of pixel: UnsafePointer<UInt8>) -> (top: UInt32, loose: UInt32) {
        let alpha = max(1, Double(pixel[3]))
        let parts = [2, 1, 0].map { at -> Double in
            let value = min(255, Double(pixel[at]) * 255 / alpha)
            return value >= 246 ? 255 : value
        }
        let dull = 0.38 * (1 - (parts.max() ?? 0) / 255)
        func pack(_ v: [Double]) -> UInt32 { UInt32(v[0]) | UInt32(v[1]) << 8 | UInt32(v[2]) << 16 | 255 << 24 }
        return (pack(parts), pack(parts.map { $0 + (255 - $0) * dull }))
    }

    // MARK: The front edge

    /// The front edge of the glass, from left to right. A bit longer than it has to be, for the rounded ends.
    private static func rim() -> (line: [SIMD4<Float>], lengths: [Float], length: Float)? {
        let front = frontEdge(of: Squircle().path(in: CGRect(x: -0.5, y: -0.5, width: 1, height: 1)).cgPath)
        guard front.count > 8 else { return nil }
        var line: [SIMD4<Float>] = [], lengths: [Float] = []
        var along: Float = 0
        for (i, p) in front.enumerated() {
            let way = simd_normalize(front[min(front.count - 1, i + 1)] - front[max(0, i - 1)])
            if i > 0 { along += simd_distance(front[i - 1], p) }
            line.append(.init(p.x, p.y, -way.y, way.x))
            lengths.append(along)
        }
        let spare: Float = 0.02
        let head = line[0], tail = line[line.count - 1]
        line.insert(.init(head.x - head.w * spare, head.y + head.z * spare, head.z, head.w), at: 0)
        lengths.insert(-spare, at: 0)
        line.append(.init(tail.x + tail.w * spare, tail.y - tail.z * spare, tail.z, tail.w))
        lengths.append(along + spare)
        return (line, lengths, along)
    }

    /// `path` on the tilted plane, from its leftmost point along the bottom to its rightmost.
    private static func frontEdge(of path: CGPath) -> [SIMD2<Float>] {
        var points: [CGPoint] = []
        var last = CGPoint.zero
        path.applyWithBlock { element in
            let e = element.pointee, p = e.points
            switch e.type {
            case .moveToPoint: last = p[0]; points.append(last)
            case .addLineToPoint:
                for i in 1...8 { let t = CGFloat(i) / 8; points.append(CGPoint(x: last.x + (p[0].x - last.x) * t, y: last.y + (p[0].y - last.y) * t)) }
                last = p[0]
            case .addCurveToPoint:
                for i in 1...12 {
                    let t = CGFloat(i) / 12, s = 1 - t
                    let a = s * s * s, b = 3 * s * s * t, c = 3 * s * t * t, d = t * t * t
                    points.append(CGPoint(x: a * last.x + b * p[0].x + c * p[1].x + d * p[2].x, y: a * last.y + b * p[0].y + c * p[1].y + d * p[2].y))
                }
                last = p[2]
            default: break
            }
        }
        var out: [SIMD2<Float>] = []
        for p in points.map({ $0.applying(IconStack.plane) }) {
            let v = SIMD2<Float>(Float(p.x), Float(p.y))
            if let before = out.last, simd_distance(before, v) < 0.0005 { continue }
            out.append(v)
        }
        if out.count > 1, simd_distance(out[0], out[out.count - 1]) < 0.0005 { out.removeLast() }
        guard out.count > 8, let left = out.indices.min(by: { out[$0].x < out[$1].x }), let right = out.indices.max(by: { out[$0].x < out[$1].x }) else { return [] }
        func walk(_ by: Int) -> [SIMD2<Float>] {
            var list = [out[left]], i = left
            while i != right { i = (i + by + out.count) % out.count; list.append(out[i]) }
            return list
        }
        // Of the two ways round, the lower one on the screen.
        let one = walk(1), other = walk(-1)
        return (one.map(\.y).max() ?? 0) > (other.map(\.y).max() ?? 0) ? one : other
    }

    // MARK: Drawing

    /// Makes the icon look thick by drawing it a few times, each one lower and darker.
    private static func thicken(_ c: CGContext, by depth: Int) {
        guard let data = c.data?.assumingMemoryBound(to: UInt32.self) else { return }
        let row = c.bytesPerRow / 4, height = c.height
        // 26 % darker at the top to 44 % at the bottom, towards (8, 10, 12).
        let shades = (0...depth + 1).map { i -> UInt32 in
            let down = Double(i) / Double(depth)
            return UInt32((0.74 - 0.18 * down) * 256)
        }
        let width = c.width
        withUnsafeTemporaryAllocation(of: (edge: UInt32, rim: UInt32, since: Int).self, capacity: width) { above in
            above.initialize(repeating: (0, 0, depth + 2))
            for y in 0..<height {
                let line = data + y * row
                for x in 0..<width {
                    let here = line[x], alpha = here >> 24
                    if alpha >= 254 { above[x] = (here, 0, 0); continue }
                    guard above[x].since <= depth else { continue }
                    above[x].since += 1
                    let (edge, _, since) = above[x]
                    if since == 1 { above[x].rim = alpha }
                    let f = shades[min(since, depth)], dark = 256 - f
                    let cover = since <= depth ? 255 : above[x].rim
                    func part(_ shift: UInt32, _ base: UInt32) -> UInt32 {
                        let wall = ((edge >> shift & 255) * f + base * dark) >> 8
                        return min(255, (here >> shift & 255) + wall * cover / 255 * (255 - alpha) / 255)
                    }
                    line[x] = part(0, 12) | part(8, 10) << 8 | part(16, 8) << 16 | min(255, alpha + cover * (255 - alpha) / 255) << 24
                }
            }
        }
    }

    private static func white(_ alpha: CGFloat) -> CGColor { CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha) }

    /// Top left origin, BGRA.
    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.translateBy(x: 0, y: CGFloat(height))
        c.scaleBy(x: 1, y: -1)
        return c
    }

    /// The context is upside down for paths, so images are turned back.
    private static func draw(_ image: CGImage, in rect: CGRect, on c: CGContext) {
        c.saveGState()
        c.translateBy(x: rect.minX, y: rect.maxY)
        c.scaleBy(x: 1, y: -1)
        c.draw(image, in: CGRect(origin: .zero, size: rect.size))
        c.restoreGState()
    }

    private static func gradient(_ c: CGContext, _ stops: [(CGFloat, CGColor)], from: CGPoint, to: CGPoint) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0)) else { return }
        c.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func texture(_ c: CGContext, _ kit: FieldKit) -> (any MTLTexture)? {
        guard let data = c.data else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: c.width, height: c.height, mipmapped: true)
        d.usage = .shaderRead
        guard let texture = kit.device.makeTexture(descriptor: d) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, c.width, c.height), mipmapLevel: 0, withBytes: data, bytesPerRow: c.bytesPerRow)
        guard let buffer = kit.queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        buffer.commit()
        return texture
    }
}
