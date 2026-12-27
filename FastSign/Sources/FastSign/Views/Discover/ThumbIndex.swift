import SwiftUI
import UIKit

struct CategoryRoute: Hashable { var slug: String }

// MARK: - The shape: tab and cover in one outline

/// A tab and the cover below it, as one shape. `position` can be between two tabs, so it slides instead of jumping. At
/// the first and last one there's no room for a curve, so that side goes straight down.
struct FolderShape: InsettableShape {
    var position: CGFloat
    var tabCount: Int
    var tabHeight: CGFloat = ThumbMetrics.tabHeight
    var tabRadius: CGFloat = 14
    var fillet: CGFloat = 10
    var cornerRadius: CGFloat = Theme.cardRadius
    var insetAmount: CGFloat = 0

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let w = rect.width, h = rect.height, t = tabHeight
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x, y: rect.minY + y) }
        guard tabCount > 0, position > -0.5 else {
            // No tab selected (a category that lives only in the menu): the cover alone.
            return RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .path(in: CGRect(x: rect.minX, y: rect.minY + t, width: w, height: h - t))
        }
        let col = w / CGFloat(tabCount)
        let x0 = min(max(0, position * col), w - col), x1 = x0 + col
        // The corner and the curve share the space next to the tab, and get smaller together.
        func radii(_ room: CGFloat) -> (corner: CGFloat, fillet: CGFloat) {
            let k = min(1, max(0, room / (cornerRadius + fillet)))
            return (cornerRadius * k, fillet * k)
        }
        let left = radii(x0), right = radii(w - x1)
        var p = Path()
        func turn(_ a: CGPoint, _ b: CGPoint, _ r: CGFloat) {
            if r < 0.01 { p.addLine(to: a) } else { p.addArc(tangent1End: a, tangent2End: b, radius: r) }
        }
        p.move(to: pt(x0, tabRadius))
        turn(pt(x0, 0), pt(x1, 0), tabRadius)
        turn(pt(x1, 0), pt(x1, t), tabRadius)
        turn(pt(x1, t), pt(w, t), right.fillet)
        turn(pt(w, t), pt(w, h), right.corner)
        turn(pt(w, h), pt(0, h), cornerRadius)
        turn(pt(0, h), pt(0, t), cornerRadius)
        turn(pt(0, t), pt(x0, t), left.corner)
        turn(pt(x0, t), pt(x0, 0), left.fillet)
        p.closeSubpath()
        return p
    }

    func inset(by amount: CGFloat) -> FolderShape {
        var shape = self
        shape.insetAmount += amount
        return shape
    }
}

enum ThumbMetrics {
    static let tabHeight: CGFloat = 44
    static let rowHeight: CGFloat = 64
    static let rowIcon: CGFloat = 48
}

// MARK: - The surface: one fill, lit from the tab

/// All four colours at once, so they fade together with the tab moving.
struct CoverColours: VectorArithmetic {
    private var components = SIMD16<Double>()

    init(_ mood: Mood, card: TintedCardStyle) {
        for (i, colour) in CoverSurface.colours(mood, card: card).enumerated() {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(colour)
                .resolvedColor(with: UITraitCollection(userInterfaceStyle: card.isLight ? .light : .dark))
                .getRed(&r, green: &g, blue: &b, alpha: &a)
            components[i * 3] = Double(r); components[i * 3 + 1] = Double(g); components[i * 3 + 2] = Double(b)
        }
    }
    private init(components: SIMD16<Double>) { self.components = components }

    private func color(_ i: Int) -> Color {
        Color(red: components[i * 3], green: components[i * 3 + 1], blue: components[i * 3 + 2])
    }
    var base: Color { color(0) }
    var lead: Color { color(1) }
    var core: Color { color(2) }
    var far: Color { color(3) }

    static var zero: CoverColours { CoverColours(components: .zero) }
    static func + (a: CoverColours, b: CoverColours) -> CoverColours { CoverColours(components: a.components + b.components) }
    static func - (a: CoverColours, b: CoverColours) -> CoverColours { CoverColours(components: a.components - b.components) }
    mutating func scale(by rhs: Double) { components *= rhs }
    var magnitudeSquared: Double { (components * components).sum() }
}

/// The tab and the cover in one go. In dark mode the colour glows from under the tab, in light it comes down from the
/// top. Drawn again with every frame, so the light moves with the tab.
struct CoverSurface: View, Animatable {
    /// A cover's base: the mood's own base in dark, white in light.
    static func base(_ mood: Mood, card: TintedCardStyle) -> Color {
        card.isLight ? Theme.card : mood.base.color
    }

    /// The four colours the animated cover fades between, in the order base, lead, core, far.
    static func colours(_ mood: Mood, card: TintedCardStyle) -> [Color] {
        let base = base(mood, card: card)
        guard card.isLight else {
            return [base, mood.lead.color, mood.core.color, mood.far.color]
        }
        let wash = card.pastel(mood.lead.color, saturation: TintedCardStyle.washSaturation)
        return [base, wash, wash, wash]
    }

    @Environment(\.tintedCard) private var card
    var position: CGFloat
    var tabCount: Int
    var colours: CoverColours

    nonisolated var animatableData: AnimatablePair<CGFloat, CoverColours> {
        get { AnimatablePair(position, colours) }
        set { position = newValue.first; colours = newValue.second }
    }

    var body: some View {
        let glowStrength = card.wash(1)
        Canvas { ctx, size in
            let shape = FolderShape(position: position, tabCount: tabCount)
            let path = shape.path(in: CGRect(origin: .zero, size: size))
            ctx.clip(to: path)
            ctx.fill(path, with: .color(colours.base))
            if card.isLight {
                let shading = GraphicsContext.Shading.linearGradient(
                    Gradient(stops: [
                        .init(color: colours.lead, location: 0),
                        .init(color: colours.lead.opacity(0), location: TintedCardStyle.washExtent),
                    ]), startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height))
                ctx.fill(path, with: shading)
            } else {
                let col = size.width / CGFloat(max(1, tabCount))
                let cx = position < -0.5 ? size.width * 0.3 : (position + 0.5) * col
                ctx.fill(path, with: Self.glow(colours.far, at: CGPoint(x: size.width - cx, y: size.height), radius: size.width * 0.75, strength: glowStrength))
                ctx.fill(path, with: Self.glow(colours.lead, at: CGPoint(x: cx, y: ThumbMetrics.tabHeight + 8), radius: size.width * 0.8, strength: glowStrength))
                ctx.fill(path, with: Self.glow(colours.core, at: CGPoint(x: cx, y: ThumbMetrics.tabHeight * 0.7), radius: 64, strength: glowStrength))
            }
        }
        .accessibilityHidden(true)
    }

    private static func glow(_ color: Color, at center: CGPoint, radius: CGFloat, strength: Double) -> GraphicsContext.Shading {
        .radialGradient(glowGradient(color, strength: strength), center: center, startRadius: 0, endRadius: radius)
    }

    /// The background of a normal cover, without a tab.
    @ViewBuilder static func backdrop(_ mood: Mood, card style: TintedCardStyle,
                                      lead: UnitPoint, leadRadius: CGFloat,
                                      far: UnitPoint, farRadius: CGFloat) -> some View {
        if style.isLight {
            LinearGradient(stops: [
                .init(color: style.pastel(mood.lead.color, saturation: TintedCardStyle.washSaturation), location: 0),
                .init(color: Theme.card, location: TintedCardStyle.washExtent),
            ], startPoint: .top, endPoint: .bottom)
        } else {
            darkBackdrop(mood, lead: lead, leadRadius: leadRadius, far: far, farRadius: farRadius)
        }
    }

    private static func darkBackdrop(_ mood: Mood, lead: UnitPoint, leadRadius: CGFloat,
                                     far: UnitPoint, farRadius: CGFloat) -> some View {
        ZStack {
            mood.base.color
            radial(mood.lead.color, strength: 1, center: lead, radius: leadRadius)
            radial(mood.far.color, strength: 1, center: far, radius: farRadius)
        }
    }

    /// A glow as a plain radial gradient view.
    static func radial(_ color: Color, strength: Double, center: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(gradient: glowGradient(color, strength: strength), center: center, startRadius: 0, endRadius: radius)
    }

    /// Eased stops: no visible ring where the glow ends.
    private static func glowGradient(_ color: Color, strength: Double) -> Gradient {
        Gradient(stops: [
            .init(color: color.opacity(strength), location: 0),
            .init(color: color.opacity(0.78 * strength), location: 0.22),
            .init(color: color.opacity(0.46 * strength), location: 0.46),
            .init(color: color.opacity(0.2 * strength), location: 0.7),
            .init(color: color.opacity(0.06 * strength), location: 0.88),
            .init(color: color.opacity(0), location: 1),
        ])
    }
}

// MARK: - The thumb index

/// The categories on Discover. Tap a tab, swipe the cover, or tap the title for all of them. Tap the number for the
/// whole page.
struct ThumbIndex: View {
    @Environment(AppModel.self) private var model
    @Environment(\.tintedCard) private var card
    @Binding var selected: String
    @ViewState private var drag: CGFloat = 0
    /// Moves the arrow up so it's in the middle of the capital letters.
    @ScaledMetric(relativeTo: .title2) private var chevronLift: CGFloat = 4

    var body: some View {
        let catalogue = model.catalogue
        let tabs = catalogue.tabShelves
        if let shelf = catalogue.shelf(selected) ?? tabs.first {
            let index = tabs.firstIndex { $0.id == shelf.id }
            let mood = MoodStore.shared.mood(shelf.id)
            let shape = FolderShape(position: index.map { CGFloat($0) } ?? -1, tabCount: tabs.count)
            VStack(spacing: 0) {
                tabRow(tabs, selectedID: shelf.id)
                cover(shelf, all: catalogue.categories)
            }
            .background {
                CoverSurface(position: index.map { CGFloat($0) } ?? -1, tabCount: tabs.count,
                             colours: CoverColours(mood, card: card))
                    .animation(Theme.smooth, value: shelf.id)
                    .animation(Theme.smooth, value: mood)
            }
            .tintedCardEdge(shape)
            .padding(.horizontal, Theme.margin)
            .sensoryFeedback(.selection, trigger: selected)
            .task(id: catalogue.moodKey) { await catalogue.updateMoods() }
        }
    }

    // MARK: Tabs

    private func tabRow(_ tabs: [CategoryShelf], selectedID: String) -> some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                let on = tab.id == selectedID
                Button {
                    guard !on else { return }
                    withAnimation(Theme.smooth) { selected = tab.id }
                } label: {
                    Image(systemName: tab.symbol)
                        .symbolVariant(on ? .fill : .none)
                        // One size and weight for every symbol; fixed so the row never reflows with Dynamic Type.
                        .font(.system(size: 19, weight: .medium))
                        .imageScale(.medium)
                        .scaleEffect(tab.symbolScale)
                        .offset(y: tab.symbolNudge)
                        .foregroundStyle(on ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Color.primary.opacity(0.5)))
                        .frame(maxWidth: .infinity, minHeight: ThumbMetrics.tabHeight, maxHeight: ThumbMetrics.tabHeight)
                        .contentShape(Rectangle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(TabPress())
                .accessibilityLabel(tab.label)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityShowsLargeContentViewer { Label(tab.label, systemImage: tab.symbol) }
            }
        }
        .frame(height: ThumbMetrics.tabHeight)
    }

    // MARK: Cover

    private func cover(_ shelf: CategoryShelf, all: [CategoryShelf]) -> some View {
        // Before this, the categories only have a few apps in them, and the wrong ones.
        let loading = !model.catalogue.shelvesReady
        return VStack(alignment: .leading, spacing: 0) {
            titleRow(shelf, all: all)
                .padding(.top, 14)
                .padding(.bottom, 9)
            ZStack(alignment: .top) {
                CoverRows(apps: model.catalogue.coverApps(in: shelf))
                    .id(shelf.id)
                    .transition(.opacity)
                    .offset(x: drag * 0.25)
            }
            .redacted(reason: loading ? .placeholder : [])
        }
        .padding(.horizontal, Theme.margin)
        .padding(.bottom, 7)
        .contentShape(Rectangle())
        .modifier(SideSwipe(drag: $drag) { step in move(step, in: model.catalogue.tabShelves) })
    }

    /// All the titles are in here, invisible, so the cover stays the same height whichever one you're on.
    private func titleRow(_ shelf: CategoryShelf, all: [CategoryShelf]) -> some View {
        let reserve: CGFloat = 132
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(all) { title($0).hidden() }
            }
            .padding(.trailing, reserve)
            .accessibilityHidden(true)

            title(shelf)
                .id(shelf.id)
                .transition(.opacity)
                .accessibilityHidden(true)
                .overlay { categoryMenu(shelf, all: all) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, reserve)
                .overlay(alignment: Alignment(horizontal: .trailing, vertical: .firstTextBaseline)) {
                    NavigationLink(value: CategoryRoute(slug: shelf.id)) { count(shelf) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("See all \(shelf.count) \(shelf.label) apps")
                }
        }
    }

    private func title(_ shelf: CategoryShelf) -> some View {
        let chevron = Text(Image(systemName: "chevron.down"))
            .font(.system(.footnote, weight: .bold))
            .foregroundStyle(Color.primary.opacity(card.isLight ? 0.6 : 0.5))
            .baselineOffset(chevronLift)
        // A space that can't break, so the arrow stays with the last word.
        return Text("\(shelf.label)\u{00A0}\(chevron)")
            .font(.title2.bold())
            .foregroundStyle(.primary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func count(_ shelf: CategoryShelf) -> some View {
        // 3 pt plus the chevron's own sidebearing matches the word space.
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            // All in SF. With Plex for the number everything drifts apart.
            Text(shelf.countText)
                .font(.body)
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(shelf.count)))
                .redacted(reason: model.catalogue.shelvesReady ? [] : .placeholder)
            Image(systemName: "chevron.forward").font(.system(.footnote, weight: .semibold))
        }
        .foregroundStyle(Color.primary.opacity(0.62))
        .lineLimit(1)
        .fixedSize()
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .padding(.vertical, -10)
    }

    /// The title's a menu with every category. It's also how you get to the ones that don't have a tab.
    private func categoryMenu(_ shelf: CategoryShelf, all: [CategoryShelf]) -> some View {
        Menu {
            Picker("Category", selection: Binding(get: { shelf.id }, set: { id in
                withAnimation(Theme.smooth) { selected = id }
            })) {
                ForEach(all) { category in Label(category.label, systemImage: category.symbol).tag(category.id) }
            }
        } label: {
            Rectangle().fill(Color.clear).contentShape(Rectangle())
        }
        .accessibilityLabel(shelf.label)
        .accessibilityHint("Choose a category")
    }

    // MARK: Swipe

    private func move(_ step: Int, in tabs: [CategoryShelf]) {
        guard let i = tabs.firstIndex(where: { $0.id == selected }), tabs.indices.contains(i + step) else { return }
        withAnimation(Theme.smooth) { selected = tabs[i + step].id }
    }
}

/// The top three. If there are fewer, leave the space empty so every cover is the same height.
struct CoverRows: View {
    /// nil while it's loading. Three empty rows then, not half a list.
    let apps: [AppGroup]?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { i in
                if let apps {
                    if i < apps.count {
                        CoverRow(group: apps[i], last: i == 2)
                    } else {
                        Color.clear.frame(height: ThumbMetrics.rowHeight)
                    }
                } else {
                    PlaceholderCoverRow(last: i == 2)
                }
            }
        }
        .animation(Theme.smooth, value: apps == nil)
    }
}

/// An empty row, same height as a real one.
private struct PlaceholderCoverRow: View {
    let last: Bool

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: nil, size: ThumbMetrics.rowIcon)
            VStack(alignment: .leading, spacing: 1) {
                Text("Placeholder app").font(.body)
                Text("1.0.0").font(.subheadline)
            }
            .foregroundStyle(.primary)
            .redacted(reason: .placeholder)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                if !last { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }
            }
        }
        .frame(height: ThumbMetrics.rowHeight)
        .transition(.opacity)
        .accessibilityHidden(true)
    }
}

/// One app on a cover: primary type on the mood, and a Get that takes the tint.
private struct CoverRow: View {
    @Environment(\.tintedCard) private var card
    let group: AppGroup
    let last: Bool

    var body: some View {
        let build = group.rowBuild
        NavigationLink(value: AppRoute(groupKey: group.id, buildID: build.id)) {
            HStack(spacing: 12) {
                AppIcon(url: group.iconURL ?? build.iconURL, size: ThumbMetrics.rowIcon)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.name).font(.body).foregroundStyle(.primary).lineLimit(1)
                        Text(group.variant(of: build) ?? build.version)
                            .font(.subheadline)
                            .foregroundStyle(Color.primary.opacity(0.6))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    RowGetButton(build: build, onTint: !card.isLight)
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if !last { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }
                }
            }
            .frame(minHeight: ThumbMetrics.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Swipe the cover for the next category. Only starts if you're really going sideways, so it doesn't get in the way of
/// scrolling. iOS 17 can't do that, so it gets a simpler version.
private struct SideSwipe: ViewModifier {
    @Binding var drag: CGFloat
    let step: (Int) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.gesture(HorizontalPan { dx in
                drag = dx
            } ended: { dx, vx in
                withAnimation(Theme.smooth) { drag = 0 }
                if dx < -48 || vx < -500 { step(1) } else if dx > 48 || vx > 500 { step(-1) }
            })
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { value in
                let dx = value.translation.width
                guard abs(dx) > abs(value.translation.height) * 1.2, abs(dx) > 48 else { return }
                step(dx < 0 ? 1 : -1)
            })
        }
    }
}

@available(iOS 18, *)
struct HorizontalPan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let dx = pan.translation(in: pan.view).x
        switch pan.state {
        case .changed: changed(dx)
        case .ended: ended(dx, pan.velocity(in: pan.view).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }
    }
}

/// A quiet press on the symbol tabs: no highlight slab, a brief dim.
private struct TabPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}
