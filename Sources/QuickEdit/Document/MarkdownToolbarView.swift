import SwiftUI

struct MarkdownToolbarView: View {
    static let height: CGFloat = 34

    let state: EditorState
    weak var controller: EditorViewController?

    var body: some View {
        HStack(spacing: 4) {
            if state.mode != .preview {
                headingButtons
                divider
                inlineButtons
                divider
                blockButtons
            }
            Spacer(minLength: 8)
            modePicker
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var headingButtons: some View {
        HStack(spacing: 2) {
            formatTextButton("H1", help: "Heading 1") { controller?.setMarkdownHeading(level: 1) }
            formatTextButton("H2", help: "Heading 2") { controller?.setMarkdownHeading(level: 2) }
            formatTextButton("H3", help: "Heading 3") { controller?.setMarkdownHeading(level: 3) }
        }
    }

    private var inlineButtons: some View {
        HStack(spacing: 2) {
            formatIconButton("bold", help: "Bold (⌘B)") { controller?.toggleMarkdownBold(nil) }
            formatIconButton("italic", help: "Italic (⌘I)") { controller?.toggleMarkdownItalic(nil) }
            formatIconButton("strikethrough", help: "Strikethrough (⇧⌘X)") { controller?.toggleMarkdownStrikethrough(nil) }
            formatIconButton("chevron.left.forwardslash.chevron.right", help: "Inline Code (⇧⌘E)") { controller?.toggleMarkdownInlineCode(nil) }
            formatIconButton("link", help: "Insert Link (⌘K)") { controller?.insertMarkdownLink(nil) }
        }
    }

    private var blockButtons: some View {
        HStack(spacing: 2) {
            formatIconButton("text.quote", help: "Blockquote") { controller?.toggleMarkdownQuote(nil) }
            formatIconButton("list.bullet", help: "Bullet List") { controller?.toggleMarkdownBulletList(nil) }
            formatIconButton("checklist", help: "Task Item") { controller?.toggleMarkdownTaskList(nil) }
            if controller?.canRecordVoiceNote == true {
                formatIconButton("mic", help: "Record Voice Note (⌃⌘R)") { controller?.recordVoiceNote(nil) }
            }
        }
    }

    private var modePicker: some View {
        Picker("View", selection: Binding(get: { state.mode }, set: { controller?.setMode($0) })) {
            Text("Rich").tag(EditorMode.rich)
            Text("Source").tag(EditorMode.edit)
            Text("Split").tag(EditorMode.split)
            Text("Preview").tag(EditorMode.preview)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Rich, Source, Split, or Preview (⌘1–⌘4)")
    }

    private var divider: some View {
        Divider()
            .frame(height: 16)
            .padding(.horizontal, 4)
    }

    private func formatTextButton(_ label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .frame(minWidth: 24, minHeight: 22)
                .contentShape(Rectangle())
        }
        .help(help)
    }

    private func formatIconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .help(help)
    }
}
