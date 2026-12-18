package notemap

import std.collection.*
import std.math.*

/**
 * 业务逻辑层：纯仓颉离线统计 NLP 文本结构分析器（零外网、零 AI API）。
 *
 * 升级版核心算法：
 * 1. 英文轻量词干归一（Porter-lite：合并复数/时态如 street/streets、improving/improvements）并保留自然展示原形；
 * 2. 中文 2~4 字复合实词短语提取（结合停用字过滤与边界加权，优先保留「人工智能」「倒排索引」等完整术语）；
 * 3. 全局重心余弦聚类（支持跨非相邻段落的主题合并，如第 1 段与第 5 段谈论同一主题自动归并，再按首现顺序排列）；
 * 4. 句子核心度评分（TF-IDF 密度 + TextRank 句间词重叠中心度 + 首尾句位置先验）。
 */

public class AnalyzedBlock {
    public var text: String
    public var lineNo: Int64
    public var sectionLevel: Int64 // 0=正文段落, 1=文章标题, 2/3=显式小节标题

    public init(text: String, lineNo: Int64, sectionLevel: Int64) {
        this.text = text
        this.lineNo = lineNo
        this.sectionLevel = sectionLevel
    }
}

public class AnalyzedOutlineNode {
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

private class ScoredSentence {
    public var idx: Int64
    public var text: String
    public var lineNo: Int64
    public var score: Float64

    public init(idx: Int64, text: String, lineNo: Int64, score: Float64) {
        this.idx = idx
        this.text = text
        this.lineNo = lineNo
        this.score = score
    }
}

private class ProseCluster {
    public var paragraphs: ArrayList<AnalyzedBlock> = ArrayList<AnalyzedBlock>()
    public var tfidf: HashMap<String, Float64> = HashMap<String, Float64>()
    public var firstLineNo: Int64 = 1

    public init(firstPara: AnalyzedBlock, vec: HashMap<String, Float64>) {
        this.paragraphs.add(firstPara)
        this.firstLineNo = firstPara.lineNo
        mergeVector(this.tfidf, vec)
    }

    public func addParagraph(p: AnalyzedBlock, vec: HashMap<String, Float64>): Unit {
        this.paragraphs.add(p)
        if (p.lineNo < this.firstLineNo) {
            this.firstLineNo = p.lineNo
        }
        mergeVector(this.tfidf, vec)
    }
}

public class LocalTextAnalyzer {
    let enStops: HashSet<String>
    let zhStopChars: HashSet<String>
    let zhStopWords: HashSet<String>

    public init() {
        this.enStops = buildEnStopwords()
        this.zhStopChars = buildZhStopChars()
        this.zhStopWords = buildZhStopWords()
    }

    /** 英文轻量词干归一（Porter-lite），避免复数/词形变化割裂词频统计 */
    public static func stemEnglish(word: String): String {
        let s = word.toAsciiLower()
        if (s.size <= 3) {
            return s
        }
        if (s.size > 5 && strEndsWith(s, "ies")) {
            return s[..(s.size - 3)] + "y"
        }
        if (s.size > 5 && (strEndsWith(s, "sses") || strEndsWith(s, "shes") || strEndsWith(s, "ches") || strEndsWith(s, "xes"))) {
            return s[..(s.size - 2)]
        }
        if (s.size > 6 && strEndsWith(s, "ment")) {
            return s[..(s.size - 4)]
        }
        if (s.size > 6 && strEndsWith(s, "ments")) {
            return s[..(s.size - 5)]
        }
        if (s.size > 5 && strEndsWith(s, "ing")) {
            return s[..(s.size - 3)]
        }
        if (s.size > 5 && strEndsWith(s, "ed")) {
            return s[..(s.size - 2)]
        }
        if (s.size > 4 && strEndsWith(s, "s") && !strEndsWith(s, "ss") && !strEndsWith(s, "us") && !strEndsWith(s, "is")) {
            return s[..(s.size - 1)]
        }
        return s
    }

    /**
     * 提取文本中的规范化实词与自然展示原形对 (canonicalKey, surfaceForm)。
     * - 英文：词干归一为 canonicalKey，保留原文词形为 surfaceForm；
     * - 中文：按停用字切出实词片段，同时提取 2 字词与 3~4 字完整复合词短语。
     */
    public func extractTermPairs(text: String): ArrayList<(String, String)> {
        let pairs = ArrayList<(String, String)>()
        let runes = text.toRuneArray()
        let n = runes.size
        var i: Int64 = 0

        while (i < n) {
            let r = runes[i]
            // 1. 英文实词 + 轻量词干归一（同时兼容直撇号 ' 与弯撇号 ’）
            if (isAsciiAlpha(r)) {
                let sb = StringBuilder()
                while (i < n && (isAsciiAlpha(runes[i]) || runes[i] == r'-' || runes[i] == r'\'' || runes[i] == r'’')) {
                    let ch = if (runes[i] == r'’') { r'\'' } else { toLowerAscii(runes[i]) }
                    sb.append(ch)
                    i += 1
                }
                let surface = trimEdgePunct(sb.toString())
                if (surface.size >= 3 && !this.enStops.contains(surface)) {
                    let stem = stemEnglish(surface)
                    if (stem.size >= 3 && !this.enStops.contains(stem)) {
                        pairs.add((stem, surface))
                    }
                }
                continue
            }
            // 2. 中文实词短语（按停用单字切段，提取 2~4 字复合术语）
            if (isCjkChar(r)) {
                let chunk = ArrayList<Rune>()
                while (i < n && isCjkChar(runes[i])) {
                    let cur = runes[i]
                    if (this.zhStopChars.contains(cur.toString())) {
                        emitZhChunkTerms(pairs, chunk, this.zhStopWords)
                        chunk.clear()
                    } else {
                        chunk.add(cur)
                    }
                    i += 1
                }
                emitZhChunkTerms(pairs, chunk, this.zhStopWords)
                continue
            }
            i += 1
        }
        return pairs
    }

    /** 兼容便捷接口：仅返回规范化词项列表 */
    public func extractContentTerms(text: String): ArrayList<String> {
        let out = ArrayList<String>()
        for ((k, _) in extractTermPairs(text)) {
            out.add(k)
        }
        return out
    }

    /**
     * 对纯文本文章块执行 TF-IDF + 全局余弦主题聚类 + 关键词命名 + 核心句抽取。
     */
    public func analyzeProseBlocks(blocks: ArrayList<AnalyzedBlock>, fallbackTitle: String): ArrayList<AnalyzedOutlineNode> {
        let out = ArrayList<AnalyzedOutlineNode>()
        if (blocks.size == 0) {
            return out
        }

        // 1. 收集所有正文段落，统计 DF、全局 TF 与每个词干的最佳自然展示原形
        let paraIndices = ArrayList<Int64>()
        let paraTermsList = ArrayList<ArrayList<String>>()
        let dfMap = HashMap<String, Int64>()
        let globalTf = HashMap<String, Int64>()
        let surfaceVotes = HashMap<String, HashMap<String, Int64>>()

        for (idx in 0..blocks.size) {
            let b = blocks[idx]
            if (b.sectionLevel == 0) {
                paraIndices.add(idx)
                let pairList = extractTermPairs(b.text)
                let terms = ArrayList<String>()
                let seen = HashSet<String>()
                for ((canon, surf) in pairList) {
                    terms.add(canon)
                    recordSurfaceVote(surfaceVotes, canon, surf)
                    let prevG = match (globalTf.get(canon)) { case Some(v) => v case None => 0 }
                    globalTf[canon] = prevG + 1
                    if (!seen.contains(canon)) {
                        seen.add(canon)
                        let prevDf = match (dfMap.get(canon)) { case Some(v) => v case None => 0 }
                        dfMap[canon] = prevDf + 1
                    }
                }
                paraTermsList.add(terms)
            }
        }

        let displayMap = resolveBestSurfaces(surfaceVotes)
        let numParas = if (paraIndices.size > 0) { paraIndices.size } else { 1 }
        let idfMap = HashMap<String, Float64>()
        for ((term, df) in dfMap) {
            let ratio = Float64(numParas + 1) / Float64(df + 1)
            // 中文 3~4 字完整复合词获得适度偏好权值
            let rLen = term.toRuneArray().size
            let phraseBoost = if (isAllCjk(term) && rLen >= 3 && rLen <= 4) { 1.35 } else { 1.0 }
            idfMap[term] = (log(ratio) + 1.0) * phraseBoost
        }

        let paraVecByBlock = HashMap<Int64, HashMap<String, Float64>>()
        for (pIdx in 0..paraIndices.size) {
            let bIdx = paraIndices[pIdx]
            paraVecByBlock[bIdx] = buildTfIdfVector(paraTermsList[pIdx], idfMap)
        }

        // 2. 确定根节点标题
        var startIdx: Int64 = 0
        var rootTitle = ""
        var rootLine: Int64 = 1
        if (blocks[0].sectionLevel == 1) {
            let candidate = blocks[0].text.trimAscii()
            if (candidate != "未命名笔记" && candidate.size > 0) {
                rootTitle = candidate
                rootLine = blocks[0].lineNo
            }
            startIdx = 1
        }
        if (rootTitle.size == 0) {
            let fb = fallbackTitle.trimAscii()
            if (fb.size > 0 && fb != "未命名笔记") {
                rootTitle = fb
            } else {
                let globalTop = topKeywordsFromCounts(globalTf, idfMap, displayMap, 3)
                if (globalTop.size > 0) {
                    rootTitle = "核心主题：" + joinKeywords(globalTop)
                } else {
                    rootTitle = "文章结构导图"
                }
            }
        }
        out.add(AnalyzedOutlineNode(1, truncateRunes(rootTitle, 80), rootLine, "heading"))

        // 3. 检测显式小节
        var hasExplicitSections = false
        for (i in startIdx..blocks.size) {
            if (blocks[i].sectionLevel == 2 || blocks[i].sectionLevel == 3) {
                hasExplicitSections = true
                break
            }
        }

        if (hasExplicitSections) {
            var curSectionParas = ArrayList<AnalyzedBlock>()
            var curSectionVec = HashMap<String, Float64>()
            var activeSecLevel: Int64 = 2

            for (i in startIdx..blocks.size) {
                let b = blocks[i]
                if (b.sectionLevel == 2 || b.sectionLevel == 3) {
                    if (curSectionParas.size > 0) {
                        emitSectionBody(out, curSectionParas, curSectionVec, idfMap, displayMap, activeSecLevel)
                        curSectionParas = ArrayList<AnalyzedBlock>()
                        curSectionVec = HashMap<String, Float64>()
                    }
                    out.add(AnalyzedOutlineNode(b.sectionLevel, truncateRunes(b.text, 80), b.lineNo, "heading"))
                    activeSecLevel = b.sectionLevel
                } else if (b.sectionLevel == 0) {
                    curSectionParas.add(b)
                    match (paraVecByBlock.get(i)) {
                        case Some(v) => mergeVector(curSectionVec, v)
                        case None => ()
                    }
                }
            }
            if (curSectionParas.size > 0) {
                emitSectionBody(out, curSectionParas, curSectionVec, idfMap, displayMap, activeSecLevel)
            }
        } else {
            // 4. 全局重心余弦相似度聚类：支持跨非相邻段落合并同类主题！
            let clusters = ArrayList<ProseCluster>()
            for (i in startIdx..blocks.size) {
                let b = blocks[i]
                if (b.sectionLevel != 0) {
                    continue
                }
                let vec = match (paraVecByBlock.get(i)) {
                    case Some(v) => v
                    case None => HashMap<String, Float64>()
                }
                var bestClusterIdx: Int64 = -1
                var bestSim = 0.0
                if (paraIndices.size >= 3) {
                    for (cIdx in 0..clusters.size) {
                        if (clusters[cIdx].paragraphs.size >= 3) {
                            continue
                        }
                        let sim = cosineSimilarity(clusters[cIdx].tfidf, vec)
                        if (sim > bestSim) {
                            bestSim = sim
                            bestClusterIdx = cIdx
                        }
                    }
                }
                if (bestClusterIdx >= 0 && bestSim >= 0.15) {
                    clusters[bestClusterIdx].addParagraph(b, vec)
                } else {
                    clusters.add(ProseCluster(b, vec))
                }
            }

            // 按每个聚类首段出现行号排序，保持原文叙述脉络
            sortClustersByFirstLine(clusters)

            let usedLabels = HashSet<String>()
            for (cIdx in 0..clusters.size) {
                let cl = clusters[cIdx]
                let kws = topKeywordsFromVector(cl.tfidf, displayMap, 3, usedLabels)
                let label = if (kws.size > 0) {
                    joinKeywords(kws)
                } else {
                    "主题分支 " + (cIdx + 1).toString()
                }
                out.add(AnalyzedOutlineNode(2, label, cl.firstLineNo, "heading"))

                let maxKeep: Int64 = if (cl.paragraphs.size >= 2) { 4 } else { 3 }
                let keySents = extractKeySentences(cl.paragraphs, cl.tfidf, idfMap, maxKeep)
                let seenPoints = HashSet<String>()
                for (ks in keySents) {
                    let point = distillSentenceToPoint(ks.text, cl.tfidf, idfMap)
                    if (point.size > 0 && !seenPoints.contains(point)) {
                        seenPoints.add(point)
                        out.add(AnalyzedOutlineNode(100, point, ks.lineNo, "list"))
                    }
                }
            }
        }

        return out
    }

    private func emitSectionBody(
        out: ArrayList<AnalyzedOutlineNode>,
        paras: ArrayList<AnalyzedBlock>,
        secVec: HashMap<String, Float64>,
        idfMap: HashMap<String, Float64>,
        displayMap: HashMap<String, String>,
        secLevel: Int64
    ): Unit {
        let baseListLevel: Int64 = if (secLevel <= 2) { 100 } else { 101 }
        if (paras.size >= 2) {
            let used = HashSet<String>()
            for (p in paras) {
                let pTerms = extractContentTerms(p.text)
                let pVec = buildTfIdfVector(pTerms, idfMap)
                let kws = topKeywordsFromVector(pVec, displayMap, 2, used)
                let singleParaList = ArrayList<AnalyzedBlock>()
                singleParaList.add(p)
                let keySents = extractKeySentences(singleParaList, pVec, idfMap, 2)
                if (kws.size > 0 && keySents.size > 1) {
                    out.add(AnalyzedOutlineNode(baseListLevel, joinKeywords(kws), p.lineNo, "list"))
                    for (ks in keySents) {
                        let pt = distillSentenceToPoint(ks.text, pVec, idfMap)
                        if (pt.size > 0) {
                            out.add(AnalyzedOutlineNode(baseListLevel + 1, pt, ks.lineNo, "list"))
                        }
                    }
                } else {
                    for (ks in keySents) {
                        let pt = distillSentenceToPoint(ks.text, pVec, idfMap)
                        if (pt.size > 0) {
                            out.add(AnalyzedOutlineNode(baseListLevel, pt, ks.lineNo, "list"))
                        }
                    }
                }
            }
        } else {
            let keySents = extractKeySentences(paras, secVec, idfMap, 3)
            for (ks in keySents) {
                let pt = distillSentenceToPoint(ks.text, secVec, idfMap)
                if (pt.size > 0) {
                    out.add(AnalyzedOutlineNode(baseListLevel, pt, ks.lineNo, "list"))
                }
            }
        }
    }

    /**
     * 核心精炼引擎：将冗长的原文句子压缩提炼为适合思维导图一目了然的精炼要点短语。
     * 策略：
     * 1. 按逗号/分号/冒号/破折号拆分为语义子句；
     * 2. 识别并降权让步/背景/举例从句（如 While/Although/虽然/随着/近年来），加权核心结论子句；
     * 3. 结合 TF-IDF 信息密度挑出最核心子句，并剥离句首过渡虚词与冗余修饰；
     * 4. 若次优子句为简短关键限定（如 "young children" / "降低成本"），以括号/破折号紧凑并入；
     * 5. 严格控制节点篇幅（中文 <= 22 字，英文 <= 9 词），拒绝整句原文堆砌。
     */
    public func distillSentenceToPoint(
        sentence: String,
        clusterVec: HashMap<String, Float64>,
        idfMap: HashMap<String, Float64>
    ): String {
        let clean = sentence.trimAscii()
        if (clean.size == 0) {
            return ""
        }
        let cjk = isMostlyCjk(clean)

        // 若原句本身已经非常精炼，仅去掉句首过渡词后直接返回
        if (cjk && clean.toRuneArray().size <= 20) {
            return stripZhLeadConnectives(clean)
        }
        if (!cjk && countWords(clean) <= 8) {
            return capitalizeFirst(stripEnLeadConnectives(clean))
        }

        // 1. 拆分子句并按「TF-IDF 密度 × 语篇权重」评分
        let clauses = splitClauses(clean)
        if (clauses.size == 0) {
            return truncateConcise(clean, cjk)
        }

        let scored = ArrayList<(Int64, String, Float64)>()
        for (i in 0..clauses.size) {
            let rawClause = clauses[i].trimAscii()
            if (rawClause.size == 0) { continue }
            let trimmed = if (cjk) { stripZhLeadConnectives(rawClause) } else { stripEnLeadConnectives(rawClause) }
            if (trimmed.size == 0) { continue }

            let terms = extractContentTerms(trimmed)
            if (terms.size == 0) { continue }
            let uniq = HashSet<String>()
            var wSum = 0.0
            for (t in terms) {
                if (!uniq.contains(t)) {
                    uniq.add(t)
                    let w = match (clusterVec.get(t)) {
                        case Some(v) => v
                        case None => match (idfMap.get(t)) { case Some(iv) => iv case None => 1.0 }
                    }
                    wSum += w
                }
            }
            let density = wSum / sqrt(Float64(terms.size) + 1.5)
            let discourseMult = clauseDiscourseWeight(rawClause, cjk)
            scored.add((i, trimmed, density * discourseMult))
        }

        if (scored.size == 0) {
            return truncateConcise(clean, cjk)
        }

        // 2. 按综合信息分降序排序，选出最核心主子句
        var a: Int64 = 1
        while (a < scored.size) {
            var b = a
            while (b > 0 && scored[b - 1][2] < scored[b][2]) {
                let tmp = scored[b - 1]
                scored[b - 1] = scored[b]
                scored[b] = tmp
                b -= 1
            }
            a += 1
        }

        let bestClause = compressSingleClause(scored[0][1], cjk)

        // 3. 若主子句非常短且存在高信息量的简短补充子句，紧凑拼合（保持简短）
        if (scored.size >= 2) {
            let secClause = compressSingleClause(scored[1][1], cjk)
            if (cjk) {
                let r1 = bestClause.toRuneArray().size
                let r2 = secClause.toRuneArray().size
                if (r1 <= 11 && r2 >= 3 && r1 + r2 + 1 <= 22 && !bestClause.contains(secClause)) {
                    if (scored[0][0] < scored[1][0]) {
                        return bestClause + "：" + secClause
                    }
                    return secClause + "：" + bestClause
                }
            } else {
                let w1 = countWords(bestClause)
                let w2 = countWords(secClause)
                if (w1 <= 6 && w2 >= 2 && w2 <= 4 && w1 + w2 <= 9) {
                    return capitalizeFirst(bestClause) + " (" + secClause + ")"
                }
            }
        }

        return if (cjk) { bestClause } else { capitalizeFirst(bestClause) }
    }

    /** 基于 TF-IDF 关键词密度 + 句间词重叠中心度 + 位置先验，抽取核心句 */
    private func extractKeySentences(
        paras: ArrayList<AnalyzedBlock>,
        clusterVec: HashMap<String, Float64>,
        idfMap: HashMap<String, Float64>,
        maxSentences: Int64
    ): ArrayList<ScoredSentence> {
        let allSents = ArrayList<ScoredSentence>()
        let sentTermSets = ArrayList<HashSet<String>>()
        var seq: Int64 = 0

        for (p in paras) {
            let sents = splitProseSentences(p.text)
            let totalInPara = sents.size
            for (j in 0..totalInPara) {
                let sText = sents[j]
                let terms = extractContentTerms(sText)
                let uniq = HashSet<String>()
                var tfidfSum = 0.0
                for (t in terms) {
                    if (!uniq.contains(t)) {
                        uniq.add(t)
                        let w = match (clusterVec.get(t)) {
                            case Some(v) => v
                            case None =>
                                match (idfMap.get(t)) {
                                    case Some(iv) => iv
                                    case None => 1.0
                                }
                        }
                        tfidfSum += w
                    }
                }
                let normScore = tfidfSum / sqrt(Float64(terms.size) + 4.0)
                let posBoost = if (j == 0) { 1.18 } else if (j == totalInPara - 1 && totalInPara >= 3) { 1.08 } else { 1.0 }
                allSents.add(ScoredSentence(seq, sText, p.lineNo, normScore * posBoost))
                sentTermSets.add(uniq)
                seq += 1
            }
        }

        if (allSents.size <= maxSentences) {
            return allSents
        }

        let n = allSents.size
        for (i in 0..n) {
            var centrality = 0.0
            for (j in 0..n) {
                if (i == j) { continue }
                centrality += jaccardOverlap(sentTermSets[i], sentTermSets[j])
            }
            allSents[i].score += centrality * 1.4
        }

        let byScore = ArrayList<ScoredSentence>()
        for (s in allSents) { byScore.add(s) }
        var a: Int64 = 1
        while (a < byScore.size) {
            var b = a
            while (b > 0 && byScore[b - 1].score < byScore[b].score) {
                let tmp = byScore[b - 1]
                byScore[b - 1] = byScore[b]
                byScore[b] = tmp
                b -= 1
            }
            a += 1
        }

        let picked = ArrayList<ScoredSentence>()
        for (i in 0..maxSentences) {
            picked.add(byScore[i])
        }
        var p1: Int64 = 1
        while (p1 < picked.size) {
            var p2 = p1
            while (p2 > 0 && picked[p2 - 1].idx > picked[p2].idx) {
                let tmp = picked[p2 - 1]
                picked[p2 - 1] = picked[p2]
                picked[p2] = tmp
                p2 -= 1
            }
            p1 += 1
        }
        return picked
    }
}

// ==================== 中文复合词与词形映射辅助 ====================

private func emitZhChunkTerms(
    pairs: ArrayList<(String, String)>,
    chunk: ArrayList<Rune>,
    zhStopWords: HashSet<String>
): Unit {
    let m = chunk.size
    if (m < 2) {
        return
    }
    // 若整段实词恰好为 2~4 字，直接作为完整复合术语（如「人工智能」「倒排索引」「思维导图」）
    if (m <= 4) {
        let full = joinRunes(chunk, 0, m)
        if (!zhStopWords.contains(full)) {
            pairs.add((full, full))
        }
    }
    // 同时切出 2 字词与 3~4 字滑窗短语，保障相似度召回
    var k: Int64 = 0
    while (k + 1 < m) {
        let bi = joinRunes(chunk, k, k + 2)
        if (!zhStopWords.contains(bi)) {
            pairs.add((bi, bi))
        }
        if (m > 4 && k + 3 <= m) {
            let tri = joinRunes(chunk, k, k + 3)
            pairs.add((tri, tri))
        }
        if (m > 4 && k + 4 <= m) {
            let quad = joinRunes(chunk, k, k + 4)
            pairs.add((quad, quad))
        }
        k += 1
    }
}

private func joinRunes(arr: ArrayList<Rune>, start: Int64, endExclusive: Int64): String {
    let sb = StringBuilder()
    for (i in start..endExclusive) {
        sb.append(arr[i])
    }
    return sb.toString()
}

private func recordSurfaceVote(votes: HashMap<String, HashMap<String, Int64>>, canon: String, surf: String): Unit {
    let bucket = match (votes.get(canon)) {
        case Some(b) => b
        case None =>
            let b = HashMap<String, Int64>()
            votes[canon] = b
            b
    }
    let prev = match (bucket.get(surf)) { case Some(v) => v case None => 0 }
    bucket[surf] = prev + 1
}

private func resolveBestSurfaces(votes: HashMap<String, HashMap<String, Int64>>): HashMap<String, String> {
    let out = HashMap<String, String>()
    for ((canon, bucket) in votes) {
        var bestSurf = canon
        var bestCount: Int64 = -1
        for ((surf, cnt) in bucket) {
            if (cnt > bestCount || (cnt == bestCount && surf.size < bestSurf.size)) {
                bestCount = cnt
                bestSurf = surf
            }
        }
        out[canon] = bestSurf
    }
    return out
}

private func isAllCjk(s: String): Bool {
    let rs = s.toRuneArray()
    if (rs.size == 0) { return false }
    for (r in rs) {
        if (!isCjkChar(r)) { return false }
    }
    return true
}

private func strEndsWith(s: String, suffix: String): Bool {
    let a = s.toArray()
    let b = suffix.toArray()
    if (a.size < b.size) { return false }
    let off = a.size - b.size
    for (i in 0..b.size) {
        if (a[off + i] != b[i]) { return false }
    }
    return true
}

// ==================== 向量数学与关键词排序 ====================

private func buildTfIdfVector(terms: ArrayList<String>, idfMap: HashMap<String, Float64>): HashMap<String, Float64> {
    let tf = HashMap<String, Int64>()
    for (t in terms) {
        let prev = match (tf.get(t)) { case Some(v) => v case None => 0 }
        tf[t] = prev + 1
    }
    let vec = HashMap<String, Float64>()
    for ((term, cnt) in tf) {
        let idf = match (idfMap.get(term)) { case Some(v) => v case None => 1.0 }
        vec[term] = (1.0 + log(Float64(cnt))) * idf
    }
    return vec
}

private func mergeVector(dst: HashMap<String, Float64>, src: HashMap<String, Float64>): Unit {
    for ((k, v) in src) {
        let prev = match (dst.get(k)) { case Some(p) => p case None => 0.0 }
        dst[k] = prev + v
    }
}

private func cosineSimilarity(a: HashMap<String, Float64>, b: HashMap<String, Float64>): Float64 {
    if (a.size == 0 || b.size == 0) { return 0.0 }
    var dot = 0.0
    var normA = 0.0
    var normB = 0.0
    for ((k, va) in a) {
        normA += va * va
        match (b.get(k)) {
            case Some(vb) => dot += va * vb
            case None => ()
        }
    }
    for ((_, vb) in b) { normB += vb * vb }
    if (normA <= 0.000001 || normB <= 0.000001) { return 0.0 }
    return dot / (sqrt(normA) * sqrt(normB))
}

private func jaccardOverlap(a: HashSet<String>, b: HashSet<String>): Float64 {
    if (a.size == 0 || b.size == 0) { return 0.0 }
    var inter: Int64 = 0
    for (t in a) {
        if (b.contains(t)) { inter += 1 }
    }
    let union = a.size + b.size - inter
    if (union <= 0) { return 0.0 }
    return Float64(inter) / Float64(union)
}

private func topKeywordsFromVector(
    vec: HashMap<String, Float64>,
    displayMap: HashMap<String, String>,
    limit: Int64,
    usedGlobal: HashSet<String>
): ArrayList<String> {
    let pairs = ArrayList<(String, Float64)>()
    for ((k, v) in vec) {
        let adj = if (usedGlobal.contains(k)) { v * 0.65 } else { v }
        pairs.add((k, adj))
    }
    sortKeywordPairsDesc(pairs)
    let out = ArrayList<String>()
    for ((canon, _) in pairs) {
        if (out.size >= limit) { break }
        let label = match (displayMap.get(canon)) { case Some(s) => s case None => canon }
        if (!isRedundantKeyword(out, label)) {
            out.add(label)
            usedGlobal.add(canon)
        }
    }
    return out
}

private func topKeywordsFromCounts(
    tfMap: HashMap<String, Int64>,
    idfMap: HashMap<String, Float64>,
    displayMap: HashMap<String, String>,
    limit: Int64
): ArrayList<String> {
    let pairs = ArrayList<(String, Float64)>()
    for ((k, cnt) in tfMap) {
        let idf = match (idfMap.get(k)) { case Some(v) => v case None => 1.0 }
        pairs.add((k, Float64(cnt) * (0.6 + 0.4 * idf)))
    }
    sortKeywordPairsDesc(pairs)
    let out = ArrayList<String>()
    for ((canon, _) in pairs) {
        if (out.size >= limit) { break }
        let label = match (displayMap.get(canon)) { case Some(s) => s case None => canon }
        if (!isRedundantKeyword(out, label)) {
            out.add(label)
        }
    }
    return out
}

private func isRedundantKeyword(existing: ArrayList<String>, candidate: String): Bool {
    let cLow = candidate.toAsciiLower()
    for (e in existing) {
        let eLow = e.toAsciiLower()
        if (eLow == cLow || eLow.contains(cLow) || cLow.contains(eLow)) {
            return true
        }
    }
    return false
}

private func sortKeywordPairsDesc(pairs: ArrayList<(String, Float64)>): Unit {
    var i: Int64 = 1
    while (i < pairs.size) {
        var j = i
        while (j > 0 && pairs[j - 1][1] < pairs[j][1]) {
            let tmp = pairs[j - 1]
            pairs[j - 1] = pairs[j]
            pairs[j] = tmp
            j -= 1
        }
        i += 1
    }
}

private func sortClustersByFirstLine(clusters: ArrayList<ProseCluster>): Unit {
    var i: Int64 = 1
    while (i < clusters.size) {
        var j = i
        while (j > 0 && clusters[j - 1].firstLineNo > clusters[j].firstLineNo) {
            let tmp = clusters[j - 1]
            clusters[j - 1] = clusters[j]
            clusters[j] = tmp
            j -= 1
        }
        i += 1
    }
}

private func joinKeywords(kws: ArrayList<String>): String {
    let sb = StringBuilder()
    for (i in 0..kws.size) {
        if (i > 0) { sb.append(" · ") }
        sb.append(kws[i])
    }
    return sb.toString()
}

private func splitProseSentences(text: String): ArrayList<String> {
    let out = ArrayList<String>()
    let runes = text.toRuneArray()
    var sb = StringBuilder()
    var i: Int64 = 0
    while (i < runes.size) {
        let r = runes[i]
        let isTerm = r == r'。' || r == r'！' || r == r'？' || r == r'；' ||
            ((r == r'.' || r == r'!' || r == r'?') && (i + 1 >= runes.size || runes[i + 1] == r' '))
        if (isTerm) {
            let s = sb.toString().trimAscii()
            if (s.size > 0) { out.add(s) }
            sb = StringBuilder()
        } else {
            sb.append(r)
        }
        i += 1
    }
    let tail = sb.toString().trimAscii()
    if (tail.size > 0) { out.add(tail) }
    return out
}

private func isAsciiAlpha(r: Rune): Bool {
    let c = UInt32(r)
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
}

private func toLowerAscii(r: Rune): Rune {
    let c = UInt32(r)
    if (c >= 65 && c <= 90) { return Rune(c + 32) }
    return r
}

private func isCjkChar(r: Rune): Bool {
    let c = UInt32(r)
    return (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF)
}

private func trimEdgePunct(s: String): String {
    let runes = s.toRuneArray()
    var lo: Int64 = 0
    var hi: Int64 = runes.size
    while (lo < hi && (runes[lo] == r'-' || runes[lo] == r'\'')) { lo += 1 }
    while (hi > lo && (runes[hi - 1] == r'-' || runes[hi - 1] == r'\'')) { hi -= 1 }
    let sb = StringBuilder()
    for (i in lo..hi) { sb.append(runes[i]) }
    return sb.toString()
}

private func buildEnStopwords(): HashSet<String> {
    let list = [
        "the", "and", "for", "that", "with", "from", "this", "have", "has", "had",
        "been", "being", "are", "was", "were", "will", "would", "could", "should",
        "might", "may", "can", "must", "shall", "not", "but", "all", "any", "each",
        "some", "such", "only", "own", "same", "than", "too", "very", "just", "also",
        "even", "more", "most", "much", "many", "few", "less", "least", "other", "another",
        "into", "onto", "upon", "about", "above", "below", "over", "under", "again",
        "further", "then", "once", "here", "there", "when", "where", "why", "how",
        "what", "which", "who", "whom", "whose", "while", "during", "before", "after",
        "between", "among", "through", "without", "within", "along", "across", "around",
        "because", "although", "though", "however", "therefore", "thus", "hence", "since",
        "until", "unless", "whether", "both", "either", "neither", "they", "them", "their",
        "theirs", "these", "those", "our", "ours", "your", "yours", "his", "her", "hers",
        "its", "itself", "themselves", "ourselves", "one", "two", "three", "first", "second",
        "make", "made", "makes", "making", "take", "took", "taken", "give", "given",
        "show", "shows", "shown", "find", "found", "use", "used", "using", "get", "got",
        "well", "still", "now", "new", "way", "ways", "often", "always", "never", "ever",
        "especially", "particularly", "generally", "usually", "recent", "recently", "years", "year",
        "become", "became", "becomes", "meanwhile", "across", "emphasize", "emphasizes",
        "didn't", "doesn't", "don't", "won't", "can't", "isn't", "aren't", "wasn't", "weren't",
        "haven't", "hasn't", "hadn't", "couldn't", "wouldn't", "shouldn't", "didn", "doesn", "don",
        "additionally", "inside", "outside", "containing", "contain", "contains", "contained",
        "previously", "currently", "actually", "basically", "simply", "nearly", "almost",
        "appear", "appears", "appeared", "appearing", "include", "includes", "included",
        "demonstrate", "demonstrates", "demonstrated", "researcher", "researchers", "study", "studies"
    ]
    let set = HashSet<String>()
    for (w in list) { set.add(w) }
    return set
}

private func buildZhStopChars(): HashSet<String> {
    let list = [
        "的", "了", "在", "是", "我", "有", "和", "就", "不", "都", "一",
        "也", "很", "到", "你", "会", "着",
        "这", "那", "与", "及", "等", "为", "中", "对", "将", "以",
        "并", "其", "从", "把", "被", "而", "但", "如", "或", "之", "于",
        "所", "仍", "更", "最", "已", "向", "由", "因", "使", "让", "得", "地",
        "给", "各", "每", "该", "此", "些", "个", "种", "类", "非", "无", "未"
    ]
    let set = HashSet<String>()
    for (c in list) { set.add(c) }
    return set
}

private func buildZhStopWords(): HashSet<String> {
    let list = [
        "进行", "通过", "实现", "可以", "能够", "可能", "以及", "主要", "方面", "问题", "情况",
        "我们", "他们", "因此", "同时", "此外", "其中", "具有", "随着", "成为",
        "显著", "持续", "不断", "目前", "现在", "已经", "如果", "需要", "应该"
    ]
    let set = HashSet<String>()
    for (w in list) { set.add(w) }
    return set
}

// ==================== 句子精炼与子句压缩辅助 ====================

private func isMostlyCjk(s: String): Bool {
    var cjkCount: Int64 = 0
    var alphaCount: Int64 = 0
    for (r in s.toRuneArray()) {
        if (isCjkChar(r)) { cjkCount += 1 }
        else if (isAsciiAlpha(r)) { alphaCount += 1 }
    }
    return cjkCount * 2 >= alphaCount
}

private func countWords(s: String): Int64 {
    var cnt: Int64 = 0
    for (p in s.split(" ")) {
        if (p.trimAscii().size > 0) { cnt += 1 }
    }
    return cnt
}

private func splitClauses(s: String): ArrayList<String> {
    let out = ArrayList<String>()
    let runes = s.toRuneArray()
    var sb = StringBuilder()
    var i: Int64 = 0
    while (i < runes.size) {
        let r = runes[i]
        let isBreak = r == r'，' || r == r'；' || r == r'：' || r == r'—' || r == r'（' || r == r'）' ||
            r == r',' || r == r';' || r == r':' || r == r'(' || r == r')'
        if (isBreak) {
            let part = sb.toString().trimAscii()
            if (part.size > 0) { out.add(part) }
            sb = StringBuilder()
        } else {
            sb.append(r)
        }
        i += 1
    }
    let tail = sb.toString().trimAscii()
    if (tail.size > 0) { out.add(tail) }
    return out
}

/** 评估子句在语篇中的重要性：让步/举例/时间背景降权，核心主句/转折结论加权 */
private func clauseDiscourseWeight(rawClause: String, isCjk: Bool): Float64 {
    let s = rawClause.trimAscii()
    if (isCjk) {
        let lowPrefixes = [
            "虽然", "尽管", "随着", "近年来", "众所周知", "一般来说", "通常",
            "例如", "比如", "也就是说", "换句话说", "与此同时", "不仅如此", "在过去"
        ]
        for (p in lowPrefixes) {
            if (strStartsWith(s, p)) { return 0.38 }
        }
        let highMarkers = [
            "但是", "然而", "但", "核心", "关键", "表明", "显示", "导致",
            "决定", "本质", "显著", "大幅", "提升", "降低", "实现", "成为"
        ]
        for (m in highMarkers) {
            if (s.contains(m)) { return 1.38 }
        }
        return 1.0
    }

    let lower = s.toAsciiLower()
    let lowEnPrefixes = [
        "while ", "although ", "though ", "even though ", "whereas ", "if ",
        "for example", "for instance", "in recent years", "over the past",
        "in other words", "according to ", "in addition", "furthermore", "moreover",
        "meanwhile", "as a result", "on the other hand"
    ]
    for (p in lowEnPrefixes) {
        if (strStartsWith(lower, p)) { return 0.35 }
    }
    let highEnMarkers = [
        "show ", "shows ", "reveal", "decline", "increase", "reduce", "restore",
        "transform", "require", "essential", "crucial", "key ", "cause", "lead to", "result in", "also show"
    ]
    for (m in highEnMarkers) {
        if (lower.contains(m)) { return 1.42 }
    }
    return 1.0
}

private func stripZhLeadConnectives(s: String): String {
    var cur = s.trimAscii()
    let leads = [
        "需要注意的是", "值得注意的是", "事实上", "实际上", "总的来说", "总体来看",
        "也就是说", "换句话说", "由此可见", "与此同时", "不仅如此", "除此之外",
        "但是", "然而", "因此", "所以", "此外", "同时", "而且", "并且", "不过", "从而", "使得", "致使", "但"
    ]
    var changed = true
    while (changed) {
        changed = false
        for (p in leads) {
            if (strStartsWith(cur, p) && cur.size > p.size + 3) {
                cur = cur[p.size..].trimAscii()
                changed = true
                break
            }
        }
    }
    return cur
}

private func stripEnLeadConnectives(s: String): String {
    var cur = stripEdgeQuotes(s.trimAscii())
    let leads = [
        "however ", "moreover ", "furthermore ", "meanwhile ", "therefore ", "thus ",
        "additionally ", "in addition ", "for example ", "for instance ",
        "especially among ", "especially ", "particularly ", "while ", "although ",
        "though ", "whereas ", "because ", "the way they demonstrated how ",
        "the way ", "and ", "but ", "yet ", "so ", "that ", "which ", "also "
    ]
    var changed = true
    while (changed) {
        changed = false
        let low = cur.toAsciiLower()
        for (p in leads) {
            if (strStartsWith(low, p) && cur.size > p.size + 3) {
                cur = stripEdgeQuotes(cur[p.size..].trimAscii())
                changed = true
                break
            }
        }
    }
    return cur
}

private func stripEdgeQuotes(s: String): String {
    let rs = s.toRuneArray()
    var lo: Int64 = 0
    var hi: Int64 = rs.size
    while (lo < hi && (rs[lo] == r'"' || rs[lo] == r'“' || rs[lo] == r'”' || rs[lo] == r'‘' || rs[lo] == r'’' || rs[lo] == r'\'')) {
        lo += 1
    }
    while (hi > lo && (rs[hi - 1] == r'"' || rs[hi - 1] == r'“' || rs[hi - 1] == r'”' || rs[hi - 1] == r'‘' || rs[hi - 1] == r'’' || rs[hi - 1] == r'\'')) {
        hi -= 1
    }
    let sb = StringBuilder()
    for (i in lo..hi) { sb.append(rs[i]) }
    return sb.toString().trimAscii()
}

/** 对单个胜出子句进行紧凑短语压缩（去引述套话 + 去情态冗余 + 智能边界截断） */
private func compressSingleClause(clause: String, isCjk: Bool): String {
    var cur = stripEdgeQuotes(clause.trimAscii())
    if (isCjk) {
        cur = stripZhLeadConnectives(cur)
        let fillers = ["逐渐", "不断", "持续", "进一步", "在一定程度上", "在很大程度上", "越来越"]
        for (f in fillers) {
            if (cur.toRuneArray().size > 18 && cur.contains(f)) {
                cur = cur.replace(f, "")
            }
        }
        return truncateConcise(cur, true)
    }

    // 英文：剥离「Researchers ... found that / showed that」等引述壳子，直接保留核心发现
    let reportMarkers = [" found that ", " find that ", " showed that ", " show that ", " shows that ",
        " suggest that ", " suggests that ", " indicates that ", " emphasize that ", " emphasizes that ",
        " demonstrated how ", " demonstrated that "]
    let low = cur.toAsciiLower()
    for (m in reportMarkers) {
        match (low.indexOf(m)) {
            case Some(pos) =>
                let after = cur[(pos + m.size)..].trimAscii()
                if (countWords(after) >= 4) {
                    cur = after
                    break
                }
            case None => ()
        }
    }

    cur = cur.replace(" also show ", " show ")
    cur = cur.replace(" also shows ", " shows ")
    cur = cur.replace(" might have been made to ", " for ")
    cur = cur.replace(" has been shown to ", " can ")
    cur = cur.replace(" have been shown to ", " can ")
    cur = cur.replace(" in order to ", " to ")
    cur = cur.replace(" significantly ", " ")
    cur = cur.replace(" previously ", " ")
    return truncateConcise(cur, false)
}

private func isDanglingEnTail(w: String): Bool {
    let low = w.toAsciiLower()
    return low == "for" || low == "in" || low == "of" || low == "to" || low == "by" ||
        low == "at" || low == "on" || low == "with" || low == "from" || low == "the" ||
        low == "a" || low == "an" || low == "and" || low == "or" || low == "through" ||
        low == "that" || low == "how" || low == "as" || low == "just" || low == "into" || low == "about"
}

private func isPureDigits(w: String): Bool {
    let rs = w.toRuneArray()
    if (rs.size == 0) { return false }
    for (r in rs) {
        if (r < r'0' || r > r'9') { return false }
    }
    return true
}

private func truncateConcise(s: String, isCjk: Bool): String {
    let clean = stripEdgeQuotes(s.trimAscii())
    if (isCjk) {
        let rs = clean.toRuneArray()
        if (rs.size <= 22) { return clean }
        let sb = StringBuilder()
        for (i in 0..21) { sb.append(rs[i]) }
        sb.append("…")
        return sb.toString()
    }
    let words = ArrayList<String>()
    for (p in clean.split(" ")) {
        let t = p.trimAscii()
        if (t.size > 0) { words.add(t) }
    }
    if (words.size <= 10 && clean.size <= 68) { return clean }
    // 智能语义边界：最多取 10 词且总字符不超过 68，若停在数字或介词则先补完再按词边界收敛
    var cut: Int64 = if (words.size > 10) { 10 } else { words.size }
    if (cut < words.size && (isPureDigits(words[cut - 1]) || isDanglingEnTail(words[cut - 1]))) {
        cut += 1
        if (cut < words.size && (isPureDigits(words[cut - 1]) || isDanglingEnTail(words[cut - 1]))) {
            cut += 1
        }
    }
    while (cut > 4 && (joinWordsLen(words, cut) > 68 || isDanglingEnTail(words[cut - 1]))) {
        cut -= 1
    }
    let sb = StringBuilder()
    for (i in 0..cut) {
        if (i > 0) { sb.append(" ") }
        sb.append(words[i])
    }
    return sb.toString()
}

private func joinWordsLen(words: ArrayList<String>, count: Int64): Int64 {
    var total: Int64 = 0
    for (i in 0..count) {
        if (i > 0) { total += 1 }
        total += words[i].size
    }
    return total
}

private func capitalizeFirst(s: String): String {
    let rs = s.toRuneArray()
    if (rs.size == 0) { return s }
    let c = UInt32(rs[0])
    if (c >= 97 && c <= 122) {
        let sb = StringBuilder()
        sb.append(Rune(c - 32))
        for (i in 1..rs.size) { sb.append(rs[i]) }
        return sb.toString()
    }
    return s
}
