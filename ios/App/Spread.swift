import SwiftUI

/// How a screen uses the window it is in right now. Everything here comes from the space and text size at hand, never
/// from the device: folding, unfolding, turning and Split View are all just "the window changed size".
///
/// Two facing pages when each page can be about as wide as a phone, like a notebook lying open; one page otherwise.
nonisolated struct SpreadMetrics: Equatable {
    /// Width inside the safe area.
    var width: CGFloat = 0
    /// Where a half-open hinge cuts through from top to bottom, in the same coordinates. Nothing readable goes there.
    var fold: ClosedRange<CGFloat>?
    /// The same for a hinge lying flat across, when the half-open phone is held upright: from the top of this view.
    var level: ClosedRange<CGFloat>?
    var height: CGFloat = 0

    static let gap: CGFloat = 16
    static let margin: CGFloat = 16
    /// The narrowest a page may be at the standard text size. Callers scale it with Dynamic Type.
    static let minPage: CGFloat = 330
    /// Past this a single column of text gets tiring to read across.
    static let maxPage: CGFloat = 640

    func isWide(minPage: CGFloat) -> Bool { width >= minPage * 2 + Self.gap + Self.margin * 2 }

    /// Leading and trailing page, margins and gap excluded. Always whole points: a List that is half a point wider than the
    /// pixels allow can keep measuring its rows for ever, and the app stands still (seen at the largest text size).
    func pages(minPage: CGFloat) -> (leading: ClosedRange<CGFloat>, trailing: ClosedRange<CGFloat>)? {
        guard isWide(minPage: minPage) else { return nil }
        let start = Self.margin, end = (width - Self.margin).rounded(.down)
        // Half open: the gap between the pages sits on the hinge. One page if that would squeeze one of them.
        if let fold {
            let before = fold.lowerBound.rounded(.down), after = fold.upperBound.rounded(.up)
            guard before - start >= minPage * 0.85, end - after >= minPage * 0.85 else { return nil }
            return (start...before, after...end)
        }
        let page = ((end - start - Self.gap) / 2).rounded(.down)
        return (start...(start + page), (end - page)...end)
    }

    /// How much lies below a hinge that runs across. A page gets this much room after its end, so that whatever is on the
    /// hinge, down to the last line, can be scrolled above it.
    var belowLevel: CGFloat { level.map { max(0, height - $0.lowerBound + 24).rounded(.up) } ?? 0 }

    /// Changes when the phone is bent or opened flat.
    var bends: [CGFloat?] { [fold?.lowerBound, level?.lowerBound] }

    /// How much lies behind a hinge that runs from top to bottom.
    var behindFold: CGFloat { fold.map { max(0, width - $0.lowerBound.rounded(.down)) } ?? 0 }

    /// Side padding that keeps whatever can't be split on the bigger side of a half-open hinge.
    var besideFold: (leading: CGFloat, trailing: CGFloat) {
        guard let fold else { return (0, 0) }
        if fold.lowerBound >= width - fold.upperBound { return (0, behindFold) }
        let start = fold.upperBound.rounded(.up)
        return (start, width - start - (width - start).rounded(.down))
    }

    /// Side padding that keeps one column at a comfortable reading width, and on one side of a half-open hinge.
    var readingInsets: (leading: CGFloat, trailing: CGFloat) {
        guard fold == nil else { return besideFold }
        guard width > Self.maxPage + Self.margin * 2 else { return (0, 0) }
        let side = ((width - Self.maxPage) / 2 - Self.margin).rounded()
        return (side, width - side - (width - side * 2).rounded(.down))   // what is left between them is whole points
    }
}

extension View {
    /// Keeps `metrics` equal to the space this view has, including a half-open hinge.
    /// The height is only kept with `tall`, or when a hinge lies across: a list under a search field changes height while it
    /// measures itself, and answering that with another layout never ends.
    func readingSpread(_ metrics: Binding<SpreadMetrics>, tall: Bool = false) -> some View {
        onGeometryChange(for: SpreadMetrics.self) { proxy in
            let level = proxy.levelFold
            return SpreadMetrics(width: proxy.size.width, fold: proxy.verticalFold, level: level, height: tall || level != nil ? proxy.size.height : 0)
        } action: { metrics.wrappedValue = $0 }
    }

    /// A bar across the whole window: on a half-open phone it keeps to the side before the hinge.
    func besideHinge() -> some View { modifier(BesideHinge()) }

    /// For what a sheet shows. iOS puts sheets in the middle of the window, right across a half-open hinge: there the sheet
    /// gets the page size, and what is in it keeps to one side.
    @ViewBuilder func sheetBesideHinge(paper: Color = Color(uiColor: .systemGroupedBackground)) -> some View {
        if #available(iOS 18, *) { modifier(SheetBesideHinge(paper: paper)) } else { self }
    }

    /// For a scroll view that uses none of the others: held half open and upright, its end can be scrolled above the hinge.
    /// (`readableColumn`, `keepsPlace`, `keepsRow` and `sheetBesideHinge` do this too.)
    func roomBelowHinge() -> some View { modifier(ReadsRoomBelowHinge()) }

    /// For bars that stay on screen: their text stops growing where iOS's own bars stop, or at the largest sizes they would
    /// cover the page. Give their buttons `accessibilityShowsLargeContentViewer()`: held down, they show themselves large.
    func pinnedBar() -> some View { dynamicTypeSize(...DynamicTypeSize.xxxLarge) }

    /// Lists and forms on a wide window: a comfortable column in the middle, scrollable from anywhere.
    func readableColumn() -> some View { modifier(ReadableColumn()) }

    /// Which page this belongs to when the window shows two. Ignored on one page.
    func page(_ side: SpreadSide) -> some View { layoutValue(key: SpreadSide.self, value: side) }
}

#if DEBUG
/// Ordinary simulators have no hinge: tests put one here, in window coordinates.
enum PretendHinge { nonisolated(unsafe) static var inWindow: CGRect? }
#endif

nonisolated extension GeometryProxy {
    /// Half-open hinges in this view's own coordinates.
    private var hinges: [CGRect] {
        #if DEBUG
        let here = frame(in: .global)   // asked for without a hinge too: then one that appears is noticed as soon as anything moves
        if let hinge = PretendHinge.inWindow { return [hinge.offsetBy(dx: -here.minX, dy: -here.minY)] }
        #endif
        guard #available(iOS 27.1, *) else { return [] }
        return reservedRegions(kind: .division).map(\.frame)
    }

    /// The part of a half-open hinge that runs from top to bottom through this view.
    var verticalFold: ClosedRange<CGFloat>? {
        guard let fold = hinges.first(where: { $0.height > $0.width }), fold.minX > 0, fold.maxX < size.width else { return nil }
        return fold.minX...fold.maxX
    }

    /// The part of a half-open hinge that lies across this view, when the phone is held upright.
    var levelFold: ClosedRange<CGFloat>? {
        guard let fold = hinges.first(where: { $0.width > $0.height }), fold.minY > 0, fold.maxY < size.height else { return nil }
        return fold.minY...fold.maxY
    }
}

private struct ReadableColumn: ViewModifier {
    @State private var metrics = SpreadMetrics()

    func body(content: Content) -> some View {
        let insets = metrics.readingInsets
        content
            .safeAreaPadding(.leading, insets.leading)
            .safeAreaPadding(.trailing, insets.trailing)
            .modifier(RoomBelowHinge(metrics: metrics))
            .readingSpread($metrics)
    }
}

extension EnvironmentValues {
    @Entry fileprivate var inHingeSheet = false
}

private struct RoomBelowHinge: ViewModifier {
    let metrics: SpreadMetrics
    /// iOS moves a sheet up and down for the keyboard without telling what is in it, so there the hinge is only known roughly.
    @Environment(\.inHingeSheet) private var inSheet

    func body(content: Content) -> some View {
        let room = inSheet ? max(metrics.belowLevel, (metrics.height * 0.75).rounded()) : metrics.belowLevel
        // nil leaves the margin iOS would give.
        content.contentMargins(.bottom, metrics.level == nil ? nil : room, for: .scrollContent)
    }
}

private struct ReadsRoomBelowHinge: ViewModifier {
    @State private var metrics = SpreadMetrics()
    func body(content: Content) -> some View { content.modifier(RoomBelowHinge(metrics: metrics)).readingSpread($metrics) }
}

private struct BesideHinge: ViewModifier {
    @State private var metrics = SpreadMetrics()

    func body(content: Content) -> some View {
        content
            .padding(.leading, metrics.besideFold.leading)
            .padding(.trailing, metrics.besideFold.trailing)
            .frame(maxWidth: .infinity)
            .readingSpread($metrics)
    }
}

@available(iOS 18, *)
private struct SheetBesideHinge: ViewModifier {
    /// What the other side shows: the colour of the sheet's own page.
    let paper: Color
    @State private var metrics = SpreadMetrics()

    func body(content: Content) -> some View {
        content
            .padding(.leading, metrics.besideFold.leading)
            .padding(.trailing, metrics.besideFold.trailing)
            .modifier(RoomBelowHinge(metrics: metrics))
            .environment(\.inHingeSheet, true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(metrics.fold == nil ? .clear : paper, ignoresSafeAreaEdges: .all)
            .readingSpread($metrics)
            .presentationSizing(HingeSizing(half: metrics.fold != nil))
    }

    nonisolated private struct HingeSizing: PresentationSizing {
        var half: Bool
        func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
            half ? PagePresentationSizing.page.proposedSize(for: root, context: context)
                : AutomaticPresentationSizing.automatic.proposedSize(for: root, context: context)
        }
    }
}

nonisolated enum SpreadSide: LayoutValueKey {
    static let defaultValue = SpreadSide.leading
    /// Left page, right page, or across both (above the pages).
    case leading, trailing, across
}

/// Stacks its children in reading order on one page, or deals them onto two facing pages. The children stay the same
/// views either way, so nothing typed, scrolled or half-finished is lost when the window changes.
struct SpreadStack<Content: View>: View {
    var spacing: CGFloat = 14
    /// Space under the page edge; one-page screens keep the margins they always had.
    var margin: CGFloat = SpreadMetrics.margin
    /// How wide a single page gets. The default keeps text readable; a grid of pictures can have it all with `.infinity`.
    var widest: CGFloat = SpreadMetrics.maxPage
    @ViewBuilder var content: Content
    @ScaledMetric(relativeTo: .body) private var minPage = SpreadMetrics.minPage
    @State private var fold: ClosedRange<CGFloat>?
    @Environment(\.spreadMap) private var map

    var body: some View {
        SpreadLayout(spacing: spacing, margin: margin, minPage: minPage, fold: fold, map: map, widest: widest) {
            if #available(iOS 18, *) {
                Group(subviews: content) { subviews in
                    ForEach(subviews) { subview in
                        subview.layoutValue(key: SpreadBlockID.self, value: SpreadKey(raw: subview.id))
                    }
                }
            } else {
                content
            }
        }
            // Only the hinge that runs from top to bottom: one that lies across moves by at every scroll.
            .onGeometryChange(for: ClosedRange<CGFloat>?.self) { $0.verticalFold } action: { fold = $0 }
    }
}

nonisolated struct SpreadKey: Hashable, @unchecked Sendable {
    let raw: AnyHashable
}

private nonisolated enum SpreadBlockID: LayoutValueKey {
    static let defaultValue: SpreadKey? = nil
}

nonisolated struct SpreadLayout: Layout {
    var spacing: CGFloat
    var margin: CGFloat
    var minPage: CGFloat
    var fold: ClosedRange<CGFloat>?
    var map: SpreadMap?
    var widest: CGFloat = SpreadMetrics.maxPage

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        return CGSize(width: width, height: frames(width: width, subviews: subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(width: bounds.width, subviews: subviews)
        let keys = subviews.indices.map { i in subviews[i][SpreadBlockID.self] ?? SpreadKey(raw: i) }
        map?.put(frames, keys: keys)
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        // Half open, nothing may lie across the hinge.
        let sides = subviews.map { fold != nil && $0[SpreadSide.self] == .across ? .leading : $0[SpreadSide.self] }
        func height(_ i: Int, _ width: CGFloat) -> CGFloat { subviews[i].sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let metrics = SpreadMetrics(width: width, fold: fold)
        guard let pages = metrics.pages(minPage: minPage), sides.contains(.trailing), sides.contains(.leading) else {
            // One page. On a wide window (nothing for the second page, or large text) a comfortable column in the middle,
            // or on one side of a half-open hinge.
            var page = min(width - margin * 2, max(widest, minPage)).rounded(.down)
            var x = ((width - page) / 2).rounded()
            if let fold, x < fold.upperBound, x + page > fold.lowerBound {
                let before = (fold.lowerBound - margin).rounded(.down), after = (width - margin - fold.upperBound).rounded(.down)
                (x, page) = before >= after ? (margin, before) : (fold.upperBound.rounded(.up), after)
            }
            var y: CGFloat = 0
            return subviews.indices.map { i in
                if i > 0 { y += spacing }
                let frame = CGRect(x: x, y: y, width: page, height: height(i, page))
                y = frame.maxY
                return frame
            }
        }
        var top: CGFloat = 0, left: CGFloat = 0, right: CGFloat = 0
        return subviews.indices.map { i in
            let page: ClosedRange<CGFloat>
            let y: CGFloat
            switch sides[i] {
            case .across:
                page = pages.leading.lowerBound...pages.trailing.upperBound
                y = max(top, left, right)
            case .leading: page = pages.leading; y = left
            case .trailing: page = pages.trailing; y = right
            }
            let width = page.upperBound - page.lowerBound
            let frame = CGRect(x: page.lowerBound, y: y, width: width, height: height(i, width))
            let next = frame.maxY + spacing
            switch sides[i] {
            case .across: top = next; left = next; right = next
            case .leading: left = next
            case .trailing: right = next
            }
            return frame
        }
    }
}

// MARK: - Keeping the place

/// Where a SpreadStack last put its children, so the scroll view around it finds them again after the pages change.
/// A layout may run on any thread, hence the lock.
nonisolated final class SpreadMap: @unchecked Sendable {
    fileprivate struct Entry { var key: SpreadKey, frame: CGRect }
    private let lock = NSLock()
    private var placed: [Entry] = []
    private var tell: (@MainActor @Sendable () -> Void)?

    var frames: [CGRect] { lock.withLock { placed.map(\.frame) } }
    fileprivate var entries: [Entry] { lock.withLock { placed } }

    /// Told when something on the page came, went or grew.
    func onChange(_ tell: @escaping @MainActor @Sendable () -> Void) { lock.withLock { self.tell = tell } }

    func put(_ new: [CGRect]) {
        put(new, keys: new.indices.map { SpreadKey(raw: $0) })
    }

    fileprivate func put(_ new: [CGRect], keys: [SpreadKey]) {
        let entries = zip(keys, new).map { Entry(key: $0, frame: $1) }
        let tell: (@MainActor @Sendable () -> Void)? = lock.withLock {
            let same = entries.count == placed.count && zip(entries, placed).allSatisfy {
                $0.key == $1.key && abs($0.frame.height - $1.frame.height) < 1
            }
            placed = entries
            return same ? nil : self.tell
        }
        if let tell { Task { @MainActor in tell() } }
    }
}

extension EnvironmentValues {
    @Entry var spreadMap: SpreadMap?
}

extension View {
    /// For a scroll view with a SpreadStack in it. One page and two pages have different heights, so the same scroll
    /// offset would show something else after folding: this brings back the part that was being read.
    /// Reading the scroll position needs iOS 18; no iPhone Duo runs anything older, so there the view is left as it is.
    @ViewBuilder func keepsPlace() -> some View {
        if #available(iOS 18, *) { modifier(KeepsPlace()) } else { self }
    }

    /// The same for a List that gains or loses rows when the window changes. Its rows say which one they are with `keptRow`.
    /// A List with the same rows in every window doesn't need it: iOS keeps its place by itself, to the point.
    @ViewBuilder func keepsRow() -> some View {
        if #available(iOS 18, *) { modifier(KeepsRow()) } else { self }
    }
    func keptRow(_ id: some Hashable) -> some View { modifier(KeptRow(id: id)) }
}

/// What a scroll view shows, in the coordinates of its content.
@available(iOS 18, *)
nonisolated struct ScrollWindow: Equatable {
    var width: CGFloat, top: CGFloat, height: CGFloat, end: CGFloat, above: CGFloat, below: CGFloat

    init(_ g: ScrollGeometry) {
        width = g.containerSize.width
        above = g.contentInsets.top
        below = g.contentInsets.bottom
        top = g.contentOffset.y + above
        // What lies between the bars. `containerSize` is that already for a ScrollView, but not for a List (iOS 26 and 27);
        // `visibleRect` runs on under the bars for both.
        height = max(1, g.visibleRect.height - above - below)
        end = g.contentSize.height
    }

    var last: CGFloat { max(0, end - height) }
}

/// Tells someone scrolling from the pages changing width. Changing this redraws nothing.
@available(iOS 18, *)
@MainActor class Settling {
    enum Change { case scrolled, resized, other }
    private var resized = Date.distantPast
    private var touching = false
    private(set) var scrolling = false
    private var note: DispatchWorkItem?
    private var retries: [DispatchWorkItem] = []
    var settling: Bool { resized.timeIntervalSinceNow > -0.6 }

    /// A fold is a series of sizes, and the text settles after the last one: until then whatever moves is moved back.
    func change(_ old: ScrollWindow, _ new: ScrollWindow) -> Change {
        if abs(new.width - old.width) > 0.5 { began() }
        if settling { return .resized }
        var moved = old
        moved.top = new.top
        return moved == new ? .scrolled : .other
    }

    /// The pages get other widths: the window did, or the phone was bent and a hinge came or went.
    func began() { if !touching { resized = .now } }

    /// With a finger on the page it goes where the finger says: nothing is put back until it lets go.
    func touched(_ phase: ScrollPhase) {
        touching = phase == .tracking || phase == .interacting
        scrolling = touching || phase == .decelerating
        if touching { resized = .distantPast }
    }

    /// Note the place once everything has come to rest. Not at once, because bending the phone can change the page a moment
    /// before the hinge itself is noticed, and then the old note is the right one.
    func noteSoon() {
        note?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            note = nil
            if !settling { look() }
        }
        note = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// What is on screen right now is what is being read.
    func look() {}

    /// Put it back once more a little later, for what moves after the first time. Only the last fold counts.
    func again(after waits: [Double], _ putBack: @escaping () -> Void) {
        retries.forEach { $0.cancel() }
        retries = waits.map { wait in
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if settling { putBack() }
                if wait == waits.last { retries = [] }   // or this and what it holds on to would keep each other
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
            return work
        }
    }
}

@available(iOS 18, *)
struct KeepsPlace: ViewModifier {
    final class Notes: Settling {
        /// The part of one child that was on screen, as fractions of its height. The one in the middle counts double.
        struct Piece {
            var key: SpreadKey
            var from: CGFloat
            var to: CGFloat
            var weight: CGFloat = 1
            var nearby: [SpreadKey] = []
        }
        let map = SpreadMap()
        private var seen: [Piece] = []
        // 展開後反覆重排仍保留原處。讀者在新寬度捲動後，才改記新位置。
        private var reference: ScrollWindow?
        private var phase: ScrollPhase = .idle
        private var expectingTop = false

        private var moving: Bool {
            phase == .interacting || phase == .decelerating || phase == .animating
        }

        private func atReadingWidth(_ w: ScrollWindow) -> Bool {
            guard let reference else { return true }
            return abs(w.width - reference.width) <= 0.5
        }

        override func touched(_ phase: ScrollPhase) {
            self.phase = phase
            super.touched(phase)
        }

        #if DEBUG
        // 開啟追蹤時，每次啟動重寫一份，只記幾何資料與捲動判斷。
        private static let traceFile: FileHandle? = {
            guard ProcessInfo.processInfo.arguments.contains("-SpreadTrace") else { return nil }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("Spread-trace.log")
            let header = "time view phase action pieces old/new=(width,height,top,end,above,below,last)\n"
            do {
                try Data(header.utf8).write(to: file, options: .atomic)
                let handle = try FileHandle(forWritingTo: file)
                try handle.seekToEnd()
                return handle
            } catch { return nil }
        }()
        private static var nextID = 0
        private lazy var traceID: Int = { Self.nextID += 1; return Self.nextID }()
        private func trace(_ old: ScrollWindow, _ new: ScrollWindow, _ action: String) {
            guard let file = Self.traceFile else { return }
            func values(_ w: ScrollWindow) -> String {
                "\(w.width),\(w.height),\(w.top),\(w.end),\(w.above),\(w.below),\(w.last)"
            }
            let line = "\(CACurrentMediaTime()) \(traceID) \(phase) \(action) \(seen.count) \(values(old)) \(values(new))\n"
            try? file.write(contentsOf: Data(line.utf8))
        }
        #endif

        var window: ScrollWindow?

        override init() {
            super.init()
            // The pieces are counted from the top of the page: when one comes or goes, count them again.
            map.onChange { [weak self] in self?.noteSoon() }
        }

        func handle(_ old: ScrollWindow, _ new: ScrollWindow) -> Change {
            window = new
            let kind = change(old, new)
            // 程式直接回頂不一定有捲動階段。排除自己要求的還原、留白改變和另一欄重排。
            let here = atReadingWidth(new)
            let jump = !expectingTop && old.top > 4 && new.top <= 4 &&
                old.width == new.width && old.height == new.height && old.above == new.above && old.below == new.below &&
                (new.end == old.end || (here && new.end > old.end))
            // 上緣留白先變、內容下一筆才跟上時，第二筆只是對齊原本的頂端。
            if moving || new.top <= 4 {
                expectingTop = false
            } else if old.top <= 4 && old.above != new.above && abs((new.top - old.top) - (new.above - old.above)) < 0.5 {
                expectingTop = true
            } else if old.width != new.width || (kind == .scrolled && old.top != new.top) {
                expectingTop = false
            }
            let record = old.top != new.top && new.last > 4 &&
                (moving || jump || (kind == .scrolled && here && new.top > 4))
            if record {
                scrolled()
            } else if kind == .other && new.top > 4 && new.top != old.top {
                noteSoon()
            }
            #if DEBUG
            if Self.traceFile != nil {
                let action = record ? (new.top <= 4 ? "top" : "record") : (kind == .resized ? "restore" : "keep")
                trace(old, new, "\(kind)/\(action)")
            }
            #endif
            return kind
        }

        /// 區塊增減後只在原閱讀寬度重算，才不會把另一欄當成正在看的內容。
        override func look() {
            guard !expectingTop, let w = window, w.top > 4, atReadingWidth(w) else { return }
            scrolled()
        }

        /// Someone scrolled: what is on screen now is what is being read, and at the top it is the top.
        func scrolled() {
            guard let w = window, w.last > 4 else { return }   // nobody scrolls a page that fits
            guard w.top > 4 else { seen = []; reference = nil; return }   // at the top, stay at the top
            let entries = map.entries
            guard !entries.isEmpty else { return }
            var pieces: [Piece] = []
            let middle = w.top + w.height / 2
            var nearest = CGFloat.infinity, main = 0
            for (index, entry) in entries.enumerated() {
                let f = entry.frame
                let from = max(f.minY, w.top), to = min(f.maxY, w.top + w.height)
                guard to - from > 8 else { continue }
                // The one that covers the middle; of two next to each other, the one whose own middle is nearer.
                let away = max(f.minY - middle, middle - f.maxY, 0) + abs(f.midY - middle) / 10_000
                if away < nearest { nearest = away; main = pieces.count }
                var nearby: [SpreadKey] = []
                let maxOffset = max(index, entries.count - 1 - index)
                if maxOffset >= 1 {
                    for step in 1...maxOffset {
                        if index + step < entries.count { nearby.append(entries[index + step].key) }
                        if index - step >= 0 { nearby.append(entries[index - step].key) }
                    }
                }
                pieces.append(Piece(key: entry.key, from: (from - f.minY) / max(1, f.height), to: (to - f.minY) / max(1, f.height), nearby: nearby))
            }
            guard pieces.indices.contains(main) else { return }
            pieces[main].weight = 2
            seen = pieces
            reference = w
        }

        func restore(_ scroll: (CGFloat) -> Void) {
            guard !moving, let top = wanted else { return }
            expectingTop = top <= 4
            scroll(top)
        }

        /// Where most of what was on screen is on screen again, or nil when it is already. Folding back gives exactly the old place.
        var wanted: CGFloat? {
            guard settling, let w = window else { return nil }
            // 最後一個區塊下面的留白沒列進位置表。回到相同寬度和內容長度時補回這段。
            if let r = reference, atReadingWidth(w), abs(r.end - w.end) <= 1, r.top >= r.last - 1 {
                return abs(w.top - w.last) > 1 ? w.last : nil
            }
            let entries = map.entries
            let byKey = Dictionary(entries.map { ($0.key, $0.frame) }, uniquingKeysWith: { first, _ in first })
            var pieces = seen.compactMap { piece -> (from: CGFloat, to: CGFloat, weight: CGFloat)? in
                guard let f = byKey[piece.key] else { return nil }
                return (f.minY + f.height * piece.from, f.minY + f.height * piece.to, piece.weight)
            }
            if pieces.isEmpty, let main = seen.max(by: { $0.weight < $1.weight }) ?? seen.first {
                if let sibling = main.nearby.first(where: { byKey[$0] != nil }), let f = byKey[sibling] {
                    pieces = [(f.minY, f.minY + min(f.height, w.height), main.weight)]
                }
            }
            guard !pieces.isEmpty else { return nil }
            func shows(_ top: CGFloat) -> CGFloat {
                pieces.reduce(0) { $0 + max(0, min($1.to, top + w.height) - max($1.from, top)) * $1.weight }
            }
            let choices = pieces.flatMap { [$0.from, $0.to - w.height, ($0.from + $0.to - w.height) / 2] }.map { min(max($0, 0), w.last) }
            guard let best = choices.max(by: { shows($0) < shows($1) }), shows(best) > shows(w.top) + 1 else { return nil }
            return best
        }
    }

    @State private var notes = Notes()
    @State private var position = ScrollPosition()
    @State private var metrics = SpreadMetrics()

    func body(content: Content) -> some View {
        content
            .environment(\.spreadMap, notes.map)
            .modifier(RoomBelowHinge(metrics: metrics))
            .readingSpread($metrics)
            .scrollPosition($position)
            .onScrollGeometryChange(for: ScrollWindow.self, of: ScrollWindow.init) { old, new in
                if notes.handle(old, new) == .resized { putBack() }
            }
            .onChange(of: metrics.bends) {
                notes.began()
                // One page can change while the longer one next to it, and with it the length of it all, stays as it is.
                notes.again(after: [0.1, 0.35], putBack)
            }
            .onScrollPhaseChange { _, phase in notes.touched(phase) }
    }

    private func putBack() { notes.restore { position.scrollTo(y: $0) } }
}

/// Where the rows of a List are on the screen, in their own words, and when they said so. A row that left the window keeps
/// its last word, so only what was said last counts: everything in view moves together.
@MainActor final class RowMap {
    struct Place {
        var top: CGFloat, height: CGFloat, said: TimeInterval
        /// Scrolls to this row. It knows the real type of the row's id: an `AnyHashable` is not found by `scrollTo`.
        var go: @MainActor (ScrollViewProxy, UnitPoint) -> Void
    }
    private(set) var places: [AnyHashable: Place] = [:]
    /// Told when a row is no longer there: scrolled away, or deleted.
    var left: ((AnyHashable) -> Void)?

    func put(_ id: AnyHashable, _ place: Place?) {
        places[id] = place
        if place == nil { left?(id) }
    }

    func inView() -> [(id: AnyHashable, place: Place)] {
        guard let last = places.values.map(\.said).max() else { return [] }
        return places.compactMap { $0.value.said > last - 0.1 ? ($0.key, $0.value) : nil }
    }
}

extension EnvironmentValues {
    @Entry var rowMap: RowMap?
}

private struct KeptRow<ID: Hashable>: ViewModifier {
    let id: ID
    @Environment(\.rowMap) private var map

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                map?.put(id, .init(top: $0.minY, height: $0.height, said: CACurrentMediaTime()) { [id] proxy, anchor in proxy.scrollTo(id, anchor: anchor) })
            }
            .onDisappear { map?.put(id, nil) }
    }
}

@available(iOS 18, *)
private struct KeepsRow: ViewModifier {
    /// A List can only bring a row to the top, the middle or the bottom of the window; any other anchor means the middle
    /// (iOS 27). So the note is the row that is nearest to one of the three, and which one: then hardly anything moves.
    private final class Notes: Settling {
        private struct Target {
            var id: AnyHashable
            var edge: CGFloat
            var go: @MainActor (ScrollViewProxy, UnitPoint) -> Void
        }
        let map = RowMap()
        var frame = CGRect.zero, window: ScrollWindow?
        private var targets: [Target] = []
        private var attempt = 0
        private var attemptStarted: TimeInterval = 0
        private var around: CGFloat = 12, looked = Date.distantPast

        override init() {
            super.init()
            // A noted row or its neighbors disappeared while nobody scrolled: refresh or prune once settled.
            map.left = { [weak self] id in
                if let self, !settling, targets.contains(where: { $0.id == id }) { noteSoon() }
            }
        }

        override func began() {
            let wasSettling = settling
            super.began()
            if !wasSettling && settling {
                attempt = 0
                attemptStarted = CACurrentMediaTime()
            }
        }

        /// While it scrolls, look ten times a second at most, after the rows have said where they are.
        func scrolled() {
            if let w = window, w.last > 4, w.top <= 4 {
                if !map.places.isEmpty { targets = []; attempt = 0 }
                return
            }
            if looked.timeIntervalSinceNow < -0.1 {
                looked = .now
                DispatchQueue.main.async { [weak self] in self?.look() }
            }
            noteSoon()
        }

        override func look() {
            guard !settling, let w = window else { return }
            let start = top(w), rows = map.inView().sorted { $0.place.top < $1.place.top }
            guard w.last > 4 else {
                // A list that fits: keep old targets, only prune rows confirmed deleted while siblings remain visible.
                let live = Set(rows.map(\.id))
                if !live.isEmpty, targets.contains(where: { live.contains($0.id) }) {
                    targets.removeAll { !live.contains($0.id) }
                    attempt = 0
                }
                return
            }
            guard !rows.isEmpty else { return }
            guard w.top > 4 else { targets = []; attempt = 0; return }   // the start of the list stays the start
            // From one row to the next is one cell: what the row says plus the space around it.
            let gaps = zip(rows, rows.dropFirst()).map { $1.place.top - $0.place.top - $0.place.height }.filter { $0 >= 0 }
            around = min((gaps.min() ?? 24) / 2, 24)
            let cells = rows.map { (id: $0.id, top: $0.place.top - start - around, height: $0.place.height + around * 2) }
                .filter { $0.top > -$0.height / 2 && $0.top < w.height - $0.height / 2 }
            guard let first = cells.first(where: { $0.top > -8 }) else { return }
            targets = []
            attempt = 0
            var least = CGFloat.infinity
            var bestIndex = 0, bestEdge: CGFloat = 0
            for (idx, cell) in cells.enumerated() {
                for at: CGFloat in [0, 0.5, 1] {
                    let move = at * (w.height - cell.height) - cell.top
                    // Rather down than up: what is at the top is being read first.
                    let cost = (move < 0 ? -move * 2.5 : move) + (first.top + move < -8 ? 60 : 0)
                    if cost < least { least = cost; bestIndex = idx; bestEdge = at }
                }
            }
            func targetFor(_ idx: Int, edge: CGFloat? = nil) -> Target? {
                let cell = cells[idx]
                guard let go = map.places[cell.id]?.go else { return nil }
                let chosen = edge ?? ([0, 0.5, 1] as [CGFloat]).min(by: {
                    abs($0 * (w.height - cell.height) - cell.top) < abs($1 * (w.height - cell.height) - cell.top)
                })!
                return Target(id: cell.id, edge: chosen, go: go)
            }
            if let main = targetFor(bestIndex, edge: bestEdge) { targets.append(main) }
            let maxOffset = max(bestIndex, cells.count - 1 - bestIndex)
            if maxOffset >= 1 {
                for step in 1...maxOffset {
                    if bestIndex + step < cells.count, let t = targetFor(bestIndex + step) { targets.append(t) }
                    if bestIndex - step >= 0, let t = targetFor(bestIndex - step) { targets.append(t) }
                }
            }
        }

        /// The row that has to move and where to, or nil when it is there already.
        var wanted: (@MainActor (ScrollViewProxy) -> Void)? {
            guard settling, let w = window, !targets.isEmpty else { return nil }
            let nowTime = CACurrentMediaTime()
            if nowTime - attemptStarted >= 0.2, attempt + 1 < targets.count {
                let current = targets[attempt]
                let alive = map.places[current.id].map { $0.said >= attemptStarted - 0.1 } ?? false
                if !alive {
                    attempt += 1
                    attemptStarted = nowTime
                }
            }
            guard attempt < targets.count else { return nil }
            let target = targets[attempt]
            if let now = map.places[target.id], now.said > nowTime - 1,
               abs(now.top - around - top(w) - target.edge * (w.height - now.height - around * 2)) < 3 { return nil }
            let anchor: UnitPoint = target.edge == 0 ? .top : target.edge == 1 ? .bottom : .center
            return { target.go($0, anchor) }
        }

        /// The upper edge of what can be read. A List reports the space between the bars, although iOS draws it on under them.
        /// One that ignores the safe area reports all of it.
        private func top(_ w: ScrollWindow) -> CGFloat {
            frame.minY + (w.above > 0 && frame.height - w.height > w.above - 1 ? w.above : 0)
        }
    }

    @State private var notes = Notes()
    @State private var metrics = SpreadMetrics()

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .environment(\.rowMap, notes.map)
                .modifier(RoomBelowHinge(metrics: metrics))
                .readingSpread($metrics)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { notes.frame = $0 }
                .onScrollGeometryChange(for: ScrollWindow.self, of: ScrollWindow.init) { old, new in
                    notes.window = new
                    switch notes.change(old, new) {
                    case .scrolled: notes.scrolled()
                    // A list learns how tall its rows are along the way, also a while after a fold: its length alone says
                    // nothing about what is being read. The note names a row, so rows that come and go don't spoil it.
                    case .other:
                        if new.last > 4 && new.top != old.top {
                            if new.top <= 4 {
                                if notes.scrolling || (!notes.map.places.isEmpty && new.end >= old.end - 4) {
                                    notes.scrolled()
                                }
                            } else {
                                notes.noteSoon()
                            }
                        }
                    case .resized: putBack(proxy)
                    }
                }
                .onChange(of: metrics.bends) { notes.began(); putBack(proxy) }
                .onScrollPhaseChange { _, phase in notes.touched(phase) }
        }
    }

    private func putBack(_ proxy: ScrollViewProxy) {
        func now() { notes.wanted?(proxy) }
        now()
        // The rows say where they went after this, and a title that changes size moves them once more.
        notes.again(after: [0.1, 0.25, 0.4, 0.55], now)
    }
}
