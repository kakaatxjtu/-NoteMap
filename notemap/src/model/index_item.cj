package notemap

import std.collection.*

/**
 * 数据模型层：倒排索引条目、检索命中与性能对比报告模型。
 */

/** 倒排链中的单个文档条目 */
public class Posting {
    public var noteId: String
    public var titleFreq: Int64
    public var bodyFreq: Int64
    public var lines: ArrayList<Int64>

    public init(noteId: String, titleFreq: Int64, bodyFreq: Int64) {
        this.noteId = noteId
        this.titleFreq = titleFreq
        this.bodyFreq = bodyFreq
        this.lines = ArrayList<Int64>()
    }

    public func addLine(ln: Int64): Unit {
        if (!this.lines.contains(ln)) {
            this.lines.add(ln)
        }
    }

    public func linesCsv(): String {
        let sb = StringBuilder()
        for (i in 0..this.lines.size) {
            if (i > 0) {
                sb.append(",")
            }
            sb.append(this.lines[i].toString())
        }
        return sb.toString()
    }
}

/** 参与索引的文档快照 */
public class IndexedDoc {
    public var id: String
    public var title: String
    public var content: String

    public init(id: String, title: String, content: String) {
        this.id = id
        this.title = title
        this.content = content
    }
}

/** 检索命中条目 */
public class SearchHit {
    public var noteId: String
    public var title: String
    public var lineNo: Int64
    public var snippet: String
    public var score: Float64
    public var matchedTerms: ArrayList<String>

    public init(
        noteId: String,
        title: String,
        lineNo: Int64,
        snippet: String,
        score: Float64,
        matchedTerms: ArrayList<String>
    ) {
        this.noteId = noteId
        this.title = title
        this.lineNo = lineNo
        this.snippet = snippet
        this.score = score
        this.matchedTerms = matchedTerms
    }
}

/** 倒排索引运行状态统计 */
public class IndexStats {
    public var ready: Bool
    public var building: Bool
    public var docCount: Int64
    public var termCount: Int64
    public var buildMs: Float64

    public init(ready: Bool, building: Bool, docCount: Int64, termCount: Int64, buildMs: Float64) {
        this.ready = ready
        this.building = building
        this.docCount = docCount
        this.termCount = termCount
        this.buildMs = buildMs
    }
}

/** 倒排索引 vs 线性遍历性能压测报告 */
public class BenchReport {
    public var docCount: Int64
    public var queryCount: Int64
    public var termCount: Int64
    public var indexBuildMs: Float64
    public var invertedTotalMs: Float64
    public var linearTotalMs: Float64
    public var invertedAvgMs: Float64
    public var linearAvgMs: Float64
    public var speedup: Float64
    public var invertedHits: Int64
    public var linearHits: Int64

    public init(
        docCount: Int64,
        queryCount: Int64,
        termCount: Int64,
        indexBuildMs: Float64,
        invertedTotalMs: Float64,
        linearTotalMs: Float64,
        invertedHits: Int64,
        linearHits: Int64
    ) {
        this.docCount = docCount
        this.queryCount = queryCount
        this.termCount = termCount
        this.indexBuildMs = indexBuildMs
        this.invertedTotalMs = invertedTotalMs
        this.linearTotalMs = linearTotalMs
        let qf = if (queryCount > 0) { Float64(queryCount) } else { 1.0 }
        this.invertedAvgMs = invertedTotalMs / qf
        this.linearAvgMs = linearTotalMs / qf
        this.speedup = if (invertedTotalMs > 0.0001) { linearTotalMs / invertedTotalMs } else { 1.0 }
        this.invertedHits = invertedHits
        this.linearHits = linearHits
    }
}
