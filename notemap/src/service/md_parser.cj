package notemap

import std.collection.*

/**
 * 业务逻辑层：自研 Markdown 词法/语法解析器与 HTML 渲染器。
 * 流水线：Markdown 文本 -> BlockNode/InlineNode (仓颉 ADT) -> HTML / 思维导图节点树。
 */
public class MdParser {
    public init() {}

    /** 第一阶段：将 Markdown 源码解析为仓颉 ADT 抽象语法树 */
    public func parse(md: String): ArrayList<BlockNode> {
        let blocks = ArrayList<BlockNode>()
        let lines = md.split("\n")

        var inCode = false
        var codeLang = ""
        var codeStartLine: Int64 = 1
        var codeBuf = StringBuilder()

        var pendingUl: Option<ArrayList<ListItemNode>> = None
        var pendingOl: Option<ArrayList<ListItemNode>> = None

        var lineNo: Int64 = 1
        for (raw in lines) {
            let line = stripCR(raw)
            let trimmed = trimLeftSpace(line)

            // 1. 围栏代码块
            if (strStartsWith(trimmed, "```")) {
                flushLists(blocks, pendingUl, pendingOl)
                pendingUl = None
                pendingOl = None
                if (inCode) {
                    blocks.add(BlockNode.CodeBlock(codeLang, codeBuf.toString(), codeStartLine))
                    inCode = false
                    codeLang = ""
                    codeBuf = StringBuilder()
                } else {
                    inCode = true
                    codeStartLine = lineNo
                    codeLang = trimmed[3..].trimAscii()
                }
                lineNo += 1
                continue
            }
            if (inCode) {
                codeBuf.append(line)
                codeBuf.append("\n")
                lineNo += 1
                continue
            }

            // 2. 空行：结束当前列表
            if (trimmed.size == 0) {
                flushLists(blocks, pendingUl, pendingOl)
                pendingUl = None
                pendingOl = None
                lineNo += 1
                continue
            }

            // 3. 标题 H1..H6
            let hl = detectHeadingLevel(trimmed)
            if (hl > 0) {
                flushLists(blocks, pendingUl, pendingOl)
                pendingUl = None
                pendingOl = None
                let content = trimLeftSpace(trimmed[(hl + 1)..])
                blocks.add(BlockNode.Heading(hl, parseInline(content), lineNo))
                lineNo += 1
                continue
            }

            // 4. 分隔线
            if (trimmed == "---" || trimmed == "***" || trimmed == "___") {
                flushLists(blocks, pendingUl, pendingOl)
                pendingUl = None
                pendingOl = None
                blocks.add(BlockNode.HorizontalRule(lineNo))
                lineNo += 1
                continue
            }

            // 5. 引用块
            if (strStartsWith(trimmed, ">")) {
                flushLists(blocks, pendingUl, pendingOl)
                pendingUl = None
                pendingOl = None
                var q = trimmed[1..]
                if (strStartsWith(q, " ")) {
                    q = q[1..]
                }
                blocks.add(BlockNode.Quote(parseInline(q), lineNo))
                lineNo += 1
                continue
            }

            // 6. 无序列表
            let indentCols = countIndentCols(line)
            if (strStartsWith(trimmed, "- ") || strStartsWith(trimmed, "* ") || strStartsWith(trimmed, "+ ")) {
                match (pendingOl) {
                    case Some(ol) =>
                        blocks.add(BlockNode.OrderedList(ol))
                        pendingOl = None
                    case None => ()
                }
                let listItems = match (pendingUl) {
                    case Some(ul) => ul
                    case None =>
                        let ul = ArrayList<ListItemNode>()
                        pendingUl = Some(ul)
                        ul
                }
                listItems.add(ListItemNode(indentCols / 2, lineNo, parseInline(trimmed[2..])))
                lineNo += 1
                continue
            }

            // 7. 有序列表
            let olLen = detectOrderedPrefixLen(trimmed)
            if (olLen > 0) {
                match (pendingUl) {
                    case Some(ul) =>
                        blocks.add(BlockNode.UnorderedList(ul))
                        pendingUl = None
                    case None => ()
                }
                let listItems = match (pendingOl) {
                    case Some(ol) => ol
                    case None =>
                        let ol = ArrayList<ListItemNode>()
                        pendingOl = Some(ol)
                        ol
                }
                listItems.add(ListItemNode(indentCols / 2, lineNo, parseInline(trimmed[olLen..])))
                lineNo += 1
                continue
            }

            // 8. 普通段落
            flushLists(blocks, pendingUl, pendingOl)
            pendingUl = None
            pendingOl = None
            blocks.add(BlockNode.Paragraph(parseInline(trimmed), lineNo))
            lineNo += 1
        }

        if (inCode) {
            blocks.add(BlockNode.CodeBlock(codeLang, codeBuf.toString(), codeStartLine))
        }
        flushLists(blocks, pendingUl, pendingOl)
        return blocks
    }

    /** 行内语法递归词法/语法分析：支持反斜杠转义、行内代码、加粗、斜体、删除线与链接 */
    public func parseInline(s: String): ArrayList<InlineNode> {
        let out = ArrayList<InlineNode>()
        let runes = s.toRuneArray()
        let n = runes.size
        var i: Int64 = 0
        var plainBuf = StringBuilder()

        while (i < n) {
            let c = runes[i]

            // 反斜杠转义
            if (c == r'\\' && i + 1 < n) {
                plainBuf.append(runes[i + 1])
                i += 2
                continue
            }

            // 行内代码 `code`
            if (c == r'`') {
                let endIdx = findRuneFrom(runes, r'`', i + 1)
                if (endIdx > i) {
                    flushPlain(out, plainBuf)
                    plainBuf = StringBuilder()
                    out.add(InlineNode.InlineCode(sliceRunes(runes, i + 1, endIdx)))
                    i = endIdx + 1
                    continue
                }
            }

            // 加粗 **text**
            if (c == r'*' && i + 1 < n && runes[i + 1] == r'*') {
                let endIdx = findDoubleRuneFrom(runes, r'*', i + 2)
                if (endIdx > i + 2) {
                    flushPlain(out, plainBuf)
                    plainBuf = StringBuilder()
                    let inner = sliceRunes(runes, i + 2, endIdx)
                    out.add(InlineNode.Bold(parseInline(inner)))
                    i = endIdx + 2
                    continue
                }
            }

            // 删除线 ~~text~~
            if (c == r'~' && i + 1 < n && runes[i + 1] == r'~') {
                let endIdx = findDoubleRuneFrom(runes, r'~', i + 2)
                if (endIdx > i + 2) {
                    flushPlain(out, plainBuf)
                    plainBuf = StringBuilder()
                    let inner = sliceRunes(runes, i + 2, endIdx)
                    out.add(InlineNode.Strike(parseInline(inner)))
                    i = endIdx + 2
                    continue
                }
            }

            // 斜体 *text*
            if (c == r'*') {
                let endIdx = findRuneFrom(runes, r'*', i + 1)
                if (endIdx > i + 1) {
                    flushPlain(out, plainBuf)
                    plainBuf = StringBuilder()
                    let inner = sliceRunes(runes, i + 1, endIdx)
                    out.add(InlineNode.Italic(parseInline(inner)))
                    i = endIdx + 1
                    continue
                }
            }

            // 链接 [label](url)
            if (c == r'[') {
                let closeBracket = findRuneFrom(runes, r']', i + 1)
                if (closeBracket > i + 1 && closeBracket + 1 < n && runes[closeBracket + 1] == r'(') {
                    let closeParen = findRuneFrom(runes, r')', closeBracket + 2)
                    if (closeParen > closeBracket + 2) {
                        flushPlain(out, plainBuf)
                        plainBuf = StringBuilder()
                        let label = sliceRunes(runes, i + 1, closeBracket)
                        let url = sliceRunes(runes, closeBracket + 2, closeParen)
                        out.add(InlineNode.Link(label, url))
                        i = closeParen + 1
                        continue
                    }
                }
            }

            plainBuf.append(c)
            i += 1
        }
        flushPlain(out, plainBuf)
        return out
    }

    /** 第二阶段（后端 A）：通过模式匹配将 AST 渲染为安全 HTML */
    public func renderHtml(ast: ArrayList<BlockNode>): String {
        let sb = StringBuilder()
        for (block in ast) {
            match (block) {
                case BlockNode.Heading(level, inlines, lineNo) =>
                    let lv = level.toString()
                    sb.append("<h" + lv + " data-line=\"" + lineNo.toString() + "\">")
                    renderInlines(sb, inlines)
                    sb.append("</h" + lv + ">\n")
                case BlockNode.Paragraph(inlines, lineNo) =>
                    sb.append("<p data-line=\"" + lineNo.toString() + "\">")
                    renderInlines(sb, inlines)
                    sb.append("</p>\n")
                case BlockNode.UnorderedList(items) =>
                    sb.append("<ul>\n")
                    for (it in items) {
                        let pad = it.indent * 18
                        sb.append("<li data-line=\"" + it.lineNo.toString() + "\" style=\"margin-left:" + pad.toString() + "px\">")
                        renderInlines(sb, it.children)
                        sb.append("</li>\n")
                    }
                    sb.append("</ul>\n")
                case BlockNode.OrderedList(items) =>
                    sb.append("<ol>\n")
                    for (it in items) {
                        let pad = it.indent * 18
                        sb.append("<li data-line=\"" + it.lineNo.toString() + "\" style=\"margin-left:" + pad.toString() + "px\">")
                        renderInlines(sb, it.children)
                        sb.append("</li>\n")
                    }
                    sb.append("</ol>\n")
                case BlockNode.Quote(inlines, lineNo) =>
                    sb.append("<blockquote data-line=\"" + lineNo.toString() + "\">")
                    renderInlines(sb, inlines)
                    sb.append("</blockquote>\n")
                case BlockNode.CodeBlock(lang, code, lineNo) =>
                    if (lang.size > 0) {
                        sb.append("<pre data-line=\"" + lineNo.toString() + "\" data-lang=\"" + htmlEscape(lang) + "\"><code>")
                    } else {
                        sb.append("<pre data-line=\"" + lineNo.toString() + "\"><code>")
                    }
                    sb.append(htmlEscape(code))
                    sb.append("</code></pre>\n")
                case BlockNode.HorizontalRule(lineNo) =>
                    sb.append("<hr data-line=\"" + lineNo.toString() + "\"/>\n")
            }
        }
        return sb.toString()
    }

    /** 便捷方法：直接将 Markdown 渲染为 HTML */
    public func toHtml(md: String): String {
        return renderHtml(parse(md))
    }

    /** 从行内 AST 提取纯文本（供思维导图与全文检索使用） */
    public static func inlineToPlain(inlines: ArrayList<InlineNode>): String {
        let sb = StringBuilder()
        appendPlainInlines(sb, inlines)
        return sb.toString()
    }
}

private func flushLists(
    blocks: ArrayList<BlockNode>,
    pendingUl: Option<ArrayList<ListItemNode>>,
    pendingOl: Option<ArrayList<ListItemNode>>
): Unit {
    match (pendingUl) {
        case Some(ul) => blocks.add(BlockNode.UnorderedList(ul))
        case None => ()
    }
    match (pendingOl) {
        case Some(ol) => blocks.add(BlockNode.OrderedList(ol))
        case None => ()
    }
}

private func flushPlain(out: ArrayList<InlineNode>, buf: StringBuilder): Unit {
    let s = buf.toString()
    if (s.size > 0) {
        out.add(InlineNode.PlainText(s))
    }
}

private func renderInlines(sb: StringBuilder, inlines: ArrayList<InlineNode>): Unit {
    for (node in inlines) {
        match (node) {
            case InlineNode.PlainText(t) =>
                sb.append(htmlEscape(t))
            case InlineNode.Bold(children) =>
                sb.append("<strong>")
                renderInlines(sb, children)
                sb.append("</strong>")
            case InlineNode.Italic(children) =>
                sb.append("<em>")
                renderInlines(sb, children)
                sb.append("</em>")
            case InlineNode.Strike(children) =>
                sb.append("<del>")
                renderInlines(sb, children)
                sb.append("</del>")
            case InlineNode.InlineCode(code) =>
                sb.append("<code>")
                sb.append(htmlEscape(code))
                sb.append("</code>")
            case InlineNode.Link(label, url) =>
                let safeUrl = sanitizeUrl(url)
                sb.append("<a href=\"" + htmlEscape(safeUrl) + "\" target=\"_blank\" rel=\"noopener noreferrer\">")
                sb.append(htmlEscape(label))
                sb.append("</a>")
        }
    }
}

private func appendPlainInlines(sb: StringBuilder, inlines: ArrayList<InlineNode>): Unit {
    for (node in inlines) {
        match (node) {
            case InlineNode.PlainText(t) => sb.append(t)
            case InlineNode.Bold(children) => appendPlainInlines(sb, children)
            case InlineNode.Italic(children) => appendPlainInlines(sb, children)
            case InlineNode.Strike(children) => appendPlainInlines(sb, children)
            case InlineNode.InlineCode(c) => sb.append(c)
            case InlineNode.Link(label, _) => sb.append(label)
        }
    }
}

private func sanitizeUrl(url: String): String {
    let lower = url.trimAscii().toAsciiLower()
    if (strStartsWith(lower, "javascript:") || strStartsWith(lower, "data:") || strStartsWith(lower, "vbscript:")) {
        return "#"
    }
    return url.trimAscii()
}

private func detectHeadingLevel(s: String): Int64 {
    let bytes = s.toArray()
    var i: Int64 = 0
    while (i < 6 && i < bytes.size && bytes[i] == 35) { // '#'
        i += 1
    }
    if (i > 0 && i < bytes.size && bytes[i] == 32) { // ' '
        return i
    }
    return 0
}

private func detectOrderedPrefixLen(s: String): Int64 {
    let bytes = s.toArray()
    var i: Int64 = 0
    while (i < bytes.size && bytes[i] >= 48 && bytes[i] <= 57) {
        i += 1
    }
    if (i == 0 || i + 1 >= bytes.size) {
        return 0
    }
    if (bytes[i] == 46 && bytes[i + 1] == 32) { // ". "
        return i + 2
    }
    return 0
}

private func countIndentCols(line: String): Int64 {
    let bytes = line.toArray()
    var cols: Int64 = 0
    for (b in bytes) {
        if (b == 32) {
            cols += 1
        } else if (b == 9) {
            cols += 2
        } else {
            break
        }
    }
    return cols
}

private func findRuneFrom(runes: Array<Rune>, target: Rune, start: Int64): Int64 {
    var i = start
    while (i < runes.size) {
        if (runes[i] == r'\\') {
            i += 2
            continue
        }
        if (runes[i] == target) {
            return i
        }
        i += 1
    }
    return -1
}

private func findDoubleRuneFrom(runes: Array<Rune>, target: Rune, start: Int64): Int64 {
    var i = start
    while (i + 1 < runes.size) {
        if (runes[i] == r'\\') {
            i += 2
            continue
        }
        if (runes[i] == target && runes[i + 1] == target) {
            return i
        }
        i += 1
    }
    return -1
}

private func sliceRunes(runes: Array<Rune>, start: Int64, endExclusive: Int64): String {
    let sb = StringBuilder()
    for (i in start..endExclusive) {
        sb.append(runes[i])
    }
    return sb.toString()
}
