import AppKit

/// Keeps the source and both translations scrolled to the same place in the text. Translations keep the source's
/// paragraphs, so positions are matched paragraph by paragraph (proportionally within a paragraph); when the
/// paragraph counts differ, the whole text is treated as one. The source pane is twice as tall, so it moves less:
/// a source that fits stays put, and scrolling it moves the translations further.
@MainActor
final class ScrollSync {
    private var views: [NSTextView] = []
    private var syncing = false
    /// Whether translations are still coming in, so the panes' ends aren't the end of the text yet.
    var isStreaming: () -> Bool = { false }
    /// Where each pane was last left, before rounding to pixels.
    private var followed: [ObjectIdentifier: (offset: CGFloat, overscroll: CGFloat)] = [:]
    /// How far the user scrolls while a pane that is out of place settles back into it.
    private static let settleDistance: CGFloat = 200
    private var cache: [ObjectIdentifier: (key: [CGFloat], bounds: [CGFloat])] = [:]

    func add(_ textView: NSTextView) {
        guard let clip = textView.enclosingScrollView?.contentView else { return }
        views.append(textView)
        clip.postsBoundsChangedNotifications = true
        // Delivered synchronously: a queued delivery would arrive after `syncing` is reset, and the following pane
        // would then pull the leading one back.
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) {
            [weak self, weak textView] _ in
            MainActor.assumeIsolated {
                guard let self, let textView else { return }
                self.scrolled(textView)
            }
        }
    }

    /// Debug: scrolls `source` to `fraction` of its range through the normal notification path, as if the user
    /// were scrolling it; returns both offsets.
    func debugScroll(_ source: NSTextView, to fraction: CGFloat) -> String {
        guard let from = Self.geometry(source), let scrollView = source.enclosingScrollView else { return "no geometry" }
        debugLeader = source
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: (from.maxOffset * fraction).rounded()))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        debugLeader = nil
        return debugOffsets()
    }

    func debugOffsets() -> String {
        views.map { view in
            let g = Self.geometry(view)!
            let paragraph = boundaries(view, docHeight: g.docHeight).lastIndex { $0 <= g.offset + 1 } ?? 0
            return String(format: "pane %d offset %.1f / %.0f  paragraph at top %d",
                          (view as? PaneTextView)?.pane ?? -1, g.offset, g.maxOffset, paragraph)
        }.joined(separator: " | ")
    }

    private var debugLeader: NSTextView?

    private func scrolled(_ source: NSTextView) {
        guard !syncing, isLeading(source) else { return }
        syncing = true
        defer { syncing = false }
        let offset = source.enclosingScrollView?.contentView.bounds.minY ?? 0
        let previous = followed[ObjectIdentifier(source)]?.offset ?? offset
        for target in views where target !== source { follow(source, with: target, movedFrom: previous) }
        followed[ObjectIdentifier(source)] = (offset, 0)
    }

    /// The pane the user is scrolling: the one under the pointer (wheel, trackpad and its momentum, scroller drags),
    /// or the focused one for keyboard scrolling. Only it leads, so the panes never take turns pulling each other.
    private func isLeading(_ textView: NSTextView) -> Bool {
        if let debugLeader { return debugLeader === textView }
        guard let scrollView = textView.enclosingScrollView, let window = scrollView.window else { return false }
        if NSApp.currentEvent?.type == .keyDown { return window.firstResponder === textView }
        let point = scrollView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return scrollView.bounds.contains(point)
    }

    /// Moves `target` along with `source`. It covers the same stretch of text as the leading pane just did, rather
    /// than jumping to the matching place: that place shifts while a translation streams in, and following it
    /// exactly made the pane twitch back and forth. Any distance between the two is closed gradually as the user
    /// scrolls, never against the direction of the scroll, and is gone by the time the leading pane reaches its end.
    private func follow(_ source: NSTextView, with target: NSTextView, movedFrom previous: CGFloat) {
        guard let from = Self.geometry(source), let to = Self.geometry(target),
              from.maxOffset > 0, to.maxOffset > 0 else { return }
        let streaming = isStreaming()
        // Past either end the leading pane is rubber-banding: the other one stretches by the same amount. The end of
        // a translation still streaming in isn't the end of the text, so nothing else stretches there.
        let inRange = min(max(from.offset, 0), from.maxOffset)
        let overscroll = streaming ? min(from.offset, 0) : from.offset - inRange
        let start = min(max(previous, 0), from.maxOffset)
        let goal = place(inRange, in: source, from, on: target, to, streaming: streaming)
        let goalBefore = place(start, in: source, from, on: target, to, streaming: streaming)

        let scale = target.window?.backingScaleFactor ?? 2
        func pixel(_ y: CGFloat) -> CGFloat { (y * scale).rounded() / scale }
        // Where the target is, before rounding to pixels, unless something else has moved it since.
        let last = followed[ObjectIdentifier(target)]
        let current = last.flatMap { pixel($0.offset + $0.overscroll) == to.offset ? $0.offset : nil }
            ?? min(max(to.offset, 0), to.maxOffset)

        let moved = inRange - start
        let remaining = moved < 0 || (moved == 0 && inRange == 0) ? inRange
            : streaming ? .greatestFiniteMagnitude : from.maxOffset - inRange
        let share = remaining <= 0 ? 1 : min(1, abs(moved) / min(Self.settleDistance, remaining + abs(moved)))
        var next = current + (goal - goalBefore) + (goalBefore - current) * share
        if moved > 0 { next = max(next, current) } else if moved < 0 { next = min(next, current) }
        next = min(max(next, 0), to.maxOffset)
        followed[ObjectIdentifier(target)] = (next, overscroll)

        let offset = pixel(next + overscroll)
        guard let scrollView = target.enclosingScrollView, offset != to.offset else { return }
        // scroll(to:) isn't clamped to the content, so the bounce carries over.
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private typealias Geometry = (offset: CGFloat, maxOffset: CGFloat, docHeight: CGFloat)

    /// The offset in `target` that shows the same text as `offset` does in `source`.
    private func place(_ offset: CGFloat, in source: NSTextView, _ from: Geometry,
                       on target: NSTextView, _ to: Geometry, streaming: Bool) -> CGFloat {
        var sourceBounds = boundaries(source, docHeight: from.docHeight)
        var toBounds = boundaries(target, docHeight: to.docHeight)
        let fromHeader = source.textContainerOrigin.y, toHeader = target.textContainerOrigin.y
        if streaming {
            // Only the paragraphs both panes have so far can be matched, and the last of those may still be growing:
            // from there on the panes move in the proportion seen up to it. Nothing here depends on how much text is
            // still to come, so positions hold still as it arrives.
            let common = min(sourceBounds.count, toBounds.count) - 1
            sourceBounds = Array(sourceBounds.prefix(common))
            toBounds = Array(toBounds.prefix(common))
            let (a, b) = (sourceBounds[common - 1], toBounds[common - 1])
            let ratio = common > 1 && a > fromHeader && b > toHeader ? (b - toHeader) / (a - fromHeader) : 1
            sourceBounds.append(a + from.docHeight)
            toBounds.append(b + from.docHeight * ratio)
        } else if sourceBounds.count != toBounds.count {
            sourceBounds = [0, from.docHeight]
            toBounds = [0, to.docHeight]
        }
        // An image above the leading pane's text has no counterpart: while it scrolls away the others stay at the
        // top.
        if fromHeader > 1, toHeader <= 1 {
            sourceBounds = [0, fromHeader] + sourceBounds.dropFirst()
            toBounds = [0, 0] + toBounds.dropFirst()
        } else if toHeader > 1, fromHeader <= 1 {
            // Led from the other side, the following pane scrolls its image away along with the first paragraphs.
            // Those are merged until they are at least as tall as the image, so a short first line (a title) doesn't
            // make the image race past.
            var k = 1
            while k < sourceBounds.count - 1, sourceBounds[k] < toHeader { k += 1 }
            sourceBounds = [0] + sourceBounds[k...]
            toBounds = [0] + toBounds[k...]
        }
        // The anchor is a line that slides from the top of the view (scrolled to the start) to its bottom (scrolled
        // to the end), so both panes reach their start and end together. Until the end is known it stays at the top.
        let anchor = streaming ? offset : offset * from.docHeight / from.maxOffset
        let i = max(0, min((sourceBounds.lastIndex { $0 <= anchor } ?? 0), sourceBounds.count - 2))
        let span = sourceBounds[i + 1] - sourceBounds[i]
        let fraction = span > 0 ? min(max((anchor - sourceBounds[i]) / span, 0), 1) : 0
        let mapped = toBounds[i] + fraction * (toBounds[i + 1] - toBounds[i])
        return min(max(streaming ? mapped : mapped * to.maxOffset / to.docHeight, 0), to.maxOffset)
    }

    private static func geometry(_ textView: NSTextView) -> Geometry? {
        guard let clip = textView.enclosingScrollView?.contentView else { return nil }
        let docHeight = textView.frame.height
        return (clip.bounds.minY, docHeight - clip.bounds.height, docHeight)
    }

    /// Paragraph positions only change with the text or the pane's size, so they are computed once per layout
    /// rather than on every scrolled frame.
    private func boundaries(_ textView: NSTextView, docHeight: CGFloat) -> [CGFloat] {
        let key = [CGFloat((textView.string as NSString).length), textView.frame.width, docHeight]
        if let cached = cache[ObjectIdentifier(textView)], cached.key == key { return cached.bounds }
        let bounds = Self.boundaries(textView, docHeight: docHeight)
        cache[ObjectIdentifier(textView)] = (key, bounds)
        return bounds
    }

    /// Where each paragraph after the first starts, between 0 and the document's end.
    private static func boundaries(_ textView: NSTextView, docHeight: CGFloat) -> [CGFloat] {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return [0, docHeight] }
        layout.ensureLayout(for: container)
        let text = textView.string as NSString
        var starts: [CGFloat] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { paragraph, range, _, _ in
            guard let paragraph, !paragraph.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            starts.append(layout.boundingRect(forGlyphRange: glyphs, in: container).minY + textView.textContainerOrigin.y)
        }
        return [0] + starts.dropFirst() + [docHeight]
    }
}
