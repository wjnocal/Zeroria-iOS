import SwiftUI
import UIKit

/// Keep a small moving window of independently selectable chapters. Prepending
/// or retiring a leaf moves the content origin by exactly the same distance.
struct ContinuousReader: UIViewRepresentable {
    let book: BookRecord
    let chapter: Int
    let offset: Int
    let scrollY: Int
    let request: Int
    let preferences: ReaderPreferences
    let size: CGSize
    let toggle: () -> Void
    let changed: (Int, Int, Int) -> Void
    let select: (ReaderSelection) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView(frame: CGRect(origin: .zero, size: size))
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        scroll.showsVerticalScrollIndicator = false
        scroll.scrollsToTop = false
        scroll.accessibilityIdentifier = "continuousReader"
        scroll.delegate = context.coordinator
        context.coordinator.addMenuGesture(to: scroll)
        context.coordinator.install(scroll, restorePixels: true)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        let coordinator = context.coordinator
        let old = coordinator.parent
        coordinator.parent = self
        let jump = old.request != request || old.book.id != book.id
        let reflow = old.size != size || old.preferences != preferences
        let replaced = coordinator.leaves.contains { book.chapters[safe: $0.index]?.id != $0.layout.chapterID }
        if jump || reflow || replaced {
            coordinator.install(scroll, restorePixels: jump && !reflow && scrollY > 0)
        } else if old.book.notes != book.notes {
            coordinator.install(scroll, restorePixels: true)
        } else if old.book.chapters.count != book.chapters.count {
            coordinator.fill(scroll)
        }
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate, UITextViewDelegate, UIGestureRecognizerDelegate {
        struct Leaf {
            let index: Int
            let layout: ReadingLayout
            let text: UITextView
        }
        var parent: ContinuousReader
        var leaves = [Leaf]()
        private var adjusting = false
        private let gap: CGFloat = 36
        init(_ parent: ContinuousReader) { self.parent = parent }

        private func makeLeaf(_ index: Int, in scroll: UIScrollView) -> Leaf {
            let chapter = parent.book.chapters[index]
            let layout = ReadingLayout(chapter: chapter, notes: parent.book.notes.filter { $0.chapterIndex == index },
                                       preferences: parent.preferences, size: parent.size, original: parent.book.originalData)
            let view = UITextView(usingTextLayoutManager: false)
            view.accessibilityIdentifier = "chapter-\(index)"
            view.backgroundColor = .clear
            view.textContainer.lineFragmentPadding = 0
            view.textContainerInset = .zero
            view.contentInsetAdjustmentBehavior = .never
            view.isEditable = false
            view.isSelectable = true
            view.isScrollEnabled = false
            view.scrollsToTop = false
            view.attributedText = layout.attributed
            view.delegate = self
            let size = view.sizeThatFits(CGSize(width: parent.size.width, height: .greatestFiniteMagnitude))
            view.frame = CGRect(x: 0, y: 0, width: parent.size.width, height: ceil(size.height))
            scroll.addSubview(view)
            return Leaf(index: index, layout: layout, text: view)
        }

        func install(_ scroll: UIScrollView, restorePixels: Bool) {
            guard parent.book.chapters.indices.contains(parent.chapter) else { return }
            adjusting = true
            leaves.forEach { $0.text.removeFromSuperview() }
            let leaf = makeLeaf(parent.chapter, in: scroll)
            leaves = [leaf]
            var y: CGFloat = 0
            let saved = restorePixels ? CGFloat(parent.scrollY) / UIScreen.main.scale : 0
            if parent.offset > 0 && leaf.layout.attributed.length > 0 {
                let manager = leaf.text.layoutManager
                manager.ensureLayout(for: leaf.text.textContainer)
                let offset = min(leaf.layout.attributed.length - 1, parent.offset + leaf.layout.prefix)
                let glyph = manager.glyphIndexForCharacter(at: offset)
                let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                // A different font, width or synced device may invalidate the old pixel position.
                y = saved >= line.minY - 1 && saved < line.maxY ? saved : line.minY
            } else {
                y = saved
            }
            y = min(max(0, y), max(0, leaf.text.bounds.height - 1))
            // Set up the neighbours before clamping a position near the chapter end.
            arrange(scroll, y: y, clamp: true)
            adjusting = false
        }

        func fill(_ scroll: UIScrollView) {
            guard !adjusting else { return }
            adjusting = true
            arrange(scroll, y: scroll.contentOffset.y, clamp: false)
            adjusting = false
        }

        private func arrange(_ scroll: UIScrollView, y initial: CGFloat, clamp: Bool) {
            let screen = parent.size.height
            var y = initial, height = leaves.last?.text.frame.maxY ?? 0
            while y < screen, let first = leaves.first, first.index > 0 {
                let new = makeLeaf(first.index - 1, in: scroll)
                let delta = new.text.bounds.height + gap
                for leaf in leaves { leaf.text.frame.origin.y += delta }
                leaves.insert(new, at: 0)
                y += delta
                height += delta
            }
            while height < y + 2 * screen, let last = leaves.last, last.index + 1 < parent.book.chapters.count {
                let new = makeLeaf(last.index + 1, in: scroll)
                new.text.frame.origin.y = height + gap
                height = new.text.frame.maxY
                leaves.append(new)
            }
            while leaves.count > 2, leaves[0].text.frame.maxY < y - 2 * screen {
                let removed = leaves.removeFirst()
                removed.text.removeFromSuperview()
                let delta = leaves[0].text.frame.minY
                for leaf in leaves { leaf.text.frame.origin.y -= delta }
                y -= delta
                height -= delta
            }
            while leaves.count > 2, let last = leaves.last, last.text.frame.minY > y + 3 * screen {
                leaves.removeLast().text.removeFromSuperview()
                height = leaves.last?.text.frame.maxY ?? 0
            }
            if clamp { y = max(0, min(y, height - screen)) }
            let size = CGSize(width: parent.size.width, height: height)
            if scroll.contentSize != size { scroll.contentSize = size }
            if abs(scroll.contentOffset.y - y) > 0.01 { scroll.contentOffset = CGPoint(x: 0, y: y) }
        }

        func scrollViewDidScroll(_ scroll: UIScrollView) {
            guard !adjusting, !(scroll is UITextView), scroll.isDragging || scroll.isDecelerating || scroll.isTracking else { return }
            fill(scroll)
            report(scroll)
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { report(scrollView) }

        private func report(_ scroll: UIScrollView) {
            guard !(scroll is UITextView), !adjusting, !leaves.isEmpty else { return }
            let y = max(0, scroll.contentOffset.y)
            let atEnd = y + parent.size.height >= scroll.contentSize.height - 1 && y > 0
            let leaf = atEnd ? leaves[leaves.count - 1] : leaves.last(where: { $0.text.frame.minY <= y + 2 }) ?? leaves[0]
            let local = max(0, min(y - leaf.text.frame.minY, leaf.text.frame.height - 1))
            let manager = leaf.text.layoutManager
            let glyph = manager.glyphIndex(for: CGPoint(x: 1, y: local + 1), in: leaf.text.textContainer)
            let index = glyph < manager.numberOfGlyphs ? manager.characterIndexForGlyph(at: glyph) : leaf.layout.attributed.length
            let offset = max(0, index - leaf.layout.prefix)
            parent.changed(leaf.index, offset, Int((local * UIScreen.main.scale).rounded()))
        }

        func addMenuGesture(to scroll: UIScrollView) {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            scroll.addGestureRecognizer(tap)
        }

        @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
            guard !leaves.contains(where: { $0.text.selectedRange.length > 0 }) else { return }
            parent.toggle()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        func textView(_ text: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let leaf = leaves.first(where: { $0.text === text }) else { return nil }
            return ReadingMenu.make(text, range: range, base: -leaf.layout.prefix, chapter: leaf.index, suggested: suggestedActions) { [weak self] in
                self?.parent.select($0)
            }
        }
    }
}

@MainActor enum ReadingMenu {
    static func make(_ view: UITextView, range: NSRange, base: Int, chapter: Int? = nil,
                     suggested: [UIMenuElement], select: @escaping (ReaderSelection) -> Void) -> UIMenu? {
        let length = (view.text as NSString).length
        guard range.location >= 0, range.location < length, range.length > 0, range.length <= length - range.location else { return nil }
        let start = max(0, base + range.location)
        let count = NSMaxRange(range) + base - start
        guard count > 0 else { return nil }
        let string = (view.text as NSString).substring(with: NSRange(location: start - base, length: count))
        let actions = [false, true].map { comment in
            UIAction(title: comment ? "评论" : "记笔记", image: UIImage(systemName: comment ? "bubble.left" : "highlighter")) { [weak view] _ in
                select(ReaderSelection(offset: start, text: string, chapterIndex: chapter, comment: comment))
                view?.selectedRange = NSRange(location: 0, length: 0)
            }
        }
        return UIMenu(children: actions + suggested)
    }
}
