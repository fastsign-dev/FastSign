import UIKit
import WebKit

/// Draws an SVG someone picked as an icon. iOS can't read them as images, but WebKit can.
@MainActor
enum SVGIcon {
    nonisolated static func isSVG(_ data: Data) -> Bool {
        guard data.count < 20 << 20, let text = text(of: data) else { return false }
        return text.drop { $0.isWhitespace || $0 == "\u{FEFF}" }.first == "<" && text.range(of: "<([a-z]+:)?svg[\\s>]", options: .regularExpression) != nil
    }

    nonisolated private static func text(of data: Data) -> String? {
        let wide = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        return String(data: data, encoding: wide ? .utf16 : .utf8)
    }

    /// The short side is `side` pixels, and see-through stays see-through. nil if it can't be drawn.
    static func draw(_ data: Data, side: Int) async -> UIImage? {
        guard let text = text(of: data) else { return nil }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        // Some never finish, such as a huge filter. Without a web view the script ends too.
        let drawn = await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            var waiting: CheckedContinuation<String?, Never>? = done
            func finish(_ result: String?) { waiting?.resume(returning: result); waiting = nil }
            web.callAsyncJavaScript(script, arguments: ["text": text, "side": side], in: nil, in: .defaultClient) { result in
                finish((try? result.get()) as? String)
            }
            Task {
                try? await Task.sleep(for: .seconds(15))
                finish(nil)
            }
        }
        web.stopLoading()
        guard let drawn, let comma = drawn.firstIndex(of: ","), let png = Data(base64Encoded: String(drawn[drawn.index(after: comma)...])) else { return nil }
        return UIImage(data: png)
    }

    /// As an <img> it can't run scripts or load anything. It gets the size it's drawn at first, or it'd be blurry.
    private static let script = """
        const page = new DOMParser().parseFromString(text, 'image/svg+xml'), svg = page.documentElement;
        if (svg.localName !== 'svg' || page.querySelector('parsererror')) return null;
        const units = { mm: 96 / 25.4, cm: 96 / 2.54, in: 96, pt: 4 / 3, pc: 16 };
        const length = name => {
            const [, number, unit] = /^\\s*([\\d.]+)\\s*([a-z%]*)/.exec(svg.getAttribute(name) || '') || [];
            return unit === '%' ? 0 : Number(number || 0) * (units[unit] || 1);
        };
        let box = (svg.getAttribute('viewBox') || '').trim().split(/[\\s,]+/).map(Number);
        if (box.length !== 4 || !(box[2] > 0 && box[3] > 0)) {
            box = [0, 0, length('width'), length('height')];
            if (!(box[2] > 0 && box[3] > 0)) return null;
            svg.setAttribute('viewBox', box.join(' '));
        }
        const scale = Math.min(side / Math.min(box[2], box[3]), 2 * side / Math.max(box[2], box[3]));
        const canvas = document.createElement('canvas');
        canvas.width = Math.max(1, Math.round(box[2] * scale));
        canvas.height = Math.max(1, Math.round(box[3] * scale));
        svg.setAttribute('width', canvas.width);
        svg.setAttribute('height', canvas.height);
        // Illustrator leaves these in, and WebKit won't give a picture back that has one.
        page.querySelectorAll('foreignObject').forEach(e => e.remove());
        const image = new Image();
        image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(new XMLSerializer().serializeToString(svg));
        await image.decode();
        canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
        return canvas.toDataURL('image/png');
        """
}
