package notemap

import std.collection.*
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
public class NoteMapTestSuite {

    // ==================== 1. Markdown ADT 解析器测试 ====================

    @TestCase
    public func testParserAstBlocks() {
        let md = """
# 主标题
## 二级标题

这是一段包含**加粗**、*斜体*、~~删除线~~与 `code` 的正文，以及[仓颉链接](https://cangjie-lang.cn)。

- 无序项一
  - 嵌套子项
1. 有序项一
2. 有序项二

> 本地优先引用

```cangjie
let x = 42
```

---
"""
        let parser = MdParser()
        let ast = parser.parse(md)
        @Assert(ast.size == 8)

        match (ast[0]) {
            case BlockNode.Heading(lvl, inlines, _) =>
                @Assert(lvl == 1)
                @Assert(MdParser.inlineToPlain(inlines) == "主标题")
            case _ => @Assert(false)
        }
        match (ast[1]) {
            case BlockNode.Heading(lvl, _, _) => @Assert(lvl == 2)
            case _ => @Assert(false)
        }
        match (ast[3]) {
            case BlockNode.UnorderedList(items) =>
                @Assert(items.size == 2)
                @Assert(items[0].indent == 0)
                @Assert(items[1].indent == 1)
            case _ => @Assert(false)
        }
        match (ast[4]) {
            case BlockNode.OrderedList(items) => @Assert(items.size == 2)
            case _ => @Assert(false)
        }
        match (ast[6]) {
            case BlockNode.CodeBlock(lang, code, _) =>
                @Assert(lang == "cangjie")
                @Assert(code.contains("let x = 42"))
            case _ => @Assert(false)
        }
    }

    @TestCase
    public func testParserHtmlAndXssSafety() {
        let parser = MdParser()
        let md = "# <script>alert(1)</script>\n\n**加粗**与[恶意](javascript:alert(1))与`<a>`"
        let html = parser.toHtml(md)
        @Assert(!html.contains("<script>"))
        @Assert(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        @Assert(html.contains("<strong>加粗</strong>"))
        @Assert(!html.contains("javascript:alert"))
        @Assert(html.contains("<code>&lt;a&gt;</code>"))
    }

    // ==================== 2. 思维导图转换、布局与双向同步测试 ====================

    @TestCase
    public func testMindMapConversionAndZeroOverlapLayout() {
        let md = """
# 知识体系
## 仓颉基础
- 代数数据类型
- 协程并发
## 工程实践
- 倒排索引
- SQLite 持久化
"""
        let conv = MindConverter()
        let nodes = conv.fromMarkdown(md)
        @Assert(nodes.size == 7)
        @Assert(nodes[0].depth == 0)
        @Assert(nodes[0].childCount == 2)
        @Assert(nodes[1].parentId == nodes[0].id)
        @Assert(nodes[2].parentId == nodes[1].id)

        // 验证同层任意两节点纵坐标不重叠
        for (i in 0..nodes.size) {
            for (j in (i + 1)..nodes.size) {
                if (nodes[i].depth == nodes[j].depth) {
                    let dy = if (nodes[i].y > nodes[j].y) { nodes[i].y - nodes[j].y } else { nodes[j].y - nodes[i].y }
                    @Assert(dy >= 40.0)
                }
            }
        }
    }

    @TestCase
    public func testMindMapMutationsBidirectionalSync() {
        let conv = MindConverter()
        let md0 = "# 根节点\n## 分支A\n- 叶子1\n## 分支B\n"

        // 新增子节点
        let md1 = conv.applyActionToMarkdown(md0, MindAction.AddChild("m1", "叶子2"))
        let nodes1 = conv.fromMarkdown(md1)
        @Assert(nodes1.size == 5)
        @Assert(md1.contains("叶子2"))

        // 重命名节点
        let md2 = conv.applyActionToMarkdown(md1, MindAction.RenameNode("m1", "核心分支A"))
        @Assert(md2.contains("## 核心分支A"))

        // 拖拽重挂 Reparent：把 叶子1 移到 分支B 下
        let nodes2 = conv.fromMarkdown(md2)
        var leafId = ""
        var branchBId = ""
        for (n in nodes2) {
            if (n.text == "叶子1") { leafId = n.id }
            if (n.text == "分支B") { branchBId = n.id }
        }
        @Assert(leafId.size > 0 && branchBId.size > 0)
        let md3 = conv.applyActionToMarkdown(md2, MindAction.ReparentNode(leafId, branchBId))
        let nodes3 = conv.fromMarkdown(md3)
        var newParentOfLeaf = ""
        var newBranchBId = ""
        for (n in nodes3) {
            if (n.text == "分支B") { newBranchBId = n.id }
        }
        for (n in nodes3) {
            if (n.text == "叶子1") { newParentOfLeaf = n.parentId }
        }
        @Assert(newParentOfLeaf == newBranchBId)

        // 删除节点
        let md4 = conv.applyActionToMarkdown(md3, MindAction.DeleteNode(newBranchBId))
        @Assert(!md4.contains("分支B"))
        @Assert(!md4.contains("叶子1"))
    }

    @TestCase
    public func testPlainArticleAutoMindMap() {
        let conv = MindConverter()
        let plainArticle = """
人工智能发展趋势分析

一、核心技术演进
大模型参数规模持续优化。推理速度与端侧部署成本显著下降。多模态融合成为主流方向。

二、行业应用场景
1、办公与个人知识管理：自动整理结构化文档并辅助思考。
2、教育与科研辅助：提升资料检索和文献归纳效率。
"""
        let nodes = conv.fromMarkdown(plainArticle)
        @Assert(nodes.size >= 6)
        @Assert(nodes[0].depth == 0)
        @Assert(nodes[0].text == "人工智能发展趋势分析")
        // 验证「一、核心技术演进」与「二、行业应用场景」被自动识别为一级分支
        var foundSec1 = false
        var foundSec2 = false
        for (n in nodes) {
            if (n.text == "一、核心技术演进" && n.depth == 1) { foundSec1 = true }
            if (n.text == "二、行业应用场景" && n.depth == 1) { foundSec2 = true }
        }
        @Assert(foundSec1)
        @Assert(foundSec2)
    }

    @TestCase
    public func testTfIdfSemanticClusteringOnEnglishArticle() {
        let conv = MindConverter()
        let article = """
# 未命名笔记

While safety improvements might have been made to our streets in recent years, transport studies also show declines in pedestrian mobility, especially among young children. Walking to school has become less common across urban neighborhoods.

Urban planners emphasize that dedicated pedestrian lanes and slower traffic zones restore children's independent mobility. Safe streets encourage families to choose walking over private cars.

Meanwhile, renewable solar energy and battery storage grids are transforming municipal power generation. Clean electricity lowers carbon emissions and stabilizes peak industrial demand.
"""
        let nodes = conv.fromMarkdown(article, fallbackTitle: "未命名笔记")
        @Assert(nodes.size >= 6)
        // 验证根节点自动提炼出主题关键词（而不是死板保留「未命名笔记」）
        @Assert(nodes[0].text.contains("核心主题："))
        // 验证前两段关于 pedestrian/mobility/streets 的相近段落与第三段关于 solar/energy 的段落形成清晰分支
        var branchCount: Int64 = 0
        var hasEnergyBranch = false
        for (n in nodes) {
            if (n.depth == 1) {
                branchCount += 1
                let lower = n.text.toAsciiLower()
                if (lower.contains("solar") || lower.contains("energy") || lower.contains("battery") || lower.contains("electricity")) {
                    hasEnergyBranch = true
                }
            }
        }
        @Assert(branchCount >= 2)
        @Assert(hasEnergyBranch)
    }

    @TestCase
    public func testGlobalNonAdjacentClusteringAndStemmingAndSolidify() {
        // 1. 验证英文词干归一与中文复合短语提取
        @Assert(LocalTextAnalyzer.stemEnglish("streets") == "street")
        @Assert(LocalTextAnalyzer.stemEnglish("improvements") == "improve")
        let analyzer = LocalTextAnalyzer()
        let zhTerms = analyzer.extractContentTerms("人工智能技术正在推动倒排索引与思维导图的融合创新")
        @Assert(zhTerms.contains("人工智能"))
        @Assert(zhTerms.contains("倒排索引"))
        @Assert(zhTerms.contains("思维导图"))

        // 2. 验证跨非相邻段落全局聚类（第 1 段与第 3 段均谈论 ocean/coral/reef，第 2 段谈论 quantum/computing）
        let conv = MindConverter()
        let mixedArticle = """
Coral reef ecosystems across tropical oceans face warming temperatures. Marine coral conservation restores reef biodiversity.

Quantum computing processors rely on superconducting qubits and cryogenic cooling. Error correction codes stabilize quantum logic gates.

Protecting tropical coral reefs requires reducing ocean acidification and coastal pollution. Healthy reef habitats sustain marine fisheries.
"""
        let (nodes, autoAnalyzed) = conv.fromAstWithMeta(MdParser().parse(mixedArticle), fallbackTitle: "未命名笔记")
        @Assert(autoAnalyzed)
        var depth1Branches: Int64 = 0
        for (n in nodes) {
            if (n.depth == 1) { depth1Branches += 1 }
        }
        // 3 个段落因第 1 与第 3 段跨段聚类合并，应收敛为 2 个主题分支
        @Assert(depth1Branches == 2)

        // 3. 验证一键固化为标准 Markdown 后可无损重新解析
        let solidified = conv.nodesToMarkdown(nodes)
        @Assert(solidified.contains("# "))
        @Assert(solidified.contains("## "))
        @Assert(solidified.contains("- "))
        let (reparsed, autoAfter) = conv.fromAstWithMeta(MdParser().parse(solidified), fallbackTitle: "")
        @Assert(!autoAfter)
        @Assert(reparsed.size == nodes.size)
    }

    @TestCase
    public func testMindMapReorderPromoteDemoteAndCustomPersistence() {
        let conv = MindConverter()
        let md0 = "# 主根\n## 分支A\n- 项1\n- 项2\n## 分支B\n"

        // 同级上移：项2 移到 项1 前面
        let md1 = conv.applyActionToMarkdown(md0, MindAction.MoveUp("m3"))
        let n1 = conv.fromMarkdown(md1)
        @Assert(n1[2].text == "项2")
        @Assert(n1[3].text == "项1")

        // 提升层级：项2 提升为 分支A 的同级（depth 1）
        let md2 = conv.applyActionToMarkdown(md1, MindAction.PromoteNode("m2"))
        let n2 = conv.fromMarkdown(md2)
        var promotedDepth: Int64 = -1
        for (x in n2) {
            if (x.text == "项2") { promotedDepth = x.depth }
        }
        @Assert(promotedDepth == 1)

        // 降级：分支B 降级为上一个兄弟的子节点
        var bId = ""
        for (x in n2) {
            if (x.text == "分支B") { bId = x.id }
        }
        let md3 = conv.applyActionToMarkdown(md2, MindAction.DemoteNode(bId))
        let n3 = conv.fromMarkdown(md3)
        var demotedDepth: Int64 = -1
        for (x in n3) {
            if (x.text == "分支B") { demotedDepth = x.depth }
        }
        @Assert(demotedDepth == 2)

        // 验证纯文本文章自主修改导图后：自定义导图持久化至 SQLite，原文章正文完好保留！
        let tmpDir = "./build/test_custom_mm_" + digitsOnly(nowStamp())
        removeDirRecursive(tmpDir)
        let svc = DocService(tmpDir, asyncInitIndex: false)
        try {
            let note = svc.createNote("", "长文测试")
            let rawProse = "第一段谈论人工智能与大模型推理效率。端侧部署成本显著下降。\n\n第二段谈论操作系统虚拟内存与页表隔离机制。缓存命中率决定吞吐。"
            svc.saveNoteContent(note.id, rawProse, false)

            let (_, modeBefore, _) = svc.buildMindMapWithMode(note.id)
            @Assert(modeBefore == "auto")

            // 自主添加一个新主题节点
            let (syncedDoc, _, modeAfter, nodesAfter) = svc.mutateMindMap(note.id, MindAction.AddRoot("我的补充思考"))
            @Assert(!syncedDoc)
            @Assert(modeAfter == "custom")
            // 原文章正文一字未动！
            @Assert(svc.readNoteContent(note.id) == rawProse)
            var foundAdded = false
            for (x in nodesAfter) {
                if (x.text == "我的补充思考") { foundAdded = true }
            }
            @Assert(foundAdded)

            // 重置后恢复 auto 模式
            let (_, modeReset, _) = svc.resetCustomMindMap(note.id)
            @Assert(modeReset == "auto")
        } finally {
            svc.close()
            removeDirRecursive(tmpDir)
        }
    }

    @TestCase
    public func testSentenceDistillationConciseNotVerbatim() {
        let conv = MindConverter()
        let longEn = """
# 未命名笔记

While safety improvements might have been made to our streets in recent years, transport studies also show declines in pedestrian mobility, especially among young children.

Meanwhile, renewable solar energy and battery storage grids are transforming municipal power generation across coastal cities.
"""
        let (nodes, autoFlag) = conv.fromAstWithMeta(MdParser().parse(longEn), fallbackTitle: "未命名笔记")
        @Assert(autoFlag)
        // 验证每个要点叶子节点均经过子句精炼压缩，而非堆砌 170 字原文，且去掉了让步从句 "While safety improvements"
        var leafCount: Int64 = 0
        for (n in nodes) {
            if (n.depth >= 2) {
                leafCount += 1
                @Assert(n.text.toRuneArray().size <= 72)
                @Assert(!n.text.toAsciiLower().contains("while safety improvements"))
            }
        }
        @Assert(leafCount >= 2)

        // 验证中文长句精炼压缩（去掉「随着...」背景从句，保留简明核心要点 <= 24 字）
        let longZh = "随着大模型参数规模的持续优化，端侧推理速度大幅提升并且部署成本显著下降，使得多模态融合逐渐成为行业主流方向。\n\n与此同时，本地知识库工具强调离线隐私保护，通过倒排索引显著提升个人文档检索效率。"
        let (zhNodes, _) = conv.fromAstWithMeta(MdParser().parse(longZh), fallbackTitle: "未命名笔记")
        var zhLeafCount: Int64 = 0
        for (n in zhNodes) {
            if (n.depth >= 2) {
                zhLeafCount += 1
                @Assert(n.text.toRuneArray().size <= 24)
            }
        }
        @Assert(zhLeafCount >= 2)
    }

    // ==================== 3. 自研倒排索引检索引擎测试 ====================

    @TestCase
    public func testHybridTokenizer() {
        let tokens = SearchEngine.tokenize("Cangjie 仓颉语言 AST_123")
        @Assert(tokens.contains("cangjie"))
        @Assert(tokens.contains("ast_123"))
        @Assert(tokens.contains("仓"))
        @Assert(tokens.contains("仓颉"))
        @Assert(tokens.contains("语言"))
    }

    @TestCase
    public func testInvertedIndexRankingAndIncrementalUpdate() {
        let engine = SearchEngine()
        let docs = ArrayList<IndexedDoc>()
        docs.add(IndexedDoc("d1", "仓颉协程实践", "使用 spawn 协程异步构建倒排索引，提升性能。"))
        docs.add(IndexedDoc("d2", "日常随笔", "今天提到了协程，但主题是旅行日记。"))
        docs.add(IndexedDoc("d3", "Markdown 指南", "学习标题与列表语法。"))
        engine.rebuildAll(docs)

        // 标题命中权重应高于正文单次命中
        let hits = engine.searchInverted("协程")
        @Assert(hits.size == 2)
        @Assert(hits[0].noteId == "d1")
        @Assert(hits[0].score > hits[1].score)

        // 增量更新 d3 加入关键词 "倒排索引"
        engine.upsertDoc(IndexedDoc("d3", "倒排索引深入", "自研倒排索引支持中文二元分词。"))
        let hits2 = engine.searchInverted("倒排索引")
        @Assert(hits2.size == 2)
        @Assert(hits2[0].noteId == "d3")

        // 删除 d3 后不再命中
        engine.removeDoc("d3")
        let hits3 = engine.searchInverted("倒排索引")
        @Assert(hits3.size == 1)
        @Assert(hits3[0].noteId == "d1")
    }

    @TestCase
    public func testBenchmark100Notes() {
        let report = SearchEngine.runBenchmark(100)
        @Assert(report.docCount == 100)
        @Assert(report.termCount > 100)
        @Assert(report.invertedHits > 0)
        @Assert(report.linearHits > 0)
        @Assert(report.indexBuildMs >= 0.0)
    }

    // ==================== 4. SQLite 持久化、5份快照裁剪与设置测试 ====================

    @TestCase
    public func testSqlitePersistenceAndMaxFiveSnapshots() {
        let tmpDir = "./build/test_sandbox_" + digitsOnly(nowStamp())
        removeDirRecursive(tmpDir)
        let svc = DocService(tmpDir, asyncInitIndex: false)
        try {
            // 校验 SQLite 版本号正常读取
            @Assert(sqliteVersion() != "unknown")

            // 创建文件夹与笔记并打标签
            let folder = svc.createFolder("", "测试目录")
            let note = svc.createNote(folder.id, "快照测试文档")
            svc.toggleTag(note.id, "测试标签")

            // 连续修改保存 7 次，验证快照严格裁剪为最多 5 份
            for (k in 1..8) {
                svc.saveNoteContent(note.id, "# 第 " + k.toString() + " 版\n\n内容版本 " + k.toString(), true)
            }
            let snaps = svc.listSnapshots(note.id)
            @Assert(snaps.size == 5)

            // 恢复其中一份历史快照
            let targetSnap = snaps[2]
            let snapText = svc.readSnapshotContent(note.id, targetSnap.fileName)
            let restored = svc.restoreSnapshot(note.id, targetSnap.fileName)
            @Assert(restored == snapText)
            @Assert(svc.readNoteContent(note.id) == snapText)

            // 持久化设置：深色主题 + 自定义字号
            svc.saveSettings(AppSettings("dark", 16, 17, 2.0))
        } finally {
            svc.close()
        }

        // 重新打开同一数据库验证数据与设置完整持久化
        let svc2 = DocService(tmpDir, asyncInitIndex: false)
        try {
            let loadedSettings = svc2.loadSettings()
            @Assert(loadedSettings.theme == "dark")
            @Assert(loadedSettings.editorFontSize == 16)
            @Assert(loadedSettings.previewFontSize == 17)
            let tags = svc2.listTags()
            var hasTag = false
            for (t in tags) {
                if (t.name == "测试标签") { hasTag = true }
            }
            @Assert(hasTag)
        } finally {
            svc2.close()
            removeDirRecursive(tmpDir)
        }
    }

    // ==================== 5. 仓颉协程异步任务工具测试 ====================

    @TestCase
    public func testAsyncTaskRunnerCoroutine() {
        let runner = AsyncTaskRunner()
        let fut = runner.submit("unit-test-job", { =>
            var sum: Int64 = 0
            for (i in 1..101) {
                sum += i
            }
            @Assert(sum == 5050)
        })
        fut.get()
        @Assert(runner.getCompletedCount() == 1)
        @Assert(runner.getLastError() == "")
    }

    // ==================== 6. 损坏文件容错与缺失笔记异常测试 ====================

    @TestCase
    public func testCorruptedFileGracefulRecovery() {
        let tmpDir = "./build/test_corrupt_" + digitsOnly(nowStamp())
        removeDirRecursive(tmpDir)
        let svc = DocService(tmpDir, asyncInitIndex: false)
        try {
            let note = svc.createNote("", "损坏测试")
            // 往磁盘写入包含非法 UTF-8 字节序列的损坏数据
            let badPath = tmpDir + "/notes/" + note.id + ".md"
            let badBytes: Array<Byte> = [0xFF, 0xFE, 0x80, 0x23, 0x20, 0x4F, 0x4B]
            File.writeTo(badPath, badBytes)

            // 容错读取不应崩溃，应返回可读降级文本与中文告警提示
            let (recovered, warning) = svc.readNoteContentSafe(note.id)
            @Assert(warning.contains("损坏"))
            @Assert(recovered.contains("# OK"))

            // 对不存在的笔记 ID 执行保存应抛出明确中文异常
            var caughtMissing = false
            try {
                svc.saveNoteContent("not_exist_id_999", "hello", true)
            } catch (e: Exception) {
                caughtMissing = e.message.contains("找不到该笔记")
            }
            @Assert(caughtMissing)
        } finally {
            svc.close()
            removeDirRecursive(tmpDir)
        }
    }
}
