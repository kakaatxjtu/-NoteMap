package notemap

import std.collection.*
import std.sync.*

/**
 * 业务逻辑层：自研中英文混合分词 + 倒排索引检索引擎（大赛核心加分亮点）。
 *
 * 设计亮点：
 * 1. 分词器：英文/数字按词边界小写归一化，中文按单字 (Unigram) + 二元词组 (Bi-gram) 切分，零外部词典高召回；
 * 2. 倒排表：HashMap<term, HashMap<docId, Posting>>，记录标题词频、正文词频及精确命中行号；
 * 3. 并发安全：全程使用 Mutex 保护，支持后台 spawn 协程异步全量建索与单文档增量更新；
 * 4. 性能实测：内置线性遍历对照组 searchLinear 与 100+ 篇笔记压测方法 runBenchmark。
 */
public class SearchEngine {
    let mtx: Mutex = Mutex()
    let index: HashMap<String, HashMap<String, Posting>> = HashMap<String, HashMap<String, Posting>>()
    let docTerms: HashMap<String, ArrayList<String>> = HashMap<String, ArrayList<String>>()
    let docsCache: HashMap<String, IndexedDoc> = HashMap<String, IndexedDoc>()
    let docLinesCache: HashMap<String, Array<String>> = HashMap<String, Array<String>>()

    var ready: Bool = false
    var building: Bool = false
    var lastBuildMs: Float64 = 0.0

    public init() {}

    /** 自研中英文混合分词器（纯仓颉实现） */
    public static func tokenize(text: String): ArrayList<String> {
        let tokens = ArrayList<String>()
        let runes = text.toRuneArray()
        let n = runes.size
        var i: Int64 = 0
        var prevCjk: Option<Rune> = None

        while (i < n) {
            let r = runes[i]
            if (isAsciiWordRune(r)) {
                prevCjk = None
                let sb = StringBuilder()
                while (i < n && isAsciiWordRune(runes[i])) {
                    sb.append(toLowerAsciiRune(runes[i]))
                    i += 1
                }
                let word = sb.toString()
                if (word.size > 0) {
                    tokens.add(word)
                }
                continue
            }
            if (isCjkRune(r)) {
                let uni = r.toString()
                tokens.add(uni)
                match (prevCjk) {
                    case Some(pr) =>
                        tokens.add(pr.toString() + uni)
                    case None => ()
                }
                prevCjk = Some(r)
                i += 1
                continue
            }
            prevCjk = None
            i += 1
        }
        return tokens
    }

    /** 标记正在后台构建索引 */
    public func markBuilding(flag: Bool): Unit {
        synchronized(this.mtx) {
            this.building = flag
        }
    }

    /** 全量构建倒排索引，返回构建统计与每个文档的倒排条目（便于持久化到 SQLite） */
    public func rebuildAll(docs: ArrayList<IndexedDoc>): (IndexStats, HashMap<String, ArrayList<(String, Posting)>>) {
        let t0 = nowMillis()
        let newIndex = HashMap<String, HashMap<String, Posting>>()
        let newDocTerms = HashMap<String, ArrayList<String>>()
        let newDocsCache = HashMap<String, IndexedDoc>()
        let newDocLines = HashMap<String, Array<String>>()
        let perDocPostings = HashMap<String, ArrayList<(String, Posting)>>()

        for (doc in docs) {
            newDocsCache[doc.id] = doc
            newDocLines[doc.id] = splitStrippedLines(doc.content)
            let docPostings = extractDocPostings(doc)
            let termList = ArrayList<String>()
            for ((term, posting) in docPostings) {
                termList.add(term)
                let bucket = match (newIndex.get(term)) {
                    case Some(b) => b
                    case None =>
                        let b = HashMap<String, Posting>()
                        newIndex[term] = b
                        b
                }
                bucket[doc.id] = posting
            }
            newDocTerms[doc.id] = termList
            perDocPostings[doc.id] = docPostings
        }

        let elapsed = nowMillis() - t0
        synchronized(this.mtx) {
            this.index.clear()
            for ((term, bucket) in newIndex) {
                this.index[term] = bucket
            }
            this.docTerms.clear()
            for ((did, tlist) in newDocTerms) {
                this.docTerms[did] = tlist
            }
            this.docsCache.clear()
            for ((did, d) in newDocsCache) {
                this.docsCache[did] = d
            }
            this.docLinesCache.clear()
            for ((did, ls) in newDocLines) {
                this.docLinesCache[did] = ls
            }
            this.ready = true
            this.building = false
            this.lastBuildMs = elapsed
        }
        return (getStats(), perDocPostings)
    }

    /** 单文档增量更新倒排索引（O(文档词数)，避免编辑时重建整库索引） */
    public func upsertDoc(doc: IndexedDoc): ArrayList<(String, Posting)> {
        let postings = extractDocPostings(doc)
        let cachedLines = splitStrippedLines(doc.content)
        synchronized(this.mtx) {
            removeDocLocked(doc.id)
            this.docsCache[doc.id] = doc
            this.docLinesCache[doc.id] = cachedLines
            let termList = ArrayList<String>()
            for ((term, posting) in postings) {
                termList.add(term)
                let bucket = match (this.index.get(term)) {
                    case Some(b) => b
                    case None =>
                        let b = HashMap<String, Posting>()
                        this.index[term] = b
                        b
                }
                bucket[doc.id] = posting
            }
            this.docTerms[doc.id] = termList
            this.ready = true
        }
        return postings
    }

    /** 删除单文档的倒排条目 */
    public func removeDoc(noteId: String): Unit {
        synchronized(this.mtx) {
            removeDocLocked(noteId)
        }
    }

    func removeDocLocked(noteId: String): Unit {
        this.docsCache.remove(noteId)
        this.docLinesCache.remove(noteId)
        match (this.docTerms.get(noteId)) {
            case Some(oldTerms) =>
                for (term in oldTerms) {
                    match (this.index.get(term)) {
                        case Some(bucket) =>
                            bucket.remove(noteId)
                            if (bucket.size == 0) {
                                this.index.remove(term)
                            }
                        case None => ()
                    }
                }
                this.docTerms.remove(noteId)
            case None => ()
        }
    }

    public func getStats(): IndexStats {
        synchronized(this.mtx) {
            return IndexStats(this.ready, this.building, this.docsCache.size, this.index.size, this.lastBuildMs)
        }
    }

    /**
     * 核心检索：基于倒排索引执行多关键词加权相关性检索。
     * 评分模型：标题词频 * 5.0 + 正文词频 * 1.0 + 词项覆盖率 * 6.0 + 原查询子串精确匹配加分 8.0。
     */
    public func searchInverted(query: String): ArrayList<SearchHit> {
        let qTrim = query.trimAscii()
        if (qTrim.size == 0) {
            return ArrayList<SearchHit>()
        }

        // 将查询分词并去重（优先保留中文二元词与英文词，避免中文长查询被单字噪声淹没）
        let rawTokens = tokenize(qTrim)
        let queryTerms = selectQueryTerms(rawTokens)
        if (queryTerms.size == 0) {
            return ArrayList<SearchHit>()
        }

        let qLower = qTrim.toAsciiLower()
        let hits = ArrayList<SearchHit>()

        synchronized(this.mtx) {
            let docScores = HashMap<String, Float64>()
            let docMatched = HashMap<String, ArrayList<String>>()
            let docBestLine = HashMap<String, Int64>()

            for (term in queryTerms) {
                match (this.index.get(term)) {
                    case Some(bucket) =>
                        // 轻量 IDF 权值：出现文档越少，区分度越高
                        let df = Float64(bucket.size)
                        let totalDocs = Float64(if (this.docsCache.size > 0) { this.docsCache.size } else { 1 })
                        let idf = 1.0 + (totalDocs / (df + 1.0))
                        let termWeight = if (term.toRuneArray().size >= 2) { 1.6 } else { 1.0 }

                        for ((docId, posting) in bucket) {
                            let addScore = (Float64(posting.titleFreq) * 5.0 + Float64(posting.bodyFreq) * 1.0) * termWeight * (if (idf > 4.0) { 4.0 } else { idf })
                            let prev = match (docScores.get(docId)) {
                                case Some(v) => v
                                case None => 0.0
                            }
                            docScores[docId] = prev + addScore

                            let matched = match (docMatched.get(docId)) {
                                case Some(m) => m
                                case None =>
                                    let m = ArrayList<String>()
                                    docMatched[docId] = m
                                    m
                            }
                            if (!matched.contains(term)) {
                                matched.add(term)
                            }
                            if (!docBestLine.contains(docId) && posting.lines.size > 0) {
                                docBestLine[docId] = posting.lines[0]
                            }
                        }
                    case None => ()
                }
            }

            let termTotal = Float64(queryTerms.size)
            for ((docId, baseScore) in docScores) {
                let doc = match (this.docsCache.get(docId)) {
                    case Some(d) => d
                    case None => continue
                }
                let matched = match (docMatched.get(docId)) {
                    case Some(m) => m
                    case None => ArrayList<String>()
                }
                let coverage = Float64(matched.size) / termTotal
                if (queryTerms.size >= 2 && coverage < 0.5) {
                    continue
                }

                // O(1) 利用倒排表记录的行号直接提取命中上下文行，不扫描全文
                let bestLine = match (docBestLine.get(docId)) {
                    case Some(fl) => fl
                    case None => 1
                }
                var snippetLine = doc.title
                match (this.docLinesCache.get(docId)) {
                    case Some(lines) =>
                        let idx = bestLine - 1
                        if (idx >= 0 && idx < lines.size && lines[idx].size > 0) {
                            snippetLine = lines[idx]
                        }
                    case None => ()
                }

                let exactInTitle = doc.title.toAsciiLower().contains(qLower)
                let exactInLine = snippetLine.toAsciiLower().contains(qLower)
                var finalScore = baseScore + coverage * 6.0
                if (exactInTitle) {
                    finalScore += 12.0
                }
                if (exactInLine) {
                    finalScore += 8.0
                }
                hits.add(SearchHit(doc.id, doc.title, bestLine, truncateRunes(snippetLine, 90), finalScore, matched))
            }
        }

        sortHitsDescending(hits)
        return hits
    }

    /** 对照组：朴素线性遍历全文查找（用于答辩性能对比与召回验证） */
    public func searchLinear(query: String, docs: ArrayList<IndexedDoc>): ArrayList<SearchHit> {
        let qTrim = query.trimAscii()
        let hits = ArrayList<SearchHit>()
        if (qTrim.size == 0) {
            return hits
        }
        let qLower = qTrim.toAsciiLower()
        let terms = splitSpaceWords(qLower)

        for (doc in docs) {
            let titleLower = doc.title.toAsciiLower()
            let lines = doc.content.split("\n")
            var hitLine: Int64 = 1
            var snippet = ""
            var matchedCount: Int64 = 0
            let matchedTerms = ArrayList<String>()

            if (titleLower.contains(qLower)) {
                matchedCount += 3
                snippet = doc.title
                matchedTerms.add(qTrim)
            }
            var ln: Int64 = 1
            for (raw in lines) {
                let line = stripCR(raw)
                let lower = line.toAsciiLower()
                var lineHit = lower.contains(qLower)
                if (!lineHit && terms.size > 1) {
                    var allIn = true
                    for (t in terms) {
                        if (!lower.contains(t)) {
                            allIn = false
                            break
                        }
                    }
                    lineHit = allIn
                }
                if (lineHit) {
                    matchedCount += 1
                    if (snippet.size == 0) {
                        hitLine = ln
                        snippet = line.trimAscii()
                    }
                }
                ln += 1
            }
            if (matchedCount > 0) {
                if (matchedTerms.size == 0) {
                    matchedTerms.add(qTrim)
                }
                hits.add(SearchHit(doc.id, doc.title, hitLine, truncateRunes(snippet, 90), Float64(matchedCount), matchedTerms))
            }
        }
        sortHitsDescending(hits)
        return hits
    }

    /**
     * 性能压测：自动生成 docCount 篇仿真结构化笔记（默认 100 篇），
     * 对比「自研倒排索引」与「线性遍历」在多轮中英文检索中的耗时与加速比。
     */
    public static func runBenchmark(docCount: Int64): BenchReport {
        let count = if (docCount < 20) { 20 } else if (docCount > 1000) { 1000 } else { docCount }
        let docs = generateSyntheticDocs(count)
        let queries = [
            "仓颉", "倒排索引", "思维导图", "代数数据类型", "协程",
            "SQLite", "Markdown", "快照", "并发", "性能测试",
            "词法分析", "原子写", "自动布局", "主题切换", "本地持久化",
            "cangjie", "ast", "mutex", "spawn", "notemap",
            "仓颉 协程", "倒排 检索", "导图 布局", "语法树 解析", "内存 安全"
        ]

        let benchEngine = SearchEngine()
        let (stats, _) = benchEngine.rebuildAll(docs)

        // 1. 倒排索引检索总耗时
        var invHits: Int64 = 0
        let tInv0 = nowMillis()
        for (q in queries) {
            let res = benchEngine.searchInverted(q)
            invHits += res.size
        }
        let invMs = nowMillis() - tInv0

        // 2. 线性遍历检索总耗时
        var linHits: Int64 = 0
        let tLin0 = nowMillis()
        for (q in queries) {
            let res = benchEngine.searchLinear(q, docs)
            linHits += res.size
        }
        let linMs = nowMillis() - tLin0

        return BenchReport(
            count,
            queries.size,
            stats.termCount,
            stats.buildMs,
            invMs,
            linMs,
            invHits,
            linHits
        )
    }
}

private func extractDocPostings(doc: IndexedDoc): ArrayList<(String, Posting)> {
    let map = HashMap<String, Posting>()

    // 标题词元（记为 lineNo = 1，归入 titleFreq）
    for (term in SearchEngine.tokenize(doc.title)) {
        let p = match (map.get(term)) {
            case Some(existing) => existing
            case None =>
                let np = Posting(doc.id, 0, 0)
                map[term] = np
                np
        }
        p.titleFreq += 1
        p.addLine(1)
    }

    // 正文逐行词元（记录精确行号，归入 bodyFreq）
    let lines = doc.content.split("\n")
    var ln: Int64 = 1
    for (raw in lines) {
        let line = stripCR(raw)
        for (term in SearchEngine.tokenize(line)) {
            let p = match (map.get(term)) {
                case Some(existing) => existing
                case None =>
                    let np = Posting(doc.id, 0, 0)
                    map[term] = np
                    np
            }
            p.bodyFreq += 1
            p.addLine(ln)
        }
        ln += 1
    }

    let out = ArrayList<(String, Posting)>()
    for ((term, posting) in map) {
        out.add((term, posting))
    }
    return out
}

private func selectQueryTerms(rawTokens: ArrayList<String>): ArrayList<String> {
    let bigramsOrWords = ArrayList<String>()
    let unigrams = ArrayList<String>()
    for (t in rawTokens) {
        let rLen = t.toRuneArray().size
        if (rLen >= 2) {
            if (!bigramsOrWords.contains(t)) {
                bigramsOrWords.add(t)
            }
        } else {
            if (!unigrams.contains(t)) {
                unigrams.add(t)
            }
        }
    }
    if (bigramsOrWords.size > 0) {
        return bigramsOrWords
    }
    return unigrams
}

private func splitStrippedLines(content: String): Array<String> {
    let raw = content.split("\n")
    let out = ArrayList<String>()
    for (r in raw) {
        out.add(stripCR(r).trimAscii())
    }
    return out.toArray()
}

private func sortHitsDescending(hits: ArrayList<SearchHit>): Unit {
    var i: Int64 = 1
    while (i < hits.size) {
        var j = i
        while (j > 0 && hits[j - 1].score < hits[j].score) {
            let tmp = hits[j - 1]
            hits[j - 1] = hits[j]
            hits[j] = tmp
            j -= 1
        }
        i += 1
    }
}

private func splitSpaceWords(s: String): ArrayList<String> {
    let out = ArrayList<String>()
    for (part in s.split(" ")) {
        let t = part.trimAscii()
        if (t.size > 0) {
            out.add(t)
        }
    }
    return out
}

private func isAsciiWordRune(r: Rune): Bool {
    let code = UInt32(r)
    return (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122) || code == 95
}

private func toLowerAsciiRune(r: Rune): Rune {
    let code = UInt32(r)
    if (code >= 65 && code <= 90) {
        return Rune(code + 32)
    }
    return r
}

private func isCjkRune(r: Rune): Bool {
    let code = UInt32(r)
    return (code >= 0x4E00 && code <= 0x9FFF) || (code >= 0x3400 && code <= 0x4DBF)
}

private func generateSyntheticDocs(count: Int64): ArrayList<IndexedDoc> {
    let topics = [
        ("仓颉代数数据类型实践", "使用 enum 定义抽象语法树 AST，通过模式匹配同时服务预览渲染与导图转换，内存安全无野指针。"),
        ("倒排索引与中英分词", "倒排索引记录词项在标题与正文中的出现频次和精确行号，查询复杂度远低于全文线性扫描。"),
        ("协程调度与并发控制", "通过 spawn 启动后台协程异步建索与并发响应请求，配合 Mutex 保证共享缓存线程安全。"),
        ("思维导图自动树形布局", "基于单调栈将标题与列表转为多叉树，按层深计算横坐标、自底向上均分纵坐标。"),
        ("SQLite 本地沙盒存储", "通过 C FFI 直连 winsqlite3.dll 存储标签、历史快照与配置，正文以独立文件原子写入。"),
        ("深浅双主题与排版系统", "支持纸墨浅色与夜览深色双主题切换，可调节字号行高并离线导出高清 PNG 图像。"),
        ("操作系统进程与虚拟内存", "页表映射与多级缓存协同工作，通过缺页中断实现按需调页和地址空间隔离。"),
        ("计算机网络传输协议", "TCP 三次握手建立可靠字节流连接，滑动窗口与拥塞控制保障高吞吐与低丢包率。"),
        ("编译原理词法语法分析", "有限自动机识别记号流，递归下降解析器构造语法树并执行静态类型检查。"),
        ("数据库事务与 B+ 树索引", "WAL 日志保障原子性与持久性，聚簇索引加速范围查询并减少磁盘随机寻道。"),
        ("离散数学图论与最短路径", "Dijkstra 优先队列算法求解非负权图单源最短路，拓扑排序检测有向无环依赖。"),
        ("线性代数矩阵分解应用", "奇异值分解与特征向量在主成分分析、信号压缩与数值计算中具有广泛价值。"),
        ("软件工程分层解耦规范", "表现层、业务层、模型层与存储层边界清晰，结合单元测试保障持续迭代质量。"),
        ("密码学哈希与数字签名", "单向散列函数校验文件完整性，非对称密钥体系确保本地数据归属与防篡改。"),
        ("人机交互与信息可视化", "合理的信息层级、清晰焦点反馈与平滑缩放平移显著提升复杂知识图谱的阅读效率。")
    ]
    let docs = ArrayList<IndexedDoc>()
    for (i in 0..count) {
        let t = topics[i % topics.size]
        let sb = StringBuilder()
        sb.append("# " + t[0] + " #" + (i + 1).toString() + "\n\n")
        sb.append("## 核心要点\n\n")
        sb.append("- " + t[1] + "\n")
        sb.append("- 档案编号 doc_" + (i + 1).toString() + " 归档于个人知识库，用于验证高密度长文档检索性能。\n")
        for (p in 0..16) {
            sb.append("- 第 " + (p + 1).toString() + " 条详细学习记录：梳理课堂笔记、实验观察、边界条件、调试心得与阶段性复盘总结。\n")
        }
        sb.append("\n> 纯本地知识沉淀，零云端依赖。\n")
        docs.add(IndexedDoc("bench_" + i.toString(), t[0] + " #" + (i + 1).toString(), sb.toString()))
    }
    return docs
}
