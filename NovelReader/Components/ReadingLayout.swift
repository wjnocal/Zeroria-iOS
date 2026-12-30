import SwiftUI
import UIKit

struct ReaderSelection: Identifiable {
    var id = UUID()
    var offset: Int
    var text: String
    var chapterIndex: Int?
    var comment = false
    var parent: ReadingNote?
    var editing: ReadingNote?
}

@MainActor
final class ReadingLayout {
    let attributed: NSAttributedString
    let prefix: Int
    let ranges: [NSRange]
    let scroll: Bool
    let size: CGSize
    let chapterID: UUID
    let columns: Int
    let columnWidth: CGFloat
    let gutter: CGFloat

    func spread(at offset: Int) -> Int {
        let index = page(at: offset)
        return index - index % columns
    }

    func selectionBase(_ index: Int) -> Int { ranges[index].location - prefix }

    init(chapter: Chapter, notes: [ReadingNote], preferences p: ReaderPreferences, size: CGSize, original: Data? = nil) {
        chapterID = chapter.id
        self.size = size
        scroll = p.mode == .scroll
        columns = (p.columns ?? .automatic).count(width: size.width, mode: p.mode)
        gutter = columns == 2 ? 36 : 0
        columnWidth = max(1, (size.width - gutter) / CGFloat(columns))
        let font = UIFont.systemFont(ofSize: p.textSize)
        let descriptor = font.fontDescriptor.withDesign(p.font == .serif ? .serif : p.font == .rounded ? .rounded : p.font == .monospaced ? .monospaced : .default)
        let body = UIFont(descriptor: descriptor ?? font.fontDescriptor, size: p.textSize)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = p.lineSpacing
        style.paragraphSpacing = p.paragraphSpacing
        style.firstLineHeadIndent = CGFloat(p.firstLineIndent) * p.textSize
        style.alignment = .justified
        let heading = NSMutableParagraphStyle()
        heading.paragraphSpacing = 24
        heading.lineSpacing = 4
        let foreground = UIColor(p.theme.foreground)
        // Android downloads may already include the heading in the chapter body.
        let embedded = chapter.content.hasPrefix(chapter.title + "\n")
        let output = NSMutableAttributedString(string: embedded ? "" : chapter.title + "\n", attributes: [
            .font: UIFont.boldSystemFont(ofSize: p.textSize + 7), .paragraphStyle: heading, .foregroundColor: foreground
        ])
        prefix = output.length
        output.append(NSAttributedString(string: chapter.content, attributes: [
            .font: body, .foregroundColor: foreground, .paragraphStyle: style
        ]))
        if let images = chapter.images, !images.isEmpty {
            let archive = original.flatMap { try? ZIPArchive(data: $0) }
            let raw = output.string as NSString
            var cursor = prefix
            for item in images {
                let mark = raw.range(of: "\u{fffc}", range: NSRange(location: cursor, length: raw.length - cursor))
                guard mark.location != NSNotFound else { break }
                cursor = NSMaxRange(mark)
                guard let bytes = item.data(in: archive), let thumbnail = ComicParser.thumbnail(bytes, pixels: 1600) else { continue }
                let attachment = NSTextAttachment()
                attachment.image = UIImage(cgImage: thumbnail)
                let w = CGFloat(thumbnail.width), h = CGFloat(thumbnail.height)
                let ratio = min(1, max(1, columnWidth - style.firstLineHeadIndent) / w, max(1, size.height - p.paragraphSpacing - 36) / h)
                attachment.bounds = CGRect(x: 0, y: 0, width: w * ratio, height: h * ratio)
                output.addAttribute(.attachment, value: attachment, range: mark)
            }
        }
        if embedded {
            output.addAttributes([.font: UIFont.boldSystemFont(ofSize: p.textSize + 7), .paragraphStyle: heading],
                                 range: NSRange(location: 0, length: chapter.title.utf16.count))
        }
        // Keep original string indices for WebDAV and notes. Empty HTML paragraphs
        // are spacing, not another full line in addition to paragraphSpacing.
        let empty = NSMutableParagraphStyle()
        empty.maximumLineHeight = 1
        empty.minimumLineHeight = 1
        let blanks = try? NSRegularExpression(pattern: #"(?<=\n)[\t 　]*\n"#)
        blanks?.enumerateMatches(in: output.string, range: NSRange(location: 0, length: output.length)) { match, _, _ in
            if let match {
                output.addAttributes([.font: UIFont.systemFont(ofSize: 1), .paragraphStyle: empty], range: match.range)
            }
        }
        let content = chapter.content as NSString
        for note in notes where !note.selectedText.isEmpty {
            let start = min(content.length, max(0, note.pageStartOffset ?? 0))
            let range = NSRange(location: start, length: note.selectedText.utf16.count)
            let match = NSMaxRange(range) <= content.length && content.substring(with: range) == note.selectedText
                ? range : content.range(of: note.selectedText)
            guard match.location != NSNotFound else { continue }
            let selection = NSRange(location: prefix + match.location, length: match.length)
            if note.isComment {
                output.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                                      .underlineColor: UIColor(Color.seal)], range: selection)
            } else {
                output.addAttributes([.backgroundColor: UIColor(note.color.color).withAlphaComponent(0.25),
                                      .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: UIColor(note.color.color)], range: selection)
            }
        }
        attributed = output
        guard !scroll else { ranges = [NSRange(location: 0, length: output.length)]; return }
        // Lay each page out independently from its actual start. Never reuse
        // the boundaries of a previous pass after the text has reflowed.
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let box = NSTextContainer(size: CGSize(width: columnWidth, height: size.height + 2 * body.lineHeight))
        box.lineFragmentPadding = 0
        manager.addTextContainer(box)
        storage.addLayoutManager(manager)
        let source = output.string as NSString
        var start = 0, pages = [NSRange]()
        let width = columnWidth
        let height = max(1, size.height)
        let estimate = max(256, Int(width * height / max(1, p.textSize * p.textSize) * 2))
        // One pair per layout, never shared with the on-screen reader. Reusing
        // the text systems avoids allocating two UITextViews per candidate line.
        func makeProbe(framed: Bool) -> UITextView {
            let view = UITextView(usingTextLayoutManager:false)
            if framed {
                view.frame = CGRect(x:0,y:0,width:width,height:height)
                view.isScrollEnabled = false
                view.isEditable = false
            }
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            return view
        }
        let detached = makeProbe(framed:false)
        let framed = makeProbe(framed:true)
        func fits(_ text:NSAttributedString, in probe:UITextView) -> Bool {
            // Drop any typing attributes inherited from the previous last
            // paragraph, including a collapsed blank line.
            probe.typingAttributes = [:]
            probe.attributedText = text
            return probe.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude)).height <= height + 0.5
        }
        while start < output.length {
            var length = min(estimate, output.length - start)
            var lines = [Int]()
            repeat {
                let end = NSMaxRange(source.rangeOfComposedCharacterSequence(at: start + length - 1))
                length = end - start
                storage.setAttributedString(Self.segment(output, NSRange(location: start, length: length), prefix))
                let glyphs = manager.glyphRange(for: box)
                lines.removeAll(keepingCapacity: true)
                manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, used, _, range, stop in
                    guard used.maxY <= height + 0.01 else { stop.pointee = true; return }
                    let chars = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
                    if chars.length > 0 { lines.append(NSMaxRange(chars)) }
                }
                if end == output.length || lines.last != length { break }
                length = min(length * 2, output.length - start)
            } while true
            // A trailing paragraph separator can add a final text insertion line.
            // Check that the standalone UITextView fits before committing the cut.
            while let count = lines.last, lines.count > 1 {
                let candidate = Self.segment(output, NSRange(location: start, length: count), prefix)
                // For a regular text line the text container already has the
                // display width. Only a terminal paragraph separator creates a
                // second, empty insertion line that can change with the bounds.
                // Keep the framed check for all separators and illustrated pages.
                let last = source.character(at:start + count - 1)
                let needsFrame = chapter.images?.isEmpty == false ||
                    Unicode.Scalar(last).map(CharacterSet.newlines.contains) == true
                if fits(candidate,in:detached) && (!needsFrame || fits(candidate,in:framed)) { break }
                lines.removeLast()
            }
            let count = lines.last ?? source.rangeOfComposedCharacterSequence(at: start).length
            pages.append(NSRange(location: start, length: count))
            start += count
        }
        ranges = pages
    }

    func page(at offset: Int) -> Int {
        offset <= 0 ? 0 : ranges.lastIndex { $0.location - prefix <= offset } ?? 0
    }

    func offset(_ page: Int) -> Int { max(0, ranges[page].location - prefix) }

    func text(_ page: Int) -> NSAttributedString {
        Self.segment(attributed, ranges[page], prefix)
    }

    private static func segment(_ attributed: NSAttributedString, _ range: NSRange, _ prefix: Int) -> NSAttributedString {
        let segment = NSMutableAttributedString(attributedString: attributed.attributedSubstring(from: range))
        if range.location > prefix, (attributed.string as NSString).character(at: range.location - 1) != 10,
           let style = segment.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
           let continuation = style.mutableCopy() as? NSMutableParagraphStyle {
            continuation.firstLineHeadIndent = 0
            segment.addAttribute(.paragraphStyle, value: continuation,
                                 range: (segment.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0)))
        }
        return segment
    }
}

struct ReadingSurface: UIViewControllerRepresentable {
    var layout: ReadingLayout
    var curl: Bool
    var background: Color
    var offset: Int
    var request: Int
    var action: (Int) -> Void
    var changed: (Int) -> Void
    var select: (ReaderSelection) -> Void
    var annotations = true
    var savedScrollY = 0
    var scrolled: ((Int) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let options: [UIPageViewController.OptionsKey: Any] = curl ? [:] : [.interPageSpacing: 36]
        let pager = UIPageViewController(transitionStyle: curl ? .pageCurl : .scroll, navigationOrientation: .horizontal, options: options)
        pager.view.backgroundColor = UIColor(background)
        let coordinator = context.coordinator
        pager.delegate = coordinator
        pager.dataSource = layout.scroll ? nil : coordinator
        coordinator.install(pager)
        return pager
    }

    func updateUIViewController(_ pager: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        pager.view.backgroundColor = UIColor(background)
        let old = coordinator.parent
        coordinator.parent = self
        if old.layout !== layout || old.request != request { coordinator.install(pager) }
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDelegate, UIPageViewControllerDataSource, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: ReadingSurface
        weak var pager: UIPageViewController?
        var turning = false
        var pendingInstall = false
        init(_ parent: ReadingSurface) { self.parent = parent }

        func install(_ pager: UIPageViewController) {
            self.pager = pager
            guard !turning else { pendingInstall = true; return }
            pendingInstall = false
            let page = parent.layout.spread(at: parent.offset)
            guard let vc = makePage(page) else { return }
            pager.setViewControllers([vc], direction: .forward, animated: false)
            // The edge tap recognizer below owns taps. Keep the native pan and curl recognizers.
            for case let tap as UITapGestureRecognizer in pager.gestureRecognizers { tap.isEnabled = false }
            if parent.layout.scroll && (parent.offset > 0 || parent.savedScrollY > 0) {
                guard vc.text.attributedText.length > 0 else { return }
                let location = max(0, min(vc.text.attributedText.length - 1, parent.offset + parent.layout.prefix))
                vc.text.layoutManager.ensureLayout(for: vc.text.textContainer)
                let glyph = vc.text.layoutManager.glyphIndexForCharacter(at: location)
                let y = parent.savedScrollY > 0 ? CGFloat(parent.savedScrollY) / UIScreen.main.scale : vc.text.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                let maximum = max(0, vc.text.layoutManager.usedRect(for: vc.text.textContainer).height - parent.layout.size.height)
                vc.text.setContentOffset(CGPoint(x: 0, y: min(y, maximum)), animated: false)
            }
        }

        func makePage(_ index: Int) -> Leaf? {
            let layout = parent.layout
            guard layout.ranges.indices.contains(index) else { return nil }
            let vc = Leaf()
            vc.index = index
            vc.layout = layout
            let container = UIStackView(frame: CGRect(origin: .zero, size: layout.size))
            container.spacing = layout.gutter
            container.axis = .horizontal
            container.distribution = .fillEqually
            container.semanticContentAttribute = .forceLeftToRight
            container.backgroundColor = UIColor(parent.background)
            for column in 0..<layout.columns {
                let n = index + column
                let text = column == 0 ? vc.text : UITextView(usingTextLayoutManager: false)
                configure(text, index: n, layout: layout)
                container.addArrangedSubview(text)
            }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            container.addGestureRecognizer(tap)
            vc.view = container
            return vc
        }

        private func configure(_ text: UITextView, index: Int, layout: ReadingLayout) {
            text.frame = CGRect(x: 0, y: 0, width: layout.columnWidth, height: layout.size.height)
            text.tag = index
            text.accessibilityIdentifier = index % layout.columns == 0 ? "reader.left" : "reader.right"
            text.backgroundColor = UIColor(parent.background)
            text.isEditable = false
            text.isSelectable = true
            text.isScrollEnabled = layout.scroll
            text.alwaysBounceVertical = layout.scroll
            text.showsVerticalScrollIndicator = false
            text.textContainerInset = .zero
            text.textContainer.lineFragmentPadding = 0
            text.contentInsetAdjustmentBehavior = .never
            guard layout.ranges.indices.contains(index) else {
                text.isSelectable = false
                text.isAccessibilityElement = false
                return
            }
            text.attributedText = layout.text(index)
            text.delegate = self
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        @objc func tapped(_ sender: UITapGestureRecognizer) {
            guard let text = sender.view as? UIStackView,
                  !text.arrangedSubviews.contains(where: { (($0 as? UITextView)?.selectedRange.length ?? 0) > 0 }),
                  let pager, let current = pager.viewControllers?.first as? Leaf, !turning else { return }
            let ratio = sender.location(in: text).x / max(1, text.bounds.width)
            let step = parent.layout.scroll ? 0 : ratio < 0.30 ? -1 : ratio > 0.70 ? 1 : 0
            guard step != 0, let next = makePage(current.index + step * current.layout.columns) else { parent.action(step); return }
            turning = true
            pager.setViewControllers([next], direction: step == 1 ? .forward : .reverse,
                                     animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] completed in
                self?.finish(pager, completed: completed)
            }
        }

        func textView(_ text: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard parent.annotations, let page = pager?.viewControllers?.first as? Leaf, range.length > 0 else { return nil }
            guard page.layout.ranges.indices.contains(text.tag), text.isDescendant(of: page.view) else { return nil }
            let base = page.layout.selectionBase(text.tag)
            return ReadingMenu.make(text, range: range, base: base, suggested: suggestedActions) { [weak self] in
                self?.parent.select($0)
            }
        }

        func scrollViewDidScroll(_ view: UIScrollView) {
            guard parent.layout.scroll, view.isDragging || view.isDecelerating, let text = view as? UITextView else { return }
            let glyph = text.layoutManager.glyphIndex(for: CGPoint(x: 1, y: max(0, view.contentOffset.y + 2)), in: text.textContainer)
            let offset = text.layoutManager.characterIndexForGlyph(at: glyph) - parent.layout.prefix
            parent.scrolled?(max(0, Int((view.contentOffset.y * UIScreen.main.scale).rounded())))
            parent.changed(max(0, offset))
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            guard let page = viewController as? Leaf else { return nil }
            return makePage(page.index - page.layout.columns)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            guard let page = viewController as? Leaf else { return nil }
            return makePage(page.index + page.layout.columns)
        }

        func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) { turning = true }
        func pageViewController(_ controller: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            finish(controller, completed: completed)
        }

        private func finish(_ pager: UIPageViewController, completed: Bool) {
            turning = false
            guard !pendingInstall, let page = pager.viewControllers?.first as? Leaf, page.layout === parent.layout else { install(pager); return }
            guard completed else { return }
            parent.changed(parent.layout.offset(page.index))
        }
    }

    final class Leaf: UIViewController {
        var index = 0
        var layout: ReadingLayout!
        let text = UITextView(usingTextLayoutManager: false)
    }
}
