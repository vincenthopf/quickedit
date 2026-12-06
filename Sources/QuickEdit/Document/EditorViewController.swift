import AppKit
import QuickEditSyntax
import QuickEditCore
import SwiftUI

/// A document window's content: the scrollable editor with its line-number ruler, and the status bar.
final class EditorViewController: NSViewController, NSTextViewDelegate, NSTextStorageDelegate, NSMenuItemValidation {
    let document: TextDocument
    private(set) var textView: EditorTextView!
    private(set) var scrollView: NSScrollView!
    var layoutManager: EditorLayoutManager!
    private(set) var ruler: LineNumberRulerView?
    private var splitView: NSSplitView!
    private var statusBar: NSView!
    private var diskChangeBar: NSView!
    private var markdownToolbar: NSView!
    private var previewHost: NSView?
    private(set) var tableController: TableEditorViewController?
    var editorLayoutManager: EditorLayoutManager { layoutManager }
    let preview = PreviewModel()
    private(set) var colorizer: SyntaxColorizer!
    let lineIndex = LineIndex()
    private let riskyIndex = RiskyIndex()
    var settings: AppSettings { .shared }
    var state: EditorState { document.state }
    private var lastActiveLineRange = NSRange(location: NSNotFound, length: 0)

    init(document: TextDocument) {
        self.document = document
        super.init(nibName: nil, bundle: nil)
        document.editor = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let storage = document.textStorage
        layoutManager = EditorLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 6
        layoutManager.addTextContainer(container)

        let textView = EditorTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.displaysLinkToolTips = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.delegate = self
        textView.onMarkdownLinkClick = { [weak self] destination in self?.openMarkdownLink(destination) }
        self.textView = textView
        colorizer = SyntaxColorizer(textView: textView, language: LanguageRegistry.plainText)

        let scrollView = NSScrollView()
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.documentView = textView
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        self.scrollView = scrollView

        let statusBar = NSHostingView(rootView: StatusBarView(state: state, controller: self))
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        self.statusBar = statusBar
        let diskChangeBar = NSHostingView(rootView: DiskChangeBar(state: state, document: document))
        diskChangeBar.translatesAutoresizingMaskIntoConstraints = false
        diskChangeBar.isHidden = true
        self.diskChangeBar = diskChangeBar
        let markdownToolbar = NSHostingView(rootView: MarkdownToolbarView(state: state, controller: self))
        markdownToolbar.translatesAutoresizingMaskIntoConstraints = false
        markdownToolbar.isHidden = true
        self.markdownToolbar = markdownToolbar

        let splitView = NSSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.translatesAutoresizingMaskIntoConstraints = false
        splitView.setContentHuggingPriority(.init(1), for: .vertical)
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        splitView.addArrangedSubview(scrollView)
        self.splitView = splitView

        let root = NSStackView(views: [diskChangeBar, markdownToolbar, splitView, statusBar])
        root.orientation = .vertical
        root.spacing = 0
        root.distribution = .fill
        for bar in root.arrangedSubviews { bar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            statusBar.heightAnchor.constraint(equalToConstant: StatusBarView.height),
            diskChangeBar.heightAnchor.constraint(equalToConstant: DiskChangeBar.height),
            markdownToolbar.heightAnchor.constraint(equalToConstant: MarkdownToolbarView.height),
        ])
        view = root

        storage.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange), name: .editorSettingsDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scrollViewDidResize), name: NSView.frameDidChangeNotification, object: scrollView)
        // The text area also narrows when the gutter widens (line 1000) or a scroller appears: wrapped lines change.
        NotificationCenter.default.addObserver(self, selector: #selector(textAreaDidResize), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(editorDidScroll), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        applySettings()
        documentDidLoad()
    }

    // MARK: Preview

    /// Sets up the preview for Markdown and HTML files (after loading, saving under a new name, or a language change).
    func updatePreviewKind() {
        let kind: PreviewKind? = switch colorizer.language.id {
        case "markdown": .markdown
        case "html": .html
        default: nil
        }
        let changed = kind != state.previewKind
        state.previewKind = kind
        if let kind {
            preview.kind = kind
            preview.directory = document.fileURL?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
            preview.onOpenFile = { url in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
            }
            if changed {
                switch kind {
                case .markdown:
                    state.mode = settings.markdownMode
                case .html:
                    state.mode = settings.editorMode == .rich ? .edit : settings.editorMode
                }
            }
            preview.onTranscribe = kind == .markdown ? { [weak self] source in self?.beginTranscription(source: source) } : nil
        } else {
            state.mode = .edit
        }
        applyMode()
    }

    func setMode(_ mode: EditorMode) {
        guard let kind = state.previewKind else { return }
        let resolved = kind == .markdown ? mode : (mode == .rich ? .edit : mode)
        state.mode = resolved
        switch kind {
        case .markdown: settings.markdownMode = resolved
        case .html: settings.editorMode = resolved
        }
        applyMode()
    }

    /// Switches a CSV/TSV window between the text editor and the table grid.
    func setShowsTable(_ shows: Bool) {
        guard shows != state.showsTable, !shows || state.isTableAvailable else { return }
        state.showsTable = shows
        if shows, tableController == nil {
            let controller = TableEditorViewController(editor: self)
            addChild(controller)
            controller.view.translatesAutoresizingMaskIntoConstraints = true
            splitView.addArrangedSubview(controller.view)
            tableController = controller
        }
        if shows { tableController?.reload() }
        scrollView.isHidden = shows
        tableController?.view.isHidden = !shows
        splitView.adjustSubviews()
        if !shows, let window = view.window { window.makeFirstResponder(textView) }
        if !shows { refreshEditorAfterShowing() }
    }

    /// The editor was hidden (Table or Preview mode) while the text changed: its colouring and line numbers only
    /// cover what was visible then, which was nothing. Redo them once it's back on screen and laid out.
    private func refreshEditorAfterShowing() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.scrollView.isHidden else { return }
                self.colorizer.colorVisibleRange()
                self.ruler?.textDidChange()
                self.updatePosition()
            }
        }
    }

    @objc func toggleTable(_ sender: Any?) { setShowsTable(!state.showsTable) }

    func setAllowsRemoteContent(_ allows: Bool) {
        state.allowsRemoteContent = allows
        preview.allowsRemoteContent = allows
    }

    private func applyMode() {
        let mode = state.previewKind == nil ? EditorMode.edit : state.mode
        let showsPreview = mode == .split || mode == .preview
        markdownToolbar.isHidden = state.previewKind != .markdown
        if showsPreview, previewHost == nil {
            let host = NSHostingView(rootView: DocumentPreview(model: preview))
            host.translatesAutoresizingMaskIntoConstraints = true
            splitView.addArrangedSubview(host)
            previewHost = host
        }
        if showsPreview { preview.text = textView.string }
        let wasHidden = scrollView.isHidden
        scrollView.isHidden = mode == .preview
        previewHost?.isHidden = !showsPreview
        splitView.adjustSubviews()
        applyRichModeState()
        if wasHidden && mode != .preview { refreshEditorAfterShowing() }
        if mode == .split, splitView.subviews.count == 2 {
            splitView.setPosition(splitView.bounds.width / 2, ofDividerAt: 0)
        }
        if mode == .preview, let window = view.window, window.firstResponder === textView {
            window.makeFirstResponder(nil)
        }
    }

    private func applyRichModeState() {
        let rich = isRichMarkdown
        textView.isRichMarkdown = rich
        textView.highlightsCurrentLine = rich ? false : settings.highlightCurrentLine
        applyLineNumbers(rich ? false : settings.showLineNumbers)
        let shouldWrap = rich ? true : settings.wrapLines
        let showNumbers = rich ? false : settings.showLineNumbers
        if appliedLayout?.wrap != shouldWrap || appliedLayout?.lineNumbers != showNumbers {
            scrollView.tile()
            applyWrap(shouldWrap)
            appliedLayout = (shouldWrap, showNumbers)
        }
        updateRichInsets()
        colorizer.isEnabled = !rich
        if rich {
            lastActiveLineRange = NSRange(location: NSNotFound, length: 0)
            refreshRichMarkdown()
        } else {
            layoutManager.setHiddenSyntaxRanges([])
            layoutManager.setRichDecorations(.empty)
            applyBaseAttributes(force: true)
            colorizer.colorVisibleRange()
        }
    }

    private var isPreviewVisible: Bool { state.previewKind != nil && (state.mode == .split || state.mode == .preview) }

    @objc private func editorDidScroll() {
        if !isRichMarkdown { colorizer.visibleRangeDidChange() }
        guard isPreviewVisible, state.mode == .split, state.previewKind == .markdown,
              let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
        let visible = textView.visibleRect
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: visible.minY - textView.textContainerOrigin.y), in: container)
        let character = layoutManager.characterIndexForGlyph(at: glyph)
        let line = lineIndex.line(of: character, in: textView.string as NSString) + 1
        if preview.scrollLine != line { preview.scrollLine = line }
    }

    @objc func showEditorOnly(_ sender: Any?) { setMode(.edit) }
    @objc func showSplit(_ sender: Any?) { setMode(.split) }
    @objc func showPreviewOnly(_ sender: Any?) { setMode(.preview) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let modes: [Selector: EditorMode] = [
            #selector(showRichMarkdown(_:)): .rich,
            #selector(showEditorOnly(_:)): .edit,
            #selector(showSplit(_:)): .split,
            #selector(showPreviewOnly(_:)): .preview,
        ]
        if let action = menuItem.action, [#selector(fold(_:)), #selector(unfold(_:)), #selector(foldAll(_:)), #selector(unfoldAll(_:))].contains(action) {
            return validateFoldingItem(menuItem)
        }
        if let action = menuItem.action, [
            #selector(toggleMarkdownBold(_:)),
            #selector(toggleMarkdownItalic(_:)),
            #selector(toggleMarkdownStrikethrough(_:)),
            #selector(toggleMarkdownInlineCode(_:)),
            #selector(insertMarkdownLink(_:)),
            #selector(setMarkdownHeading1(_:)),
            #selector(setMarkdownHeading2(_:)),
            #selector(setMarkdownHeading3(_:)),
            #selector(toggleMarkdownQuote(_:)),
            #selector(toggleMarkdownBulletList(_:)),
            #selector(toggleMarkdownTaskList(_:)),
        ].contains(action) {
            return state.previewKind == .markdown && !state.isReadOnly && state.mode != .preview
        }
        if menuItem.action == #selector(toggleTable(_:)) {
            menuItem.state = state.showsTable ? .on : .off
            return state.isTableAvailable
        }
        if menuItem.action == #selector(recordVoiceNote(_:)) {
            menuItem.title = state.voiceRecorder.isRecording ? "Show Voice Recorder" : "Record Voice Note"
            return canRecordVoiceNote
        }
        if let action = menuItem.action, let mode = modes[action] {
            let allowed = EditorMode.available(for: state.previewKind).contains(mode)
            menuItem.state = allowed && state.mode == mode ? .on : .off
            return allowed
        }
        return true
    }

    func tearDown() {
        NotificationCenter.default.removeObserver(self)
        document.textStorage.delegate = nil
        document.textStorage.removeLayoutManager(layoutManager)
    }

    // MARK: Configuration

    @objc private func settingsDidChange() {
        applySettings()
    }

    /// Applies app settings and the document's indentation and line ending to the editor.
    func applySettings() {
        guard let textView else { return }
        textView.indentation = state.indentation
        textView.lineEnding = state.lineEnding
        textView.isEditable = !state.isReadOnly
        textView.isSelectable = true
        textView.highlightsCurrentLine = isRichMarkdown ? false : settings.highlightCurrentLine
        statusBar.isHidden = !settings.showStatusBar
        layoutManager.showsInvisibles = settings.showInvisibles
        let showNumbers = isRichMarkdown ? false : settings.showLineNumbers
        let shouldWrap = isRichMarkdown ? true : settings.wrapLines
        applyLineNumbers(showNumbers)
        if appliedLayout?.wrap != shouldWrap || appliedLayout?.lineNumbers != showNumbers {
            scrollView.tile()
            applyWrap(shouldWrap)
            appliedLayout = (shouldWrap, showNumbers)
        }
        updateRichInsets()
        if isRichMarkdown {
            currentBaseAttributes = MarkdownRichStyler.baseAttributes(baseFontSize: CGFloat(settings.fontSize))
            refreshRichMarkdown()
        } else {
            applyBaseAttributes()
        }
        scheduleFullLayout()
    }

    private var appliedLayout: (wrap: Bool, lineNumbers: Bool)?

    /// The attributes every character has, kept up to date by `applyBaseAttributes()`.
    private var currentBaseAttributes: [NSAttributedString.Key: Any] = [:]

    private var baseAttributes: [NSAttributedString.Key: Any] {
        let font = settings.editorFont
        let paragraph = NSMutableParagraphStyle()
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        paragraph.tabStops = []
        paragraph.defaultTabInterval = spaceWidth * CGFloat(max(1, state.indentation.width))
        paragraph.lineHeightMultiple = 1.1
        return [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
    }

    private func applyBaseAttributes(force: Bool = false) {
        let attributes = baseAttributes
        if !force, let font = currentBaseAttributes[.font] as? NSFont, font == attributes[.font] as? NSFont,
           currentBaseAttributes[.paragraphStyle] as? NSParagraphStyle == attributes[.paragraphStyle] as? NSParagraphStyle {
            return
        }
        currentBaseAttributes = attributes
        let storage = document.textStorage
        textView.typingAttributes = attributes
        textView.font = attributes[.font] as? NSFont
        storage.beginEditing()
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        ruler?.textDidChange()
    }

    private func applyWrap(_ wrap: Bool) {
        guard let container = textView.textContainer else { return }
        let contentSize = NSSize(width: textAreaWidth, height: scrollView.contentSize.height)
        if wrap {
            scrollView.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            container.widthTracksTextView = true
            textView.setFrameSize(NSSize(width: contentSize.width, height: textView.frame.height))
        } else {
            scrollView.hasHorizontalScroller = true
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            container.widthTracksTextView = false
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        }
        textView.minSize = NSSize(width: wrap ? 0 : contentSize.width, height: contentSize.height)
        textView.sizeToFit()
    }

    // MARK: Full layout

    /// Files up to this length (UTF-16 units, ~1 s of layout in all) are laid out completely while the app is idle.
    static let fullLayoutMaximumLength = 4_000_000

    private var isFullLayoutScheduled = false

    /// Non-contiguous layout lays out only the text that was shown and guesses the height of the rest, short by about
    /// a third, and never finishes the job by itself. A fast scroll then stops at the guessed end and waits while the
    /// real text is laid out, again and again. So the rest is laid out in slices of a few milliseconds whenever
    /// layout was thrown away (opening, resizing, settings, folding); after an edit there's nothing left to do.
    func scheduleFullLayout() {
        guard !isFullLayoutScheduled else { return }
        isFullLayoutScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            MainActor.assumeIsolated { self?.layOutNextSlices() }
        }
    }

    private func layOutNextSlices() {
        isFullLayoutScheduled = false
        let length = document.textStorage.length
        guard length <= Self.fullLayoutMaximumLength else { return }
        let deadline = DispatchTime.now().uptimeNanoseconds + 4_000_000
        while layoutManager.firstUnlaidCharacterIndex() < length {
            let location = layoutManager.firstUnlaidCharacterIndex()
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: location, length: min(8_000, length - location)))
            guard layoutManager.firstUnlaidCharacterIndex() > location else { return }
            if DispatchTime.now().uptimeNanoseconds > deadline {
                scheduleFullLayout()
                return
            }
        }
    }

    @objc private func textAreaDidResize() {
        updateRichInsets()
        scheduleFullLayout()
    }

    @objc private func scrollViewDidResize() {
        updateRichInsets()
        if !isRichMarkdown { colorizer.visibleRangeDidChange() }
        scheduleFullLayout()
        guard !settings.wrapLines && !isRichMarkdown else { return }
        textView.minSize = NSSize(width: textAreaWidth, height: scrollView.contentSize.height)
        textView.sizeToFit()
    }

    var textAreaWidth: CGFloat {
        let clip = scrollView.contentView
        return max(clip.bounds.width - clip.contentInsets.left - clip.contentInsets.right, 0)
    }

    private func applyLineNumbers(_ show: Bool) {
        if show {
            if ruler == nil {
                ruler = LineNumberRulerView(textView: textView, scrollView: scrollView, lineIndex: lineIndex)
                ruler?.editor = self
                scrollView.verticalRulerView = ruler
            }
            scrollView.hasVerticalRuler = true
            scrollView.rulersVisible = true
        } else {
            scrollView.rulersVisible = false
        }
    }

    // MARK: Document events

    /// Called after the document's text was (re)loaded from disk; keeps the caret near `selection`.
    func documentDidLoad(keeping selection: NSRange? = nil) {
        guard textView != nil else { return }
        lineIndex.invalidate()
        riskyIndex.rebuild(document.textStorage.mutableString)
        applySettings()
        if let selection {
            let length = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        }
        updatePosition()
        updateRiskyCount()
        layoutManager.setFoldedRanges([])
        updateLanguage()
    }

    /// Shows or hides the bar about the file on disk (`state.diskChange`).
    func diskChangeDidChange() {
        diskChangeBar?.isHidden = state.diskChange == nil
    }

    /// Runs `change` (a reload from disk) and puts the caret and the scroll position back where they were.
    func keepingViewport(_ change: () throws -> Void) rethrows {
        let selection = textView.selectedRange()
        let origin = scrollView.contentView.bounds.origin
        try change()
        let length = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: Language

    /// Table mode parses every cell and re-parses after each edit: past ~25 MB that takes seconds (TASK-40).
    static let tableModeMaximumLength = 25_000_000

    /// Detects the language from the file name (and a `#!` line) unless the user picked one, then re-highlights.
    func updateLanguage() {
        // The start of the file is enough (`.h` headers are told apart by content), even for a one-line 300 MB file.
        let text = textView.string as NSString
        let head = text.substring(with: NSRange(location: 0, length: min(text.length, 8192)))
        let name = document.fileURL?.lastPathComponent ?? document.displayName ?? ""
        let language = state.languageOverride.flatMap(LanguageRegistry.language(id:))
            ?? LanguageRegistry.detect(fileName: name, firstLine: nil, content: head)
        state.languageName = language.displayName
        textView.commentStyle = CommentStyle(line: language.lineComment, block: language.blockComment.map { ($0.open, $0.close) })
        // Makefiles need tabs: without a file or .editorconfig say, the language's preference wins over Settings.
        if state.indentationSource == .settings, language.prefersTabs, state.indentation.style != .tabs {
            state.indentation = Indentation(style: .tabs, width: state.indentation.width)
            textView.indentation = state.indentation
        }
        colorizer.reset(language: language)
        let isDelimited = ["csv", "tsv"].contains(language.id)
        state.isTableTooLarge = isDelimited && text.length > Self.tableModeMaximumLength
        state.isTableAvailable = isDelimited && !state.isTableTooLarge
        if !state.isTableAvailable, state.showsTable { setShowsTable(false) }
        tableController?.reload()
        updatePreviewKind()
    }

    func setLanguage(id: String?) {
        state.languageOverride = id
        updateLanguage()
    }

    // MARK: Text events

    /// Inserted text always gets the base font and colour, whatever inserted it: text replaced into an empty
    /// storage (Table mode rows, voice notes, line commands) would otherwise get AppKit's default Helvetica in
    /// black, and typing after it would inherit that.
    nonisolated func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters), editedRange.length > 0 else { return }
        MainActor.assumeIsolated {
            // The document's storage is the one being edited (it has no other delegate).
            guard !currentBaseAttributes.isEmpty else { return }
            document.textStorage.setAttributes(currentBaseAttributes, range: editedRange)
        }
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            let text = document.textStorage.mutableString
            lineIndex.edit(editedRange: editedRange, changeInLength: delta, in: text)
            riskyIndex.edit(editedRange: editedRange, changeInLength: delta, in: text)
            if !isRichMarkdown {
                colorizer.textDidEdit(editedRange: editedRange, changeInLength: delta)
            }
            adjustFolds(editedRange: editedRange, changeInLength: delta)
            if state.showsTable { tableController?.textDidChange() }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.isRichMarkdown { self.refreshRichMarkdown() }
                    self.ruler?.textDidChange()
                    self.updatePosition()
                    self.updateRiskyCount()
                    if self.isPreviewVisible { self.preview.text = self.textView.string }
                }
            }
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        updatePosition()
        ruler?.needsDisplay = true
        if isRichMarkdown {
            let text = textView.string as NSString
            let sel = textView.selectedRange()
            let clamped = NSRange(location: min(sel.location, text.length), length: min(sel.length, max(0, text.length - min(sel.location, text.length))))
            let lineRange = text.length > 0 ? text.lineRange(for: clamped) : NSRange(location: 0, length: 0)
            if !NSEqualRanges(lineRange, lastActiveLineRange) {
                lastActiveLineRange = lineRange
                refreshRichMarkdown()
            } else {
                updateRichTypingAttributes()
            }
        }
    }

    private func updatePosition() {
        guard let textView else { return }
        let text = textView.string as NSString
        let selection = textView.selectedRange()
        let line = lineIndex.line(of: selection.location, in: text)
        let lineStart = lineIndex.start(ofLine: line, in: text)
        state.line = line + 1
        // Characters, not UTF-16 units, except far into a long line (a minified file), where counting them would
        // take longer than a keystroke.
        let prefix = NSRange(location: lineStart, length: selection.location - lineStart)
        state.column = (prefix.length <= 10_000 ? text.substring(with: prefix).count : prefix.length) + 1
        state.selectionLength = selection.length
        state.lineCount = lineIndex.lineCount(in: text)
    }

    private func updateRiskyCount() {
        state.riskyCount = riskyIndex.count
    }

    // MARK: Commands

    /// Moves the caret to a 1-based line (and column) and scrolls it into view.
    func goToLine(_ line: Int, column: Int = 1) {
        let text = textView.string as NSString
        let start = lineIndex.start(ofLine: line - 1, in: text)
        let lineRange = text.lineRange(for: NSRange(location: start, length: 0))
        var contentsEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
        let location = min(start + max(column - 1, 0), max(start, min(contentsEnd, NSMaxRange(lineRange))))
        textView.setSelectedRange(NSRange(location: location, length: 0))
        textView.scrollRangeToVisible(NSRange(location: location, length: 0))
    }

    @objc func showGoToLine(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Go to Line"
        alert.informativeText = "Enter a line number, optionally followed by :column."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = "\(state.line)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        Dialogs.show(alert, for: view.window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let parts = field.stringValue.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard let line = parts.first else { return }
            self?.goToLine(line, column: parts.count > 1 ? parts[1] : 1)
        }
    }

    /// Sets the indentation used by Tab, indent commands and tab stops for this file.
    func setIndentation(_ indentation: Indentation) {
        state.indentation = indentation
        state.indentationSource = .manual
        applySettings()
    }

    /// Rewrites leading whitespace to `target` as one undoable change and uses it from now on.
    func convertIndentation(to target: Indentation) {
        let old = textView.string
        let converted = IndentationDetector.convert(old, from: state.indentation, to: target)
        replaceAllText(with: converted, actionName: "Convert Indentation")
        setIndentation(target)
    }

    func detectIndentation() {
        if let detected = IndentationDetector.detect(textView.string) {
            state.indentation = detected
            state.indentationSource = .detected
        } else {
            state.indentation = settings.defaultIndentation
            state.indentationSource = .settings
        }
        applySettings()
    }

    /// Converts every line ending to `ending` as one undoable change; new lines use it from now on.
    func convertLineEndings(to ending: LineEnding) {
        let converted = LineEndings.convert(textView.string, to: ending)
        replaceAllText(with: converted, actionName: "Convert Line Endings")
        state.lineEnding = ending
        state.hasMixedLineEndings = false
        applySettings()
    }

    /// The encoding the next save writes; refuses ones that can't hold the current text.
    func setSaveEncoding(_ encoding: TextEncoding) {
        if (try? TextCodec.encode(textView.string, as: encoding)) == nil {
            presentAlert("The text can't be saved as \(encoding.displayName).", "Some characters don't exist in that encoding.")
            return
        }
        guard encoding != state.encoding else { return }
        state.encoding = encoding
        document.updateChangeCount(.changeDone)
    }

    /// Reads the file from disk again, decoding it as `encoding`.
    func reopen(with encoding: TextEncoding) {
        guard let url = document.fileURL else { return }
        if document.isDocumentEdited {
            presentAlert("Save or revert your changes first.", "Reopening with another encoding reads the file from disk again.")
            return
        }
        do {
            let decoded = try TextCodec.decode(Data(contentsOf: url), as: encoding)
            document.textStorage.replaceCharacters(in: NSRange(location: 0, length: document.textStorage.length), with: decoded.text)
            state.encoding = decoded.encoding
            state.readOnlyReason = decoded.isExact ? nil : "The file can't be read exactly as \(encoding.displayName), so editing is off to avoid damaging it."
            document.undoManager?.removeAllActions()
            documentDidLoad()
        } catch {
            presentAlert("The file can't be read as \(encoding.displayName).", "Choose another encoding.")
        }
    }

    /// Trims trailing whitespace and/or ends the file with a line break, as one undoable change before a save.
    func applySaveTransforms(trimTrailingWhitespace: Bool, insertFinalNewline: Bool) {
        guard !state.isReadOnly, trimTrailingWhitespace || insertFinalNewline else { return }
        var text = textView.string
        if trimTrailingWhitespace { text = WhitespaceTransforms.trimmingTrailingWhitespace(text) }
        if insertFinalNewline { text = WhitespaceTransforms.ensuringFinalNewline(text, lineEnding: state.lineEnding) }
        replaceAllText(with: text, actionName: "Clean Up Whitespace")
    }

    /// Selects the next invisible or look-alike character after the caret (wrapping around) and scrolls to it.
    @objc func revealNextRiskyCharacter(_ sender: Any?) {
        let text = textView.string as NSString
        let after = NSMaxRange(textView.selectedRange())
        let found = RiskyCharacters.scan(text, in: NSRange(location: after, length: text.length - after)).first
            ?? RiskyCharacters.scan(text, in: NSRange(location: 0, length: min(after, text.length))).first
        guard let found else { return }
        textView.setSelectedRange(found.range)
        textView.scrollRangeToVisible(found.range)
        if !AppVariant.isBackground { textView.showFindIndicator(for: found.range) }
        state.lastRevealedRisky = found.name
    }

    /// Replaces the whole text as one undoable change, keeping the caret and scroll position close.
    func replaceAllText(with text: String, actionName: String) {
        guard text != textView.string else { return }
        let selection = textView.selectedRange()
        let visible = scrollView.contentView.bounds.origin
        textView.replace(NSRange(location: 0, length: (textView.string as NSString).length), with: text)
        textView.undoManager?.setActionName(actionName)
        let length = (text as NSString).length
        textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        scrollView.contentView.scroll(to: visible)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func presentAlert(_ message: String, _ information: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = information
        Dialogs.show(alert, for: view.window)
    }
}
