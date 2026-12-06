import AppKit

nonisolated struct MarkdownRichDecorations: Sendable {
    var frontmatter: NSRange?
    var codeBlocks: [NSRange]
    var blockquotes: [NSRange]
    var horizontalRules: [NSRange]

    static let empty = MarkdownRichDecorations(frontmatter: nil, codeBlocks: [], blockquotes: [], horizontalRules: [])
}

enum MarkdownRichStyler {
    static let maximumLength = 2_000_000

    private struct StylePalette {
        let bodyFont: NSFont
        let boldFont: NSFont
        let italicFont: NSFont
        let boldItalicFont: NSFont
        let monoFont: NSFont
        let frontmatterFont: NSFont
        let frontmatterKeyFont: NSFont
        let bodyParagraph: NSParagraphStyle
        let codeParagraph: NSParagraphStyle
        let quoteParagraph: NSParagraphStyle
        let tableParagraph: NSParagraphStyle
        let inlineCodeBg: NSColor
        let syntaxColor: NSColor
        let bodySize: CGFloat

        init(baseFontSize: CGFloat) {
            bodySize = max(14, baseFontSize + 2)
            bodyFont = .systemFont(ofSize: bodySize, weight: .regular)
            boldFont = .systemFont(ofSize: bodySize, weight: .semibold)
            italicFont = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
            boldItalicFont = NSFontManager.shared.convert(boldFont, toHaveTrait: .italicFontMask)
            let monoSize = max(11.5, bodySize - 1.5)
            monoFont = .monospacedSystemFont(ofSize: monoSize, weight: .regular)
            frontmatterFont = .monospacedSystemFont(ofSize: max(11, bodySize - 2), weight: .regular)
            frontmatterKeyFont = .monospacedSystemFont(ofSize: max(11, bodySize - 2), weight: .semibold)

            let body = NSMutableParagraphStyle()
            body.lineHeightMultiple = 1.48
            body.paragraphSpacing = 5
            bodyParagraph = body

            let code = NSMutableParagraphStyle()
            code.lineHeightMultiple = 1.32
            code.headIndent = 14
            code.firstLineHeadIndent = 14
            codeParagraph = code

            let quote = NSMutableParagraphStyle()
            quote.lineHeightMultiple = 1.48
            quote.paragraphSpacing = 5
            quote.headIndent = 20
            quote.firstLineHeadIndent = 20
            quoteParagraph = quote

            let table = NSMutableParagraphStyle()
            table.lineHeightMultiple = 1.35
            tableParagraph = table

            inlineCodeBg = NSColor.quaternaryLabelColor.withAlphaComponent(0.22)
            syntaxColor = .tertiaryLabelColor
        }

        func headingFont(level: Int) -> NSFont {
            let scale: CGFloat = switch level {
            case 1: 1.85
            case 2: 1.48
            case 3: 1.24
            case 4: 1.10
            default: 1.0
            }
            return .systemFont(ofSize: bodySize * scale, weight: level <= 2 ? .bold : .semibold)
        }

        func headingParagraph(level: Int) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = 1.25
            style.paragraphSpacingBefore = level == 1 ? 18 : level == 2 ? 15 : 11
            style.paragraphSpacing = level <= 2 ? 7 : 5
            return style
        }

        func listParagraph(indent: CGFloat) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = 1.45
            style.paragraphSpacing = 3
            style.firstLineHeadIndent = indent
            style.headIndent = indent + 18
            return style
        }
    }

    static func baseAttributes(baseFontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        let palette = StylePalette(baseFontSize: baseFontSize)
        return [
            .font: palette.bodyFont,
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: palette.bodyParagraph,
        ]
    }

    static func apply(
        to storage: NSTextStorage,
        layoutManager: EditorLayoutManager,
        baseFontSize: CGFloat,
        selection: NSRange
    ) {
        let text = storage.string as NSString
        guard text.length <= maximumLength else {
            layoutManager.setHiddenSyntaxRanges([])
            layoutManager.setRichDecorations(.empty)
            return
        }

        let palette = StylePalette(baseFontSize: baseFontSize)
        let clampedLocation = min(selection.location, text.length)
        let clampedLength = min(selection.length, max(0, text.length - clampedLocation))
        let activeLineRange = text.length > 0
            ? text.lineRange(for: NSRange(location: clampedLocation, length: clampedLength))
            : NSRange(location: 0, length: 0)

        var hiddenSyntax: [NSRange] = []
        var decorations = MarkdownRichDecorations.empty

        storage.beginEditing()
        if text.length > 0 {
            let fullRange = NSRange(location: 0, length: text.length)
            storage.setAttributes([
                .font: palette.bodyFont,
                .foregroundColor: NSColor.textColor,
                .paragraphStyle: palette.bodyParagraph,
            ], range: fullRange)
        }

        let lines = splitLines(in: text)
        var lineIndex = 0

        if let frontmatterEnd = detectFrontmatterEnd(lines: lines, in: text) {
            let startLoc = lines[0].full.location
            let endLoc = NSMaxRange(lines[frontmatterEnd].content)
            decorations.frontmatter = NSRange(location: startLoc, length: max(0, endLoc - startLoc))
            for idx in 0...frontmatterEnd {
                let line = lines[idx]
                storage.addAttributes([
                    .font: palette.frontmatterFont,
                    .foregroundColor: idx == 0 || idx == frontmatterEnd ? palette.syntaxColor : NSColor.secondaryLabelColor,
                    .paragraphStyle: palette.codeParagraph,
                ], range: line.full)
                if idx > 0 && idx < frontmatterEnd {
                    styleFrontmatterKey(line.content, in: text, storage: storage, palette: palette)
                }
            }
            lineIndex = frontmatterEnd + 1
        }

        var codeFenceMarker: Character?
        var codeBlockStart: Int?

        while lineIndex < lines.count {
            let line = lines[lineIndex]
            let content = text.substring(with: line.content)
            let isActive = NSIntersectionRange(line.full, activeLineRange).length > 0
                || (clampedLocation == text.length && lineIndex == lines.count - 1 && line.content.length == line.full.length)

            if let fenceChar = codeFenceMarker {
                storage.addAttributes([
                    .font: palette.monoFont,
                    .foregroundColor: NSColor.textColor,
                    .paragraphStyle: palette.codeParagraph,
                ], range: line.full)
                if isClosingFence(content, marker: fenceChar) {
                    storage.addAttribute(.foregroundColor, value: palette.syntaxColor, range: line.content)
                    let blockStart = codeBlockStart ?? line.content.location
                    decorations.codeBlocks.append(NSRange(location: blockStart, length: NSMaxRange(line.content) - blockStart))
                    codeFenceMarker = nil
                    codeBlockStart = nil
                }
                lineIndex += 1
                continue
            }

            if let marker = openingFenceMarker(content) {
                codeFenceMarker = marker
                codeBlockStart = line.full.location
                storage.addAttributes([
                    .font: palette.monoFont,
                    .foregroundColor: palette.syntaxColor,
                    .paragraphStyle: palette.codeParagraph,
                ], range: line.full)
                lineIndex += 1
                continue
            }

            if isHorizontalRule(content) {
                decorations.horizontalRules.append(line.content)
                storage.addAttribute(.foregroundColor, value: palette.syntaxColor, range: line.content)
                if !isActive && line.content.length > 0 {
                    hiddenSyntax.append(line.content)
                }
                lineIndex += 1
                continue
            }

            if let heading = parseHeading(content) {
                let font = palette.headingFont(level: heading.level)
                let paragraph = palette.headingParagraph(level: heading.level)
                storage.addAttributes([
                    .font: font,
                    .foregroundColor: heading.level == 6 ? NSColor.secondaryLabelColor : NSColor.textColor,
                    .paragraphStyle: paragraph,
                ], range: line.full)
                let prefixRange = NSRange(location: line.content.location, length: heading.prefixLength)
                storage.addAttribute(.foregroundColor, value: palette.syntaxColor, range: prefixRange)
                if !isActive {
                    hiddenSyntax.append(prefixRange)
                }
                let bodyRange = NSRange(location: NSMaxRange(prefixRange), length: line.content.length - heading.prefixLength)
                applyInlineFormatting(
                    in: bodyRange,
                    text: text,
                    storage: storage,
                    palette: palette,
                    baseFont: font,
                    isActive: isActive,
                    hiddenSyntax: &hiddenSyntax
                )
                lineIndex += 1
                continue
            }

            if let quotePrefix = parseBlockquotePrefix(content) {
                decorations.blockquotes.append(line.full)
                storage.addAttributes([
                    .font: palette.italicFont,
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: palette.quoteParagraph,
                ], range: line.full)
                let prefixRange = NSRange(location: line.content.location, length: quotePrefix)
                storage.addAttribute(.foregroundColor, value: palette.syntaxColor, range: prefixRange)
                if !isActive {
                    hiddenSyntax.append(prefixRange)
                }
                let bodyRange = NSRange(location: NSMaxRange(prefixRange), length: line.content.length - quotePrefix)
                applyInlineFormatting(
                    in: bodyRange,
                    text: text,
                    storage: storage,
                    palette: palette,
                    baseFont: palette.italicFont,
                    isActive: isActive,
                    hiddenSyntax: &hiddenSyntax
                )
                lineIndex += 1
                continue
            }

            if isTableLine(content) {
                storage.addAttributes([
                    .font: palette.monoFont,
                    .paragraphStyle: palette.tableParagraph,
                ], range: line.full)
                styleTablePipes(in: line.content, text: text, storage: storage, palette: palette)
                lineIndex += 1
                continue
            }

            if let listItem = parseListItem(content) {
                let indentPx = CGFloat(listItem.leadingSpaces / 2) * 18
                storage.addAttribute(.paragraphStyle, value: palette.listParagraph(indent: indentPx), range: line.full)
                let markerRange = NSRange(location: line.content.location + listItem.leadingSpaces, length: listItem.markerLength)
                let markerColor: NSColor = switch listItem.taskState {
                case .checked: .controlAccentColor
                case .unchecked: .secondaryLabelColor
                case nil: .secondaryLabelColor
                }
                storage.addAttributes([
                    .font: palette.monoFont,
                    .foregroundColor: markerColor,
                ], range: markerRange)
                let bodyStart = line.content.location + listItem.bodyOffset
                let bodyRange = NSRange(location: bodyStart, length: max(0, NSMaxRange(line.content) - bodyStart))
                if listItem.taskState == .checked && bodyRange.length > 0 {
                    storage.addAttributes([
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    ], range: bodyRange)
                }
                applyInlineFormatting(
                    in: bodyRange,
                    text: text,
                    storage: storage,
                    palette: palette,
                    baseFont: palette.bodyFont,
                    isActive: isActive,
                    hiddenSyntax: &hiddenSyntax
                )
                lineIndex += 1
                continue
            }

            applyInlineFormatting(
                in: line.content,
                text: text,
                storage: storage,
                palette: palette,
                baseFont: palette.bodyFont,
                isActive: isActive,
                hiddenSyntax: &hiddenSyntax
            )
            lineIndex += 1
        }

        if let start = codeBlockStart, let last = lines.last {
            decorations.codeBlocks.append(NSRange(location: start, length: NSMaxRange(last.content) - start))
        }

        storage.endEditing()
        layoutManager.setHiddenSyntaxRanges(hiddenSyntax)
        layoutManager.setRichDecorations(decorations)
    }

    private struct LineSpan {
        let content: NSRange
        let full: NSRange
    }

    private static func splitLines(in text: NSString) -> [LineSpan] {
        var result: [LineSpan] = []
        var index = 0
        while index < text.length {
            var start = 0
            var end = 0
            var contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: index, length: 0))
            result.append(LineSpan(
                content: NSRange(location: start, length: contentsEnd - start),
                full: NSRange(location: start, length: end - start)
            ))
            if end <= index { break }
            index = end
        }
        return result
    }

    private static func detectFrontmatterEnd(lines: [LineSpan], in text: NSString) -> Int? {
        guard lines.count >= 3 else { return nil }
        guard text.substring(with: lines[0].content).trimmingCharacters(in: .whitespaces) == "---" else { return nil }
        for idx in 1..<min(lines.count, 80) {
            let trimmed = text.substring(with: lines[idx].content).trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." { return idx }
        }
        return nil
    }

    private static func styleFrontmatterKey(_ range: NSRange, in text: NSString, storage: NSTextStorage, palette: StylePalette) {
        let line = text.substring(with: range)
        guard let colon = line.firstIndex(of: ":") else { return }
        let prefix = String(line[..<colon])
        guard !prefix.trimmingCharacters(in: .whitespaces).isEmpty, !prefix.contains("  ") else { return }
        let keyLen = (prefix as NSString).length + 1
        storage.addAttributes([
            .font: palette.frontmatterKeyFont,
            .foregroundColor: NSColor.labelColor,
        ], range: NSRange(location: range.location, length: min(keyLen, range.length)))
    }

    private static func openingFenceMarker(_ line: String) -> Character? {
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        if trimmed.hasPrefix("```") { return "`" }
        if trimmed.hasPrefix("~~~") { return "~" }
        return nil
    }

    private static func isClosingFence(_ line: String, marker: Character) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= 3 && trimmed.allSatisfy { $0 == marker }
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let compact = line.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first, first == "-" || first == "*" || first == "_" else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func parseHeading(_ line: String) -> (level: Int, prefixLength: Int)? {
        var hashes = 0
        for ch in line {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        return (hashes, hashes + 1)
    }

    private static func parseBlockquotePrefix(_ line: String) -> Int? {
        var index = line.startIndex
        var count = 0
        while index < line.endIndex && line[index] == " " && count < 3 {
            index = line.index(after: index)
            count += 1
        }
        guard index < line.endIndex && line[index] == ">" else { return nil }
        index = line.index(after: index)
        if index < line.endIndex && line[index] == " " {
            index = line.index(after: index)
        }
        return (String(line[..<index]) as NSString).length
    }

    private static func isTableLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("|") && trimmed.filter({ $0 == "|" }).count >= 2
    }

    private static func styleTablePipes(in range: NSRange, text: NSString, storage: NSTextStorage, palette: StylePalette) {
        for idx in range.location..<NSMaxRange(range) where text.character(at: idx) == 0x7C {
            storage.addAttribute(.foregroundColor, value: palette.syntaxColor, range: NSRange(location: idx, length: 1))
        }
    }

    private enum TaskState {
        case unchecked, checked
    }

    private struct ListItem {
        let leadingSpaces: Int
        let markerLength: Int
        let bodyOffset: Int
        let taskState: TaskState?
    }

    private static func parseListItem(_ line: String) -> ListItem? {
        let leading = line.prefix { $0 == " " }.count
        let rest = line.dropFirst(leading)
        if let first = rest.first, first == "-" || first == "*" || first == "+" {
            let afterBullet = rest.dropFirst()
            guard afterBullet.first == " " else { return nil }
            let afterSpace = afterBullet.dropFirst()
            if afterSpace.hasPrefix("[ ] ") {
                return ListItem(leadingSpaces: leading, markerLength: 5, bodyOffset: leading + 6, taskState: .unchecked)
            }
            if afterSpace.hasPrefix("[x] ") || afterSpace.hasPrefix("[X] ") {
                return ListItem(leadingSpaces: leading, markerLength: 5, bodyOffset: leading + 6, taskState: .checked)
            }
            return ListItem(leadingSpaces: leading, markerLength: 1, bodyOffset: leading + 2, taskState: nil)
        }
        let digits = rest.prefix { $0.isNumber }
        if !digits.isEmpty {
            let afterDigits = rest.dropFirst(digits.count)
            if afterDigits.hasPrefix(". ") {
                let markerLen = digits.count + 1
                return ListItem(leadingSpaces: leading, markerLength: markerLen, bodyOffset: leading + markerLen + 1, taskState: nil)
            }
        }
        return nil
    }

    private static func applyInlineFormatting(
        in range: NSRange,
        text: NSString,
        storage: NSTextStorage,
        palette: StylePalette,
        baseFont: NSFont,
        isActive: Bool,
        hiddenSyntax: inout [NSRange]
    ) {
        guard range.length > 0 else { return }
        let end = NSMaxRange(range)
        var cursor = range.location

        while cursor < end {
            let ch = text.character(at: cursor)

            if ch == 0x60 {
                if let close = findNext(character: 0x60, from: cursor + 1, end: end, in: text), close > cursor + 1 {
                    let openRange = NSRange(location: cursor, length: 1)
                    let innerRange = NSRange(location: cursor + 1, length: close - cursor - 1)
                    let closeRange = NSRange(location: close, length: 1)
                    storage.addAttributes([
                        .font: palette.monoFont,
                        .backgroundColor: palette.inlineCodeBg,
                    ], range: innerRange)
                    markSyntax(openRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                    markSyntax(closeRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                    cursor = close + 1
                    continue
                }
            }

            if ch == 0x5B || ((ch == 0x21 || ch == 0x2B) && cursor + 1 < end && text.character(at: cursor + 1) == 0x5B) {
                if let nextCursor = styleLink(
                    at: cursor,
                    end: end,
                    isMedia: ch == 0x21 || ch == 0x2B,
                    text: text,
                    storage: storage,
                    palette: palette,
                    isActive: isActive,
                    hiddenSyntax: &hiddenSyntax
                ) {
                    cursor = nextCursor
                    continue
                }
            }

            if ch == 0x2A || ch == 0x5F {
                if cursor + 2 < end, text.character(at: cursor + 1) == ch, text.character(at: cursor + 2) == ch,
                   let close = findRepeated(character: ch, count: 3, from: cursor + 3, end: end, in: text), close > cursor + 3 {
                    let openRange = NSRange(location: cursor, length: 3)
                    let innerRange = NSRange(location: cursor + 3, length: close - cursor - 3)
                    let closeRange = NSRange(location: close, length: 3)
                    let font = NSFontManager.shared.convert(baseFont, toHaveTrait: [.boldFontMask, .italicFontMask])
                    storage.addAttribute(.font, value: font, range: innerRange)
                    markSyntax(openRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                    markSyntax(closeRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                    cursor = close + 3
                    continue
                }

                if cursor + 1 < end, text.character(at: cursor + 1) == ch,
                   let close = findRepeated(character: ch, count: 2, from: cursor + 2, end: end, in: text), close > cursor + 2 {
                    let openRange = NSRange(location: cursor, length: 2)
                    let innerRange = NSRange(location: cursor + 2, length: close - cursor - 2)
                    let closeRange = NSRange(location: close, length: 2)
                    let font = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
                    storage.addAttribute(.font, value: font, range: innerRange)
                    markSyntax(openRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                    markSyntax(closeRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                    cursor = close + 2
                    continue
                }

                if ch == 0x2A, cursor + 1 < end, text.character(at: cursor + 1) != 0x20,
                   let close = findSingleDelimiter(character: ch, from: cursor + 1, end: end, in: text), close > cursor + 1 {
                    let openRange = NSRange(location: cursor, length: 1)
                    let innerRange = NSRange(location: cursor + 1, length: close - cursor - 1)
                    let closeRange = NSRange(location: close, length: 1)
                    let font = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
                    storage.addAttribute(.font, value: font, range: innerRange)
                    markSyntax(openRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                    markSyntax(closeRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                    cursor = close + 1
                    continue
                }
            }

            if ch == 0x7E, cursor + 1 < end, text.character(at: cursor + 1) == 0x7E,
               let close = findRepeated(character: 0x7E, count: 2, from: cursor + 2, end: end, in: text), close > cursor + 2 {
                let openRange = NSRange(location: cursor, length: 2)
                let innerRange = NSRange(location: cursor + 2, length: close - cursor - 2)
                let closeRange = NSRange(location: close, length: 2)
                storage.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ], range: innerRange)
                markSyntax(openRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                markSyntax(closeRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
                cursor = close + 2
                continue
            }

            cursor += 1
        }
    }

    private static func styleLink(
        at cursor: Int,
        end: Int,
        isMedia: Bool,
        text: NSString,
        storage: NSTextStorage,
        palette: StylePalette,
        isActive: Bool,
        hiddenSyntax: inout [NSRange]
    ) -> Int? {
        let bracketStart = isMedia ? cursor + 1 : cursor
        guard let closeBracket = findNext(character: 0x5D, from: bracketStart + 1, end: end, in: text),
              closeBracket + 1 < end,
              text.character(at: closeBracket + 1) == 0x28,
              let closeParen = findNext(character: 0x29, from: closeBracket + 2, end: end, in: text)
        else { return nil }
        let prefixRange = NSRange(location: cursor, length: bracketStart - cursor + 1)
        let labelRange = NSRange(location: bracketStart + 1, length: closeBracket - bracketStart - 1)
        let suffixRange = NSRange(location: closeBracket, length: closeParen - closeBracket + 1)
        if labelRange.length > 0 {
            storage.addAttributes([
                .foregroundColor: isMedia ? NSColor.systemPurple : NSColor.linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ], range: labelRange)
        }
        markSyntax(prefixRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
        markSyntax(suffixRange, storage: storage, palette: palette, isActive: isActive, hidden: &hiddenSyntax)
        return closeParen + 1
    }

    private static func markSyntax(
        _ range: NSRange,
        storage: NSTextStorage,
        palette: StylePalette,
        isActive: Bool,
        hidden: inout [NSRange]
    ) {
        storage.addAttribute(.foregroundColor, value: palette.syntaxColor, range: range)
        if !isActive {
            hidden.append(range)
        }
    }

    private static func findNext(character: unichar, from start: Int, end: Int, in text: NSString) -> Int? {
        var idx = start
        while idx < end {
            if text.character(at: idx) == 0x5C {
                idx += 2
                continue
            }
            if text.character(at: idx) == character { return idx }
            idx += 1
        }
        return nil
    }

    private static func findRepeated(character: unichar, count: Int, from start: Int, end: Int, in text: NSString) -> Int? {
        var idx = start
        while idx + count <= end {
            if text.character(at: idx) == 0x5C {
                idx += 2
                continue
            }
            var matched = true
            for offset in 0..<count where text.character(at: idx + offset) != character {
                matched = false
                break
            }
            if matched { return idx }
            idx += 1
        }
        return nil
    }

    private static func findSingleDelimiter(character: unichar, from start: Int, end: Int, in text: NSString) -> Int? {
        var idx = start
        while idx < end {
            if text.character(at: idx) == 0x5C {
                idx += 2
                continue
            }
            if text.character(at: idx) != character {
                idx += 1
                continue
            }
            let prevIsSpace = idx > start && text.character(at: idx - 1) == 0x20
            let nextIsSame = idx + 1 < end && text.character(at: idx + 1) == character
            if !prevIsSpace && !nextIsSame { return idx }
            idx += 1
        }
        return nil
    }
}
