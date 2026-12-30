import CryptoKit
import SwiftUI
import UIKit

/// Loads app icons, keeps them around, and works out their colours.
@MainActor
final class IconStore {
    static let shared = IconStore()

    private let images = NSCache<NSURL, UIImage>()
    private var palettes: [URL: IconPalette] = [:]
    private var inflight: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 200 << 20)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    var diskUsage: Int64 { Int64(session.configuration.urlCache?.currentDiskUsage ?? 0) }

    func clearDisk() { session.configuration.urlCache?.removeAllCachedResponses() }

    // Icons that come as data. Goes by a real hash, because Swift's own only looks at the start, and lots of PNGs start
    // the same.
    private let dataImages = NSCache<NSString, UIImage>()
    private var dataPalettes: [String: IconPalette] = [:]

    private static func key(_ data: Data) -> String { SHA256.hash(data: data).hexString }

    func cached(_ url: URL) -> UIImage? { images.object(forKey: url as NSURL) }
    func cached(data: Data) -> UIImage? { dataImages.object(forKey: Self.key(data) as NSString) }

    func image(data: Data) async -> UIImage? {
        let key = Self.key(data) as NSString
        if let hit = dataImages.object(forKey: key) { return hit }
        guard let image = await Task.detached(priority: .utility, operation: { IconStore.decode(data) }).value
        else { return nil }
        dataImages.setObject(image, forKey: key)
        return image
    }

    func cachedPalette(url: URL?, data: Data?) -> IconPalette? {
        if let data { return dataPalettes[Self.key(data)] }
        return url.flatMap { palettes[$0] }
    }

    func palette(data: Data) async -> IconPalette? {
        let key = Self.key(data)
        if let hit = dataPalettes[key] { return hit }
        guard let image = await image(data: data) else { return nil }
        let palette = IconPalette(image: image)
        dataPalettes[key] = palette
        return palette
    }

    func image(_ url: URL) async -> UIImage? {
        if let hit = images.object(forKey: url as NSURL) { return hit }
        if let task = inflight[url] { return await task.value }
        let session = self.session
        let task = Task<UIImage?, Never> {
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
            return await Task.detached(priority: .utility) { IconStore.decode(data) }.value
        }
        inflight[url] = task
        let image = await task.value
        inflight[url] = nil
        if let image { images.setObject(image, forKey: url as NSURL) }
        return image
    }

    func palette(_ url: URL) async -> IconPalette? {
        if let hit = palettes[url] { return hit }
        guard let image = await image(url) else { return nil }
        let palette = IconPalette(image: image)
        palettes[url] = palette
        return palette
    }

    /// The icon as large as it comes, up to 1024 pixels, for the signing screen. Not kept.
    func large(url: URL?, data: Data?) async -> UIImage? {
        if let data { return await Task.detached(priority: .userInitiated) { IconStore.decode(data, maxSide: 1024) }.value }
        for url in [url.flatMap(Self.full), url].compactMap({ $0 }) {
            guard let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                  let image = await Task.detached(priority: .userInitiated, operation: { IconStore.decode(data, maxSide: 1024) }).value
            else { continue }
            return image
        }
        return nil
    }

    /// Sources link to Apple's icons at 512 pixels or less, but Apple makes them in any size you put in the link.
    nonisolated static func full(_ url: URL) -> URL? {
        guard url.host()?.lowercased().hasSuffix("mzstatic.com") == true,
              let size = url.lastPathComponent.wholeMatch(of: /(\d+)x(\d+)(bb.*)/), size.1 == size.2,
              let side = Int(size.1), side < 1024 else { return nil }
        return url.deletingLastPathComponent().appending(path: "1024x1024" + size.3)
    }

    /// Decode and downscale off the main thread (icons can be 2000px PNGs from random hosts).
    nonisolated static func decode(_ data: Data, maxSide: CGFloat = 360) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        let side = max(image.size.width, image.size.height)
        guard side > maxSide else { return image.preparingForDisplay() ?? image }
        return image.preparingThumbnail(of: CGSize(width: image.size.width * maxSide / side,
                                                   height: image.size.height * maxSide / side)) ?? image
    }
}

/// An icon's main colour, and whether its corners are see-through.
struct IconPalette: Hashable, Sendable {
    var dominant: RGB
    var hasTransparentCorners: Bool
    /// See-through in the middle of the edges too? Then it's just a symbol and needs something behind it. If it's only
    /// the corners, it's already rounded.
    var hasTransparentEdges: Bool = false
    var wantsPlate: Bool { hasTransparentCorners && hasTransparentEdges }
    var isPreRounded: Bool { hasTransparentCorners && !hasTransparentEdges }

    struct RGB: Hashable, Sendable {
        var r: Double, g: Double, b: Double
        var color: Color { Color(red: r, green: g, blue: b) }
        var saturation: Double {
            let high = max(r, g, b), low = min(r, g, b)
            return high == 0 ? 0 : (high - low) / high
        }
        var brightness: Double { max(r, g, b) }
        /// Pull a colour into a range that reads as a field on near-black without looking neon.
        func field(maxBrightness: Double) -> RGB {
            let v = brightness
            guard v > maxBrightness, v > 0 else { return self }
            let scale = maxBrightness / v
            return RGB(r: r * scale, g: g * scale, b: b * scale)
        }
    }

    static let neutral = IconPalette(dominant: RGB(r: 0.35, g: 0.35, b: 0.37), hasTransparentCorners: false)
}

extension IconPalette {
    init(image: UIImage) {
        let grid = 24
        var pixels = [UInt8](repeating: 0, count: grid * grid * 4)
        guard let cg = image.cgImage,
              let ctx = CGContext(data: &pixels, width: grid, height: grid, bitsPerComponent: 8, bytesPerRow: grid * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { self = .neutral; return }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: grid, height: grid))

        // Hue buckets weighted by saturation x value: picks YouTube red over its white plate.
        var buckets = Array(repeating: (weight: 0.0, r: 0.0, g: 0.0, b: 0.0), count: 12)
        var total = (r: 0.0, g: 0.0, b: 0.0, count: 0.0)
        var transparentCorner = false
        var transparentEdge = false
        let middle = (grid / 2 - 1)...(grid / 2)
        for y in 0..<grid {
            for x in 0..<grid {
                let i = (y * grid + x) * 4
                let a = Double(pixels[i + 3]) / 255
                if (x < 2 || x >= grid - 2) && (y < 2 || y >= grid - 2) && a < 0.5 { transparentCorner = true }
                if a < 0.5, (middle.contains(x) && (y == 0 || y == grid - 1)) || (middle.contains(y) && (x == 0 || x == grid - 1)) {
                    transparentEdge = true
                }
                guard a > 0.5 else { continue }
                let r = Double(pixels[i]) / 255 / a, g = Double(pixels[i + 1]) / 255 / a, b = Double(pixels[i + 2]) / 255 / a
                total.r += r; total.g += g; total.b += b; total.count += 1
                let high = max(r, g, b), low = min(r, g, b)
                let saturation = high == 0 ? 0 : (high - low) / high
                guard saturation > 0.25, high > 0.2 else { continue }
                var hue: Double
                if high == r { hue = (g - b) / (high - low) } else if high == g { hue = 2 + (b - r) / (high - low) } else { hue = 4 + (r - g) / (high - low) }
                hue = (hue * 60).truncatingRemainder(dividingBy: 360); if hue < 0 { hue += 360 }
                let bucket = min(11, Int(hue / 30))
                let weight = saturation * high
                buckets[bucket].weight += weight
                buckets[bucket].r += r * weight; buckets[bucket].g += g * weight; buckets[bucket].b += b * weight
            }
        }
        if let best = buckets.max(by: { $0.weight < $1.weight }), best.weight > Double(grid * grid) * 0.04 {
            dominant = RGB(r: best.r / best.weight, g: best.g / best.weight, b: best.b / best.weight)
        } else if total.count > 0 {
            dominant = RGB(r: total.r / total.count, g: total.g / total.count, b: total.b / total.count)
        } else {
            dominant = IconPalette.neutral.dominant
        }
        hasTransparentCorners = transparentCorner
        hasTransparentEdges = transparentEdge
    }
}

/// Where the icon comes from. If there's data, that wins.
private struct IconSource: Equatable {
    let url: URL?
    let data: Data?
}

/// An app icon: continuous squircle, no stroke, no shadow.
struct AppIcon: View {
    let url: URL?
    var data: Data? = nil
    var size: CGFloat

    @ViewState private var loadedSource: IconSource?
    @ViewState private var image: UIImage?
    @ViewState private var plate = false
    @ViewState private var rounded = false

    var body: some View {
        ZStack {
            Squircle().fill(Theme.raised)
            if loadedSource == IconSource(url: url, data: data), let image {
                if plate { Squircle().fill(.white) }
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: plate ? .fit : .fill)
                    .padding(plate ? size * 0.1 : 0)
                    // An icon that arrived rounded: grow it a touch so its own corners sit under our squircle.
                    .scaleEffect(rounded ? 1.07 : 1)
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Squircle())
        .accessibilityHidden(true)
        .task(id: IconSource(url: url, data: data)) { await load() }
    }

    private func load() async {
        guard !Task.isCancelled else { return }
        let store = IconStore.shared
        let source = IconSource(url: url, data: data)
        if loadedSource != source {
            loadedSource = source
            plate = false
            rounded = false
            if let data { image = store.cached(data: data) }
            else if let url { image = store.cached(url) }
            else { image = nil }
        }
        if let data {
            guard let loaded = await store.image(data: data) else { return }
            let palette = await store.palette(data: data)
            guard !Task.isCancelled else { return }
            image = loaded
            plate = palette?.wantsPlate ?? false
            rounded = palette?.isPreRounded ?? false
            return
        }
        guard let url, let loaded = await store.image(url) else { return }
        let palette = await store.palette(url)
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            image = loaded
            plate = palette?.wantsPlate ?? false
            rounded = palette?.isPreRounded ?? false
        }
    }
}

/// Watches an icon URL (or PNG data) and exposes its palette.
struct PaletteReader<Content: View>: View {
    let url: URL?
    var data: Data? = nil
    @ViewBuilder var content: (IconPalette?) -> Content
    @ViewState private var palette: IconPalette?
    @ViewState private var loadedSource: IconSource?

    var body: some View {
        let source = IconSource(url: url, data: data)
        content(loadedSource == source ? palette : nil)
            .task(id: source) {
                let loaded: IconPalette?
                if let data {
                    loaded = await IconStore.shared.palette(data: data)
                } else if let url {
                    loaded = await IconStore.shared.palette(url)
                } else {
                    return
                }
                guard !Task.isCancelled else { return }
                withAnimation(Theme.smooth) {
                    loadedSource = source
                    palette = loaded
                }
            }
    }
}

/// The icon's colour as a soft glow. No blur, that gets slow when things move.
struct IconGlow: View {
    let palette: IconPalette?
    private let height: CGFloat = 520
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = (palette ?? .neutral).dominant.field(maxBrightness: scheme == .dark ? 0.62 : 0.9).color
        let strength = scheme == .dark ? 1.0 : 0.4
        ZStack(alignment: .top) {
            Theme.canvas
            RadialGradient(stops: [
                .init(color: tint.opacity(0.85 * strength), location: 0),
                .init(color: tint.opacity(0.6 * strength), location: 0.25),
                .init(color: tint.opacity(0.3 * strength), location: 0.55),
                .init(color: tint.opacity(0.1 * strength), location: 0.8),
                .init(color: .clear, location: 1),
            ], center: .init(x: 0.5, y: 0.05), startRadius: 0, endRadius: height)
                .frame(height: height * 1.4)
        }
        .ignoresSafeArea()
        .animation(Theme.smooth, value: palette)
    }
}

/// The icon's colour as a light in one spot. Not too bright, or YouTube's red takes over everything.
struct SoftGlow: View {
    let palette: IconPalette?
    var center: UnitPoint = .center
    var radius: CGFloat = 220

    var body: some View {
        let tint = (palette ?? .neutral).dominant.field(maxBrightness: 0.6).color
        RadialGradient(stops: [
            .init(color: tint.opacity(0.62), location: 0),
            .init(color: tint.opacity(0.36), location: 0.3),
            .init(color: tint.opacity(0.14), location: 0.62),
            .init(color: tint.opacity(0.04), location: 0.85),
            .init(color: .clear, location: 1),
        ], center: center, startRadius: 0, endRadius: radius)
        .animation(Theme.smooth, value: palette)
        .accessibilityHidden(true)
    }
}
