package notemap

import std.collection.*
import std.sync.*

/**
 * 业务逻辑层：NoteMap 统一文档与知识库服务门面。
 * 协调 SQLite 持久化、沙盒 .md 文件存储、最多 5 份快照管理、Markdown AST 解析、
 * 思维导图双向同步以及后台协程异步倒排索引构建。
 */
public class DocService {
    public let rootDir: String
    let notesDir: String
    let snapsDir: String
    let db: SqliteService
    let parser: MdParser = MdParser()
    let mindConv: MindConverter = MindConverter()
    let searchEngine: SearchEngine = SearchEngine()
    let asyncRunner: AsyncTaskRunner = AsyncTaskRunner()
    let idMtx: Mutex = Mutex()
    var seq: Int64 = 0
    let maxSnapshots: Int64 = 5
    var closed: Bool = false

    public init(rootDir: String, asyncInitIndex!: Bool = true) {
        this.rootDir = rootDir
        this.notesDir = rootDir + "/notes"
        this.snapsDir = rootDir + "/snapshots"
        ensureDir(this.rootDir)
        ensureDir(this.notesDir)
        ensureDir(this.snapsDir)
        this.db = SqliteService(rootDir + "/notemap.db")

        if (this.db.countNotes() == 0) {
            seedDemoData()
        }

        if (asyncInitIndex) {
            triggerAsyncIndexRebuild()
        } else {
            rebuildIndexSync()
        }
    }

    public func close(): Unit {
        this.closed = true
        this.db.close()
    }

    func nextSeq(): Int64 {
        synchronized(this.idMtx) {
            this.seq += 1
            return this.seq
        }
    }

    /** 首次运行写入 3 篇高质量本地示例笔记，覆盖六类 Markdown 语法、导图结构与仓颉特性 */
    func seedDemoData(): Unit {
        let fGuide = createFolder("", "使用指南")
        let fTech = createFolder("", "仓颉技术笔记")

        let n1 = createNote(fGuide.id, "欢迎使用 NoteMap")
        saveNoteContent(n1.id, """
# 欢迎使用 NoteMap

NoteMap 是一款基于 **仓颉语言（Cangjie 1.0.5）** 开发的本地结构化笔记与思维导图一体化工具，所有数据保存在本机，*不联网、不调用外部 API*。

## 核心特性

- 文档树管理：多级文件夹嵌套、笔记新建/重命名/移动/删除
- 双栏实时编辑：左侧 Markdown 源码，右侧基于 **ADT 抽象语法树** 实时渲染
- 自动保存与历史快照：每篇笔记自动保留最近 5 份历史版本，支持随时恢复
- 双向思维导图：一键从标题与列表生成导图，支持增删改节点、折叠、拖拽重挂与导出 PNG

## 语法渲染示例

1. 支持 `H1~H6` 标题、**加粗**、*斜体*、~~删除线~~ 与 `行内代码`
2. 支持有序列表、无序列表与多级缩进
3. 支持引用块与代码块

> 提示：所有笔记正文均以独立 `.md` 文件原子写入本地沙盒，标签、快照与倒排索引元数据持久化至本机 SQLite 数据库。

```cangjie
// 使用仓颉代数数据类型（ADT）表达 Markdown 抽象语法树
public enum BlockNode {
    | Heading(Int64, ArrayList<InlineNode>, Int64)
    | Paragraph(ArrayList<InlineNode>, Int64)
    | CodeBlock(String, String, Int64)
}
```

## 快速体验路线

- 点击顶部「思维导图」将本篇笔记转为可交互结构图
- 按 `Ctrl+K` 或左侧搜索框体验**自研倒排索引**全文检索与性能压测
- 点击左下角「设置」切换浅色/深色主题与编辑器字号
""", false)
        toggleTag(n1.id, "入门")
        toggleTag(n1.id, "产品介绍")

        let n2 = createNote(fTech.id, "仓颉四层架构与核心算法")
        saveNoteContent(n2.id, """
# NoteMap 四层架构设计

## UI 表现层
- 本地并发 HTTP 服务（仓颉 spawn 协程）
- 零外网依赖 Web 工作台（深浅双主题）
- 交互式 SVG 思维导图画布（缩放、拖拽、导出 PNG）

## 业务逻辑层
- MdParser：自研词法/语法分析器，生成 ADT 抽象语法树
- MindConverter：一树两用，实现 AST 与思维导图双向转换及横向自动布局
- SearchEngine：中英文混合分词 + 内存/SQLite 倒排索引 + 相关性排序
- DocService：统一协调文档、标签、5 份快照与后台异步任务

## 数据模型层
- BlockNode / InlineNode（仓颉 enum 代数数据类型）
- MindNode / MindAction（导图节点与编辑动作 ADT）
- Posting / SearchHit / BenchReport（倒排索引模型）

## 本地存储层
- 沙盒 `.md` 原始文件与历史快照文件（临时文件原子替换）
- SQLite 3.43（仓颉 C FFI 直连系统 winsqlite3.dll）
""", false)
        toggleTag(n2.id, "仓颉")
        toggleTag(n2.id, "架构设计")

        let n3 = createNote(fTech.id, "倒排索引与协程异步建索")
        saveNoteContent(n3.id, """
# 全文检索与倒排索引原理

## 为什么不用线性遍历
- 线性遍历每次检索都要扫描全部笔记原文，耗时随文档数线性增长
- 倒排索引预先建立「词项 -> 文档及行号」映射，检索直接命中候选集合

## 中英文混合分词策略
- 英文与数字：按词边界切分并统一转为小写
- 中文文本：同时提取单字（Unigram）与相邻二元词（Bi-gram），无需外部词典即可兼顾查准与查全

## 后台协程异步调度
- 启动时在 `spawn` 协程异步构建全量倒排索引，界面秒开不阻塞
- 每次编辑保存时仅对该篇文档执行增量索引更新，保持毫秒级响应
""", false)
        toggleTag(n3.id, "仓颉")
        toggleTag(n3.id, "检索引擎")
    }

    // ==================== 文件夹与文档树 ====================

    public func listFolders(): ArrayList<FolderNode> {
        return this.db.listFolders()
    }

    public func listNotes(): ArrayList<NoteMeta> {
        return this.db.listNotes()
    }

    public func findNote(id: String): Option<NoteMeta> {
        return this.db.findNote(id)
    }

    public func createFolder(parentId: String, name: String): FolderNode {
        let clean = if (name.trimAscii().size == 0) { "新建文件夹" } else { name.trimAscii() }
        let stamp = nowStamp()
        let id = "f" + digitsOnly(stamp) + "_" + nextSeq().toString()
        let f = FolderNode(id, clean, parentId, stamp)
        this.db.insertFolder(f)
        return f
    }

    public func renameFolder(id: String, name: String): Unit {
        let clean = name.trimAscii()
        if (clean.size > 0) {
            this.db.renameFolder(id, clean)
        }
    }

    public func deleteFolder(id: String): Unit {
        this.db.deleteFolder(id)
    }

    public func createNote(folderId: String, title: String): NoteMeta {
        let clean = if (title.trimAscii().size == 0) { "未命名笔记" } else { title.trimAscii() }
        let stamp = nowStamp()
        let id = "n" + digitsOnly(stamp) + "_" + nextSeq().toString()
        let n = NoteMeta(id, clean, folderId, stamp, stamp)
        let initBody = "# " + clean + "\n\n"
        writeAtomicFile(notePath(id), initBody)
        this.db.insertNote(n)
        scheduleIncrementalIndex(IndexedDoc(id, clean, initBody))
        return n
    }

    public func renameNote(id: String, title: String): Unit {
        let clean = title.trimAscii()
        if (clean.size == 0) {
            return
        }
        this.db.renameNote(id, clean, nowStamp())
        let body = readNoteContent(id)
        scheduleIncrementalIndex(IndexedDoc(id, clean, body))
    }

    public func moveNote(id: String, folderId: String): Unit {
        this.db.moveNote(id, folderId, nowStamp())
    }

    public func deleteNote(id: String): Unit {
        this.db.deleteNote(id)
        removeFileIfExists(notePath(id))
        removeDirRecursive(this.snapsDir + "/" + id)
        this.searchEngine.removeDoc(id)
    }

    // ==================== 正文读写与最多 5 份历史快照 ====================

    public func readNoteContent(id: String): String {
        return readTextFile(notePath(id))
    }

    /** 带损坏检测的安全读取，返回 (正文, 告警信息) */
    public func readNoteContentSafe(id: String): (String, String) {
        return readTextFileSafe(notePath(id))
    }

    /** 保存正文：校验笔记存在、写原子 .md、按需留快照（最多保留 5 份）、增量异步更新倒排索引 */
    public func saveNoteContent(id: String, content: String, recordSnapshot: Bool): Bool {
        let noteMeta = match (this.db.findNote(id)) {
            case Some(n) => n
            case None => throw Exception("找不到该笔记（可能已被删除），无法保存")
        }
        let old = readNoteContent(id)
        if (old == content) {
            return false
        }
        if (recordSnapshot && old.size > 0) {
            createSnapshot(id, old)
        }
        writeAtomicFile(notePath(id), content)
        this.db.touchNote(id, nowStamp())
        scheduleIncrementalIndex(IndexedDoc(noteMeta.id, noteMeta.title, content))
        return true
    }

    func createSnapshot(noteId: String, oldContent: String): Unit {
        let dir = this.snapsDir + "/" + noteId
        ensureDir(dir)
        let seqNo = nextSeq()
        let stamp = nowStamp()
        let fileName = safeFileName(stamp, 32) + "_" + seqNo.toString() + ".md"
        writeAtomicFile(dir + "/" + fileName, oldContent)

        let snapId = "s" + digitsOnly(stamp) + "_" + seqNo.toString()
        let size = Int64(oldContent.toArray().size)
        let summary = makeSummary(oldContent)
        this.db.insertSnapshot(SnapshotMeta(snapId, noteId, stamp, fileName, size, summary))

        // 严格最多保留 5 份历史快照：同步裁剪 SQLite 记录与磁盘文件
        let prunedFiles = this.db.pruneSnapshots(noteId, this.maxSnapshots)
        for (fn in prunedFiles) {
            removeFileIfExists(dir + "/" + fn)
        }
    }

    public func listSnapshots(noteId: String): ArrayList<SnapshotMeta> {
        return this.db.listSnapshots(noteId)
    }

    public func readSnapshotContent(noteId: String, fileName: String): String {
        let safeFn = safeFileName(fileName, 64)
        return readTextFile(this.snapsDir + "/" + noteId + "/" + safeFn)
    }

    public func restoreSnapshot(noteId: String, fileName: String): String {
        let content = readSnapshotContent(noteId, fileName)
        if (content.size > 0) {
            saveNoteContent(noteId, content, true)
        }
        return content
    }

    // ==================== 标签 ====================

    public func toggleTag(noteId: String, tag: String): Bool {
        let clean = tag.trimAscii()
        if (clean.size == 0) {
            return false
        }
        return this.db.toggleTag(noteId, clean)
    }

    public func listTags(): ArrayList<TagSummary> {
        return this.db.listTags()
    }

    // ==================== 解析、思维导图与双向同步 ====================

    public func previewHtml(md: String): String {
        return this.parser.toHtml(md)
    }

    /**
     * 获取思维导图节点与来源模式：
     * - mode = "custom"：存在用户自主修改并持久化在 SQLite mindmaps 表的独立导图（原文章正文未受改动）；
     * - mode = "auto"：纯文本文章通过本地 TF-IDF 引擎自动生成的结构导图；
     * - mode = "synced"：与结构化 Markdown 实时双向同步的导图。
     */
    public func buildMindMapWithMode(noteId: String): (ArrayList<MindNode>, String, String) {
        match (this.db.loadCustomMindMap(noteId)) {
            case Some(customMd) =>
                if (customMd.trimAscii().size > 0) {
                    let nodes = this.mindConv.fromAst(this.parser.parse(customMd), fallbackTitle: "")
                    return (nodes, "custom", customMd)
                }
            case None => ()
        }
        let md = readNoteContent(noteId)
        let title = match (this.db.findNote(noteId)) {
            case Some(n) => n.title
            case None => ""
        }
        let (nodes, autoAnalyzed) = this.mindConv.fromAstWithMeta(this.parser.parse(md), fallbackTitle: title)
        let mode = if (autoAnalyzed) { "auto" } else { "synced" }
        let outlineMd = if (autoAnalyzed) { this.mindConv.nodesToMarkdown(nodes) } else { md }
        return (nodes, mode, outlineMd)
    }

    public func buildMindMap(noteId: String): ArrayList<MindNode> {
        let (nodes, _, _) = buildMindMapWithMode(noteId)
        return nodes
    }

    /** 重置自定义导图：清除 SQLite 中的自定义导图草稿，重新从笔记原文生成 */
    public func resetCustomMindMap(noteId: String): (ArrayList<MindNode>, String, String) {
        this.db.deleteCustomMindMap(noteId)
        return buildMindMapWithMode(noteId)
    }

    /** 一键将当前思维导图（含自定义修改或 TF-IDF 分析结果）固化写入 Markdown 笔记正文（原文自动留存快照） */
    public func solidifyMindMap(noteId: String): (String, ArrayList<MindNode>) {
        let (nodes, _, _) = buildMindMapWithMode(noteId)
        let structuredMd = this.mindConv.nodesToMarkdown(nodes)
        this.db.deleteCustomMindMap(noteId)
        saveNoteContent(noteId, structuredMd, true)
        let newNodes = this.mindConv.fromAst(this.parser.parse(structuredMd), fallbackTitle: "")
        return (structuredMd, newNodes)
    }

    /**
     * 执行自主导图修改：
     * - 若当前笔记为纯文本自动分析导图或已处于自定义模式，修改结果持久化至 SQLite mindmaps 表，**不覆盖原始文章正文**；
     * - 若当前笔记为结构化 Markdown，修改直接双向同步回 Markdown 笔记正文。
     * 返回：(是否同步了正文, 最新笔记正文或自定义导图大纲, 模式, 最新节点列表)
     */
    public func mutateMindMap(noteId: String, action: MindAction): (Bool, String, String, ArrayList<MindNode>) {
        let (curNodes, mode, baseOutline) = buildMindMapWithMode(noteId)
        let title = match (this.db.findNote(noteId)) {
            case Some(n) => n.title
            case None => ""
        }

        if (mode == "auto" || mode == "custom") {
            let startMd = if (mode == "auto") { this.mindConv.nodesToMarkdown(curNodes) } else { baseOutline }
            let newCustomMd = this.mindConv.applyActionToMarkdown(startMd, action)
            this.db.saveCustomMindMap(noteId, newCustomMd, nowStamp())
            let newNodes = this.mindConv.fromAst(this.parser.parse(newCustomMd), fallbackTitle: title)
            return (false, newCustomMd, "custom", newNodes)
        }

        let oldMd = readNoteContent(noteId)
        let newMd = this.mindConv.applyActionToMarkdown(oldMd, action)
        saveNoteContent(noteId, newMd, true)
        let nodes = this.mindConv.fromAst(this.parser.parse(newMd), fallbackTitle: title)
        return (true, newMd, "synced", nodes)
    }

    /** 直接保存自定义导图大纲（用于自定义模式下的撤销/重做） */
    public func saveCustomMindMapOutline(noteId: String, outlineMd: String): ArrayList<MindNode> {
        this.db.saveCustomMindMap(noteId, outlineMd, nowStamp())
        return this.mindConv.fromAst(this.parser.parse(outlineMd), fallbackTitle: "")
    }

    // ==================== 倒排索引与后台协程 ====================

    public func triggerAsyncIndexRebuild(): Future<Unit> {
        this.searchEngine.markBuilding(true)
        return this.asyncRunner.submit("rebuild-inverted-index", { =>
            if (!this.closed) {
                rebuildIndexSync()
            }
        })
    }

    public func rebuildIndexSync(): IndexStats {
        if (this.closed) {
            return this.searchEngine.getStats()
        }
        let notes = this.db.listNotes()
        let docs = ArrayList<IndexedDoc>()
        for (n in notes) {
            docs.add(IndexedDoc(n.id, n.title, readNoteContent(n.id)))
        }
        let (stats, perDocPostings) = this.searchEngine.rebuildAll(docs)
        if (!this.closed) {
            for ((docId, postings) in perDocPostings) {
                this.db.replaceDocIndex(docId, postings)
            }
        }
        return stats
    }

    func scheduleIncrementalIndex(doc: IndexedDoc): Unit {
        this.asyncRunner.submit("incremental-index-" + doc.id, { =>
            let postings = this.searchEngine.upsertDoc(doc)
            this.db.replaceDocIndex(doc.id, postings)
        })
    }

    public func getIndexStats(): IndexStats {
        return this.searchEngine.getStats()
    }

    public func search(query: String, mode: String): ArrayList<SearchHit> {
        if (mode == "linear") {
            let notes = this.db.listNotes()
            let docs = ArrayList<IndexedDoc>()
            for (n in notes) {
                docs.add(IndexedDoc(n.id, n.title, readNoteContent(n.id)))
            }
            return this.searchEngine.searchLinear(query, docs)
        }
        return this.searchEngine.searchInverted(query)
    }

    public func runSearchBenchmark(docCount: Int64): BenchReport {
        return SearchEngine.runBenchmark(docCount)
    }

    // ==================== 设置 ====================

    public func loadSettings(): AppSettings {
        return this.db.loadSettings()
    }

    public func saveSettings(s: AppSettings): Unit {
        this.db.saveSettings(s)
    }

    func notePath(id: String): String {
        return this.notesDir + "/" + id + ".md"
    }
}
