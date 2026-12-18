package notemap

import std.collection.*

/**
 * 业务逻辑层：思维导图转换引擎与自动树形布局算法。
 * 1. 基于 AST (BlockNode) 一键转换为层级导图树（一树两用）；
 * 2. 横向树形自动布局：x 由深度决定，y 自底向上均分叶子节点，父节点居中对齐，确保零重叠；
 * 3. 支持节点新增、编辑、删除与拖拽重挂（Reparent），并同步回写标准 Markdown 源码。
 */

private class RawOutlineItem {
    public var level: Int64
    public var text: String
    public var lineNo: Int64
    public var kind: String // "heading" | "list"

    public init(level: Int64, text: String, lineNo: Int64, kind: String) {
        this.level = level
        this.text = text
        this.lineNo = lineNo
        this.kind = kind
    }
}

public class MindConverter {
    public init() {}

    /** 第二阶段（后端 B）：直接从 Markdown AST 提取大纲并计算导图布局坐标（无结构标记时自动启用 TF-IDF 纯文本文章结构分析） */
    public func fromAstWithMeta(ast: ArrayList<BlockNode>, fallbackTitle!: String = ""): (ArrayList<MindNode>, Bool) {
        let items = ArrayList<RawOutlineItem>()
        var proseCount: Int64 = 0

        for (block in ast) {
            match (block) {
                case BlockNode.Heading(level, inlines, lineNo) =>
                    let txt = MdParser.inlineToPlain(inlines).trimAscii()
                    if (txt.size > 0) {
                        items.add(RawOutlineItem(level, txt, lineNo, "heading"))
                    }
                case BlockNode.UnorderedList(listItems) =>
                    for (it in listItems) {
                        let txt = MdParser.inlineToPlain(it.children).trimAscii()
                        if (txt.size > 0) {
                            items.add(RawOutlineItem(100 + it.indent, txt, it.lineNo, "list"))
                        }
                    }
                case BlockNode.OrderedList(listItems) =>
                    for (it in listItems) {
                        let txt = MdParser.inlineToPlain(it.children).trimAscii()
                        if (txt.size > 0) {
                            items.add(RawOutlineItem(100 + it.indent, txt, it.lineNo, "list"))
                        }
                    }
                case BlockNode.Paragraph(inlines, _) =>
                    if (MdParser.inlineToPlain(inlines).trimAscii().size > 0) {
                        proseCount += 1
                    }
                case BlockNode.Quote(inlines, _) =>
                    if (MdParser.inlineToPlain(inlines).trimAscii().size > 0) {
                        proseCount += 1
                    }
                case _ => ()
            }
        }

        // 若粘贴的是纯文本文章（无标题/列表，或仅有 1 个默认标题且下方有多个正文段落），自动启用 TF-IDF 语义聚段与核心句提取
        if ((items.size == 0 && proseCount > 0) || (items.size == 1 && proseCount >= 2)) {
            let smartItems = extractSmartProseOutline(ast, fallbackTitle)
            if (smartItems.size > items.size) {
                return (layoutOutline(smartItems), true)
            }
        }

        return (layoutOutline(items), false)
    }

    public func fromAst(ast: ArrayList<BlockNode>, fallbackTitle!: String = ""): ArrayList<MindNode> {
        let (nodes, _) = fromAstWithMeta(ast, fallbackTitle: fallbackTitle)
        return nodes
    }

    /** 便捷方法：直接从 Markdown 源码生成布局完成的导图节点列表 */
    public func fromMarkdown(md: String, fallbackTitle!: String = ""): ArrayList<MindNode> {
        return fromAst(MdParser().parse(md), fallbackTitle: fallbackTitle)
    }

    /** 将思维导图节点树一键固化为规范结构化 Markdown 大纲（用于将 TF-IDF 自动分析结果转存为可精修的 Markdown 文档） */
    public func nodesToMarkdown(nodes: ArrayList<MindNode>): String {
        let sb = StringBuilder()
        for (i in 0..nodes.size) {
            let n = nodes[i]
            if (i > 0 && n.depth <= 1) {
                sb.append("\n")
            }
            if (n.depth == 0) {
                sb.append("# " + n.text + "\n")
            } else if (n.depth == 1) {
                sb.append("## " + n.text + "\n")
            } else if (n.depth == 2 && n.kind == "heading") {
                sb.append("### " + n.text + "\n")
            } else {
                let indent = if (n.depth >= 2) { (n.depth - 2) * 2 } else { 0 }
                sb.append(repeatSpaces(indent) + "- " + n.text + "\n")
            }
        }
        return sb.toString()
    }

    /**
     * 双向同步：在思维导图上执行结构化编辑动作（ADT MindAction），
     * 并精确更新对应的 Markdown 文档源码（保留文档中的普通段落、引用与代码块）。
     */
    public func applyActionToMarkdown(md: String, action: MindAction): String {
        let nodes = fromMarkdown(md)
        let rawLines = md.split("\n")
        let lines = ArrayList<String>()
        for (l in rawLines) {
            lines.add(stripCR(l))
        }

        match (action) {
            case MindAction.RenameNode(nodeId, newText) =>
                let clean = newText.trimAscii()
                if (clean.size == 0) {
                    return md
                }
                let idx = findNodeIndex(nodes, nodeId)
                if (idx < 0) {
                    return md
                }
                let target = nodes[idx]
                let lineIdx = target.lineNo - 1
                if (lineIdx >= 0 && lineIdx < lines.size) {
                    lines[lineIdx] = replaceLineTextPreservePrefix(lines[lineIdx], clean)
                }
                return joinLines(lines)

            case MindAction.AddChild(parentId, text) =>
                let clean = if (text.trimAscii().size == 0) { "新分支节点" } else { text.trimAscii() }
                if (nodes.size == 0 || parentId.size == 0) {
                    lines.add("# " + clean)
                    return joinLines(lines)
                }
                let pIdx = findNodeIndex(nodes, parentId)
                if (pIdx < 0) {
                    return md
                }
                let parent = nodes[pIdx]
                let insertLine = findSubtreeEndLine(nodes, pIdx, lines.size)
                let newMdLine = formatChildMarkdownLine(parent, clean)
                insertLineAt(lines, insertLine, newMdLine)
                return joinLines(lines)

            case MindAction.AddSibling(targetId, text) =>
                let clean = if (text.trimAscii().size == 0) { "新同级节点" } else { text.trimAscii() }
                let tIdx = findNodeIndex(nodes, targetId)
                if (tIdx < 0) {
                    return md
                }
                let target = nodes[tIdx]
                let insertLine = findSubtreeEndLine(nodes, tIdx, lines.size)
                let newMdLine = formatSameLevelMarkdownLine(target, clean)
                insertLineAt(lines, insertLine, newMdLine)
                return joinLines(lines)

            case MindAction.AddRoot(text) =>
                let clean = if (text.trimAscii().size == 0) { "新主题" } else { text.trimAscii() }
                if (lines.size > 0 && lines[lines.size - 1].trimAscii().size > 0) {
                    lines.add("")
                }
                lines.add("# " + clean)
                return joinLines(lines)

            case MindAction.MoveUp(nodeId) =>
                let idx = findNodeIndex(nodes, nodeId)
                if (idx < 0) { return md }
                let prevSibIdx = findAdjacentSiblingIndex(nodes, idx, -1)
                if (prevSibIdx < 0) { return md }
                return swapSubtreeLineBlocks(lines, nodes, prevSibIdx, idx)

            case MindAction.MoveDown(nodeId) =>
                let idx = findNodeIndex(nodes, nodeId)
                if (idx < 0) { return md }
                let nextSibIdx = findAdjacentSiblingIndex(nodes, idx, 1)
                if (nextSibIdx < 0) { return md }
                return swapSubtreeLineBlocks(lines, nodes, idx, nextSibIdx)

            case MindAction.PromoteNode(nodeId) =>
                let idx = findNodeIndex(nodes, nodeId)
                if (idx < 0 || nodes[idx].parentId.size == 0) { return md }
                let pIdx = findNodeIndex(nodes, nodes[idx].parentId)
                if (pIdx < 0) { return md }
                // 提升一层：将节点及其子树移到父节点子树之后，并采用父节点的层级
                let subStart = nodes[idx].lineNo - 1
                let subEnd = findSubtreeEndLine(nodes, idx, lines.size)
                if (subStart < 0 || subEnd <= subStart || subEnd > lines.size) { return md }
                let baseTargetLevel = nodes[pIdx].level
                let rootNode = nodes[idx]
                let movedLines = ArrayList<String>()
                for (k in idx..nodes.size) {
                    if (k > idx && nodes[k].depth <= rootNode.depth) { break }
                    let relDepth = nodes[k].depth - rootNode.depth
                    movedLines.add(formatLevelLine(baseTargetLevel, relDepth, nodes[k].text))
                }
                let parentEnd = findSubtreeEndLine(nodes, pIdx, lines.size)
                let removedCount = subEnd - subStart
                let insertPos = if (parentEnd > subStart) { parentEnd - removedCount } else { parentEnd }
                return spliceMovedLines(lines, subStart, subEnd, insertPos, movedLines)

            case MindAction.DemoteNode(nodeId) =>
                let idx = findNodeIndex(nodes, nodeId)
                if (idx < 0) { return md }
                let prevSibIdx = findAdjacentSiblingIndex(nodes, idx, -1)
                if (prevSibIdx < 0) { return md }
                // 降级一层：挂为上一个同级兄弟节点的子节点
                return applyActionToMarkdown(md, MindAction.ReparentNode(nodeId, nodes[prevSibIdx].id))

            case MindAction.DeleteNode(nodeId) =>
                let idx = findNodeIndex(nodes, nodeId)
                if (idx < 0) {
                    return md
                }
                let startLine = nodes[idx].lineNo - 1
                let endLineExclusive = findSubtreeEndLine(nodes, idx, lines.size)
                if (startLine >= 0 && startLine < endLineExclusive && endLineExclusive <= lines.size) {
                    let nextLines = ArrayList<String>()
                    for (i in 0..lines.size) {
                        if (i < startLine || i >= endLineExclusive) {
                            nextLines.add(lines[i])
                        }
                    }
                    return joinLines(nextLines)
                }
                return md

            case MindAction.ReparentNode(nodeId, newParentId) =>
                if (nodeId == newParentId) {
                    return md
                }
                let nIdx = findNodeIndex(nodes, nodeId)
                let pIdx = findNodeIndex(nodes, newParentId)
                if (nIdx < 0 || pIdx < 0) {
                    return md
                }
                // 防止把父节点拖入自己的后代形成环
                if (isDescendant(nodes, pIdx, nIdx)) {
                    return md
                }
                let subStart = nodes[nIdx].lineNo - 1
                let subEnd = findSubtreeEndLine(nodes, nIdx, lines.size)
                if (subStart < 0 || subEnd <= subStart || subEnd > lines.size) {
                    return md
                }

                // 收集被移动子树的原始节点并按新父节点层级重算 Markdown 前缀
                let movedLines = ArrayList<String>()
                let rootNode = nodes[nIdx]
                let newParent = nodes[pIdx]
                let baseTargetLevel = nextChildLevel(newParent)
                for (k in nIdx..nodes.size) {
                    if (k > nIdx && nodes[k].depth <= rootNode.depth) {
                        break
                    }
                    let relDepth = nodes[k].depth - rootNode.depth
                    movedLines.add(formatLevelLine(baseTargetLevel, relDepth, nodes[k].text))
                }

                // 构造去除旧子树后的文档，并找到新父节点子树末尾插入点
                let oldInsertIdx = findSubtreeEndLine(nodes, pIdx, lines.size)
                let removedCount = subEnd - subStart
                let adjustedInsert = if (oldInsertIdx > subStart) { oldInsertIdx - removedCount } else { oldInsertIdx }

                let remaining = ArrayList<String>()
                for (i in 0..lines.size) {
                    if (i < subStart || i >= subEnd) {
                        remaining.add(lines[i])
                    }
                }
                let out = ArrayList<String>()
                let clamped = if (adjustedInsert < 0) { 0 } else if (adjustedInsert > remaining.size) { remaining.size } else { adjustedInsert }
                for (i in 0..clamped) {
                    out.add(remaining[i])
                }
                for (ml in movedLines) {
                    out.add(ml)
                }
                for (i in clamped..remaining.size) {
                    out.add(remaining[i])
                }
                return joinLines(out)
        }
    }
}

private func layoutOutline(items: ArrayList<RawOutlineItem>): ArrayList<MindNode> {
    let n = items.size
    if (n == 0) {
        return ArrayList<MindNode>()
    }
    let ids = Array<String>(n, repeat: "")
    let parents = Array<String>(n, repeat: "")
    let depths = Array<Int64>(n, repeat: 0)

    // 单调栈构造父子层级树
    let stackLevel = Array<Int64>(n + 1, repeat: 0)
    let stackId = Array<String>(n + 1, repeat: "")
    var sp: Int64 = 0

    for (idx in 0..n) {
        let it = items[idx]
        while (sp > 0 && stackLevel[sp - 1] >= it.level) {
            sp -= 1
        }
        var parentId = ""
        var depth: Int64 = 0
        if (sp > 0) {
            parentId = stackId[sp - 1]
            depth = sp
        }
        let id = "m" + idx.toString()
        ids[idx] = id
        parents[idx] = parentId
        depths[idx] = depth
        stackLevel[sp] = it.level
        stackId[sp] = id
        sp += 1
    }

    // 构造子节点邻接表
    let children = ArrayList<ArrayList<Int64>>()
    let roots = ArrayList<Int64>()
    let idToIdx = HashMap<String, Int64>()
    for (i in 0..n) {
        children.add(ArrayList<Int64>())
        idToIdx[ids[i]] = i
    }
    for (i in 0..n) {
        if (parents[i].size == 0) {
            roots.add(i)
        } else {
            match (idToIdx.get(parents[i])) {
                case Some(pIdx) => children[pIdx].add(i)
                case None => roots.add(i)
            }
        }
    }

    // 横向树形自动布局
    let layout = HorizontalTreeLayout(children)
    let ys = layout.compute(roots)

    let out = ArrayList<MindNode>()
    for (i in 0..n) {
        let it = items[i]
        let x = 36.0 + Float64(depths[i]) * 236.0
        out.add(MindNode(
            ids[i],
            it.text,
            parents[i],
            depths[i],
            it.lineNo,
            it.kind,
            it.level,
            x,
            ys[i],
            children[i].size
        ))
    }
    return out
}

private class HorizontalTreeLayout {
    let children: ArrayList<ArrayList<Int64>>
    let ys: ArrayList<Float64>
    let visited: ArrayList<Bool>
    var leafRow: Int64 = 0
    let rowGap: Float64 = 52.0

    init(children: ArrayList<ArrayList<Int64>>) {
        this.children = children
        this.ys = ArrayList<Float64>()
        this.visited = ArrayList<Bool>()
        for (_ in 0..children.size) {
            this.ys.add(0.0)
            this.visited.add(false)
        }
    }

    func compute(roots: ArrayList<Int64>): ArrayList<Float64> {
        for (i in 0..roots.size) {
            if (i > 0) {
                this.leafRow += 1 // 多棵树之间留出一行呼吸间距
            }
            place(roots[i])
        }
        for (i in 0..this.visited.size) {
            if (!this.visited[i]) {
                this.ys[i] = Float64(this.leafRow) * this.rowGap
                this.leafRow += 1
                this.visited[i] = true
            }
        }
        return this.ys
    }

    func place(idx: Int64): Float64 {
        if (this.visited[idx]) {
            return this.ys[idx]
        }
        let kids = this.children[idx]
        if (kids.size == 0) {
            let y = Float64(this.leafRow) * this.rowGap
            this.leafRow += 1
            this.ys[idx] = y
            this.visited[idx] = true
            return y
        }
        var sum = 0.0
        for (k in kids) {
            sum += place(k)
        }
        let y = sum / Float64(kids.size)
        this.ys[idx] = y
        this.visited[idx] = true
        return y
    }
}

private func findNodeIndex(nodes: ArrayList<MindNode>, id: String): Int64 {
    for (i in 0..nodes.size) {
        if (nodes[i].id == id) {
            return i
        }
    }
    return -1
}

private func isDescendant(nodes: ArrayList<MindNode>, candidateIdx: Int64, ancestorIdx: Int64): Bool {
    let ancId = nodes[ancestorIdx].id
    var cur = nodes[candidateIdx].parentId
    var guard: Int64 = 0
    while (cur.size > 0 && guard < nodes.size + 2) {
        if (cur == ancId) {
            return true
        }
        let pIdx = findNodeIndex(nodes, cur)
        if (pIdx < 0) {
            break
        }
        cur = nodes[pIdx].parentId
        guard += 1
    }
    return false
}

/** 计算节点子树在 Markdown 源码中占据的结束行（0-based, exclusive） */
private func findSubtreeEndLine(nodes: ArrayList<MindNode>, idx: Int64, totalLines: Int64): Int64 {
    let myDepth = nodes[idx].depth
    var lastNodeLine = nodes[idx].lineNo // 1-based
    var nextSiblingOrUpLine: Int64 = -1
    for (i in (idx + 1)..nodes.size) {
        if (nodes[i].depth <= myDepth) {
            nextSiblingOrUpLine = nodes[i].lineNo - 1 // 0-based
            break
        }
        lastNodeLine = nodes[i].lineNo
    }
    if (nextSiblingOrUpLine >= 0) {
        return nextSiblingOrUpLine
    }
    return if (lastNodeLine <= totalLines) { totalLines } else { lastNodeLine }
}

private func replaceLineTextPreservePrefix(line: String, newText: String): String {
    let trimmed = trimLeftSpace(line)
    let leadLen = line.size - trimmed.size
    let lead = line[..leadLen]

    // 标题前缀
    let bytes = trimmed.toArray()
    var h: Int64 = 0
    while (h < 6 && h < bytes.size && bytes[h] == 35) {
        h += 1
    }
    if (h > 0 && h < bytes.size && bytes[h] == 32) {
        return lead + trimmed[..(h + 1)] + newText
    }
    // 无序列表前缀
    if (strStartsWith(trimmed, "- ") || strStartsWith(trimmed, "* ") || strStartsWith(trimmed, "+ ")) {
        return lead + trimmed[..2] + newText
    }
    // 有序列表前缀
    var d: Int64 = 0
    while (d < bytes.size && bytes[d] >= 48 && bytes[d] <= 57) {
        d += 1
    }
    if (d > 0 && d + 1 < bytes.size && bytes[d] == 46 && bytes[d + 1] == 32) {
        return lead + trimmed[..(d + 2)] + newText
    }
    return newText
}

private func nextChildLevel(parent: MindNode): Int64 {
    if (parent.kind == "heading") {
        if (parent.level < 3) {
            return parent.level + 1
        }
        return 100
    }
    return parent.level + 1
}

private func formatChildMarkdownLine(parent: MindNode, text: String): String {
    let lvl = nextChildLevel(parent)
    return formatLevelLine(lvl, 0, text)
}

private func formatSameLevelMarkdownLine(node: MindNode, text: String): String {
    return formatLevelLine(node.level, 0, text)
}

private func formatLevelLine(baseLevel: Int64, relDepth: Int64, text: String): String {
    if (baseLevel < 100) {
        let lvl = baseLevel + relDepth
        if (lvl <= 6) {
            let sb = StringBuilder()
            for (_ in 0..lvl) {
                sb.append("#")
            }
            sb.append(" ")
            sb.append(text)
            return sb.toString()
        }
        let indent = lvl - 7
        return repeatSpaces(indent * 2) + "- " + text
    }
    let indent = (baseLevel - 100) + relDepth
    return repeatSpaces(indent * 2) + "- " + text
}

private func repeatSpaces(n: Int64): String {
    let sb = StringBuilder()
    for (_ in 0..n) {
        sb.append(" ")
    }
    return sb.toString()
}

private func insertLineAt(lines: ArrayList<String>, idx: Int64, newLine: String): Unit {
    let clamped = if (idx < 0) { 0 } else if (idx > lines.size) { lines.size } else { idx }
    let copy = ArrayList<String>()
    for (i in 0..clamped) {
        copy.add(lines[i])
    }
    copy.add(newLine)
    for (i in clamped..lines.size) {
        copy.add(lines[i])
    }
    lines.clear()
    for (l in copy) {
        lines.add(l)
    }
}

private func joinLines(lines: ArrayList<String>): String {
    let sb = StringBuilder()
    for (i in 0..lines.size) {
        if (i > 0) {
            sb.append("\n")
        }
        sb.append(lines[i])
    }
    return sb.toString()
}

// ==================== 纯文本文章 TF-IDF 语义聚段与核心句提取 ====================

private func extractSmartProseOutline(ast: ArrayList<BlockNode>, fallbackTitle: String): ArrayList<RawOutlineItem> {
    let blocks = ArrayList<AnalyzedBlock>()
    var seenFirstBlock = false

    for (block in ast) {
        match (block) {
            case BlockNode.Heading(_, inlines, lineNo) =>
                let txt = MdParser.inlineToPlain(inlines).trimAscii()
                if (txt.size > 0) {
                    let lvl: Int64 = if (!seenFirstBlock) { 1 } else { 2 }
                    blocks.add(AnalyzedBlock(txt, lineNo, lvl))
                    seenFirstBlock = true
                }
            case BlockNode.Paragraph(inlines, lineNo) =>
                let txt = MdParser.inlineToPlain(inlines).trimAscii()
                if (txt.size == 0) { continue }
                if (!seenFirstBlock && isTitleLikeParagraph(txt)) {
                    blocks.add(AnalyzedBlock(txt, lineNo, 1))
                } else {
                    let secLvl = detectProseSectionLevel(txt)
                    blocks.add(AnalyzedBlock(txt, lineNo, secLvl))
                }
                seenFirstBlock = true
            case BlockNode.Quote(inlines, lineNo) =>
                let txt = MdParser.inlineToPlain(inlines).trimAscii()
                if (txt.size > 0) {
                    blocks.add(AnalyzedBlock(txt, lineNo, 0))
                    seenFirstBlock = true
                }
            case _ => ()
        }
    }

    let analyzer = LocalTextAnalyzer()
    let analyzed = analyzer.analyzeProseBlocks(blocks, fallbackTitle)
    let out = ArrayList<RawOutlineItem>()
    for (n in analyzed) {
        out.add(RawOutlineItem(n.level, n.text, n.lineNo, n.kind))
    }
    return out
}

private func isTitleLikeParagraph(text: String): Bool {
    let runes = text.toRuneArray()
    if (runes.size == 0 || runes.size > 28) {
        return false
    }
    let last = runes[runes.size - 1]
    if (last == r'。' || last == r'！' || last == r'？' || last == r'.' || last == r';' || last == r'；') {
        return false
    }
    for (r in runes) {
        if (r == r'，' || r == r',' || r == r'。') {
            return false
        }
    }
    return true
}

/** 识别中文/英文常见小节标题：如「一、」「第一章」「（一）」「1、」「核心优势：」等 */
private func detectProseSectionLevel(text: String): Int64 {
    let runes = text.toRuneArray()
    let n = runes.size
    if (n == 0 || n > 34) {
        return 0
    }
    // 一、 二、 ... 十、
    if (n >= 2 && isChineseNumRune(runes[0]) && (runes[1] == r'、' || runes[1] == r'.' || runes[1] == r' ')) {
        return 2
    }
    if (n >= 3 && isChineseNumRune(runes[0]) && isChineseNumRune(runes[1]) && runes[2] == r'、') {
        return 2
    }
    // 第X章 / 第X节 / 第X部分
    if (n >= 3 && runes[0] == r'第') {
        for (i in 1..n) {
            if (i > 5) { break }
            if (runes[i] == r'章' || runes[i] == r'篇' || runes[i] == r'部') {
                return 2
            }
            if (runes[i] == r'节' || runes[i] == r'条') {
                return 3
            }
        }
    }
    // （一）/ (一) / （1）/ (1)
    if (n >= 3 && (runes[0] == r'（' || runes[0] == r'(') && (runes[2] == r'）' || runes[2] == r')')) {
        return 3
    }
    if (n >= 4 && (runes[0] == r'（' || runes[0] == r'(') && (runes[3] == r'）' || runes[3] == r')')) {
        return 3
    }
    // 1、 2、 1） 1)
    if (n >= 2 && runes[0] >= r'0' && runes[0] <= r'9' && (runes[1] == r'、' || runes[1] == r'）' || runes[1] == r')')) {
        return 3
    }
    if (n >= 3 && runes[0] >= r'0' && runes[0] <= r'9' && runes[1] >= r'0' && runes[1] <= r'9' &&
        (runes[2] == r'、' || runes[2] == r'）' || runes[2] == r')')) {
        return 3
    }
    // 英文 Chapter / Part / Section
    let lower = text.toAsciiLower()
    if (strStartsWith(lower, "chapter ") || strStartsWith(lower, "part ")) {
        return 2
    }
    if (strStartsWith(lower, "section ")) {
        return 3
    }
    // 短小独立小标题（不超过 18 字、末尾为冒号或无句号逗号）
    let last = runes[n - 1]
    if (n <= 20 && (last == r'：' || last == r':')) {
        return 2
    }
    if (n <= 16 && isTitleLikeParagraph(text)) {
        return 2
    }
    return 0
}

private func isChineseNumRune(r: Rune): Bool {
    return r == r'一' || r == r'二' || r == r'三' || r == r'四' || r == r'五' ||
        r == r'六' || r == r'七' || r == r'八' || r == r'九' || r == r'十'
}

/** 查找同父节点的前一个 (delta=-1) 或后一个 (delta=1) 兄弟节点索引 */
private func findAdjacentSiblingIndex(nodes: ArrayList<MindNode>, idx: Int64, delta: Int64): Int64 {
    let parentId = nodes[idx].parentId
    let depth = nodes[idx].depth
    let siblings = ArrayList<Int64>()
    var posInSibs: Int64 = -1
    for (i in 0..nodes.size) {
        if (nodes[i].parentId == parentId && nodes[i].depth == depth) {
            if (i == idx) { posInSibs = siblings.size }
            siblings.add(i)
        }
    }
    let targetPos = posInSibs + delta
    if (posInSibs < 0 || targetPos < 0 || targetPos >= siblings.size) {
        return -1
    }
    return siblings[targetPos]
}

/** 交换两个相邻同级子树在 Markdown 中的原始行段 */
private func swapSubtreeLineBlocks(lines: ArrayList<String>, nodes: ArrayList<MindNode>, firstIdx: Int64, secondIdx: Int64): String {
    let s1 = nodes[firstIdx].lineNo - 1
    let e1 = findSubtreeEndLine(nodes, firstIdx, lines.size)
    let s2 = nodes[secondIdx].lineNo - 1
    let e2 = findSubtreeEndLine(nodes, secondIdx, lines.size)
    if (s1 < 0 || e1 <= s1 || s2 < e1 || e2 <= s2 || e2 > lines.size) {
        return joinLines(lines)
    }
    let out = ArrayList<String>()
    for (i in 0..s1) { out.add(lines[i]) }
    for (i in s2..e2) { out.add(lines[i]) }
    for (i in e1..s2) { out.add(lines[i]) }
    for (i in s1..e1) { out.add(lines[i]) }
    for (i in e2..lines.size) { out.add(lines[i]) }
    return joinLines(out)
}

/** 移除 [subStart, subEnd) 并在剩余文本的 insertPos 处插入 movedLines */
private func spliceMovedLines(
    lines: ArrayList<String>,
    subStart: Int64,
    subEnd: Int64,
    insertPos: Int64,
    movedLines: ArrayList<String>
): String {
    let remaining = ArrayList<String>()
    for (i in 0..lines.size) {
        if (i < subStart || i >= subEnd) {
            remaining.add(lines[i])
        }
    }
    let clamped = if (insertPos < 0) { 0 } else if (insertPos > remaining.size) { remaining.size } else { insertPos }
    let out = ArrayList<String>()
    for (i in 0..clamped) { out.add(remaining[i]) }
    for (ml in movedLines) { out.add(ml) }
    for (i in clamped..remaining.size) { out.add(remaining[i]) }
    return joinLines(out)
}
