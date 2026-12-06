import AppKit
import QuickEditCore

extension EditorViewController {
    var isRichMarkdown: Bool {
        state.previewKind == .markdown && state.mode == .rich && !state.showsTable
    }

    func refreshRichMarkdown() {
        guard textView != nil else { return }
        if isRichMarkdown {
            MarkdownRichStyler.apply(
                to: document.textStorage,
                layoutManager: layoutManager,
                baseFontSize: CGFloat(settings.fontSize),
                selection: textView.selectedRange()
            )
            updateRichTypingAttributes()
        } else {
            layoutManager.setHiddenSyntaxRanges([])
            layoutManager.setRichDecorations(.empty)
        }
    }

    func updateRichTypingAttributes() {
        guard isRichMarkdown else { return }
        let storage = document.textStorage
        let base = MarkdownRichStyler.baseAttributes(baseFontSize: CGFloat(settings.fontSize))
        let location = textView.selectedRange().location
        if storage.length > 0 {
            let sampleIndex = location > 0 ? min(location - 1, storage.length - 1) : 0
            let attrs = storage.attributes(at: sampleIndex, effectiveRange: nil)
            var typing = base
            if let font = attrs[.font] { typing[.font] = font }
            if let paragraph = attrs[.paragraphStyle] { typing[.paragraphStyle] = paragraph }
            textView.typingAttributes = typing
        } else {
            textView.typingAttributes = base
        }
    }

    func updateRichInsets() {
        guard textView != nil else { return }
        if isRichMarkdown {
            let maxProseWidth: CGFloat = 760
            let horizontal = max(32, floor((textAreaWidth - maxProseWidth) / 2))
            let target = NSSize(width: horizontal, height: 28)
            if textView.textContainerInset != target {
                textView.textContainerInset = target
            }
        } else {
            let target = NSSize(width: 4, height: 6)
            if textView.textContainerInset != target {
                textView.textContainerInset = target
            }
        }
    }

    func openMarkdownLink(_ destination: String) {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
            return
        }
        let base = document.fileURL?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
        let resolved = URL(fileURLWithPath: trimmed, relativeTo: base).standardizedFileURL
        guard FileManager.default.fileExists(atPath: resolved.path) else { return }
        NSDocumentController.shared.openDocument(withContentsOf: resolved, display: true) { _, _, _ in }
    }

    @objc func showRichMarkdown(_ sender: Any?) { setMode(.rich) }

    @objc func toggleMarkdownBold(_ sender: Any?) { toggleInlineWrapper("**", actionName: "Bold") }
    @objc func toggleMarkdownItalic(_ sender: Any?) { toggleInlineWrapper("*", actionName: "Italic") }
    @objc func toggleMarkdownStrikethrough(_ sender: Any?) { toggleInlineWrapper("~~", actionName: "Strikethrough") }
    @objc func toggleMarkdownInlineCode(_ sender: Any?) { toggleInlineWrapper("`", actionName: "Inline Code") }

    @objc func insertMarkdownLink(_ sender: Any?) {
        guard state.previewKind == .markdown, !state.isReadOnly else { return }
        let selection = textView.selectedRange()
        let selected = (textView.string as NSString).substring(with: selection)
        let label = selected.isEmpty ? "link" : selected
        let replacement = "[\(label)](https://)"
        textView.replace(selection, with: replacement)
        textView.undoManager?.setActionName("Insert Link")
        let urlOffset = selection.location + (label as NSString).length + 3
        textView.setSelectedRange(NSRange(location: urlOffset, length: 8))
    }

    func setMarkdownHeading(level: Int) {
        guard state.previewKind == .markdown, !state.isReadOnly, (1...6).contains(level) else { return }
        let targetPrefix = String(repeating: "#", count: level) + " "
        textView.transformSelectedLines { line in
            let stripped = stripHeadingPrefix(line)
            if line.hasPrefix(targetPrefix) { return stripped }
            return targetPrefix + stripped
        }
        textView.undoManager?.setActionName("Heading \(level)")
    }

    @objc func setMarkdownHeading1(_ sender: Any?) { setMarkdownHeading(level: 1) }
    @objc func setMarkdownHeading2(_ sender: Any?) { setMarkdownHeading(level: 2) }
    @objc func setMarkdownHeading3(_ sender: Any?) { setMarkdownHeading(level: 3) }

    @objc func toggleMarkdownQuote(_ sender: Any?) {
        toggleLinePrefix("> ", actionName: "Blockquote")
    }

    @objc func toggleMarkdownBulletList(_ sender: Any?) {
        toggleLinePrefix("- ", actionName: "Bullet List")
    }

    @objc func toggleMarkdownTaskList(_ sender: Any?) {
        toggleLinePrefix("- [ ] ", actionName: "Task List")
    }

    private func toggleInlineWrapper(_ marker: String, actionName: String) {
        guard state.previewKind == .markdown, !state.isReadOnly else { return }
        let text = textView.string as NSString
        let selection = textView.selectedRange()
        let markerLen = (marker as NSString).length

        if selection.length > 0 {
            let selected = text.substring(with: selection)
            if selected.hasPrefix(marker) && selected.hasSuffix(marker) && selection.length >= markerLen * 2 {
                let unwrapped = String(selected.dropFirst(marker.count).dropLast(marker.count))
                textView.replace(selection, with: unwrapped)
                textView.setSelectedRange(NSRange(location: selection.location, length: (unwrapped as NSString).length))
                textView.undoManager?.setActionName(actionName)
                return
            }
            let canUnwrapAround = selection.location >= markerLen
                && NSMaxRange(selection) + markerLen <= text.length
                && text.substring(with: NSRange(location: selection.location - markerLen, length: markerLen)) == marker
                && text.substring(with: NSRange(location: NSMaxRange(selection), length: markerLen)) == marker
            if canUnwrapAround {
                let expanded = NSRange(location: selection.location - markerLen, length: selection.length + markerLen * 2)
                textView.replace(expanded, with: selected)
                textView.setSelectedRange(NSRange(location: expanded.location, length: selection.length))
                textView.undoManager?.setActionName(actionName)
                return
            }
            let wrapped = marker + selected + marker
            textView.replace(selection, with: wrapped)
            textView.setSelectedRange(NSRange(location: selection.location + markerLen, length: selection.length))
            textView.undoManager?.setActionName(actionName)
            return
        }

        textView.replace(selection, with: marker + marker)
        textView.setSelectedRange(NSRange(location: selection.location + markerLen, length: 0))
        textView.undoManager?.setActionName(actionName)
    }

    private func toggleLinePrefix(_ prefix: String, actionName: String) {
        guard state.previewKind == .markdown, !state.isReadOnly else { return }
        textView.transformSelectedLines { line in
            if line.hasPrefix(prefix) { return String(line.dropFirst(prefix.count)) }
            return prefix + line
        }
        textView.undoManager?.setActionName(actionName)
    }

    private func stripHeadingPrefix(_ line: String) -> String {
        var idx = line.startIndex
        var count = 0
        while idx < line.endIndex && line[idx] == "#" && count < 6 {
            idx = line.index(after: idx)
            count += 1
        }
        if count > 0 && idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
            return String(line[line.index(after: idx)...])
        }
        return line
    }
}
