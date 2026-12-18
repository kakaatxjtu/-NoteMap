# NoteMap 测试与性能压测报告

本报告记录 **NoteMap（Cangjie 1.0.5）** 在 Windows 本地环境下的自动化单元测试结果、100 / 500 / 1000 篇笔记规模的**倒排索引 vs 线性遍历**检索性能对比，以及真实磁盘 `.md` + SQLite 沙盒冷启动耗时实测数据（可直接用于课程结题报告与大赛答辩 PPT）。

---

## 一、测试环境

| 项目 | 参数 |
|---|---|
| 操作系统 | Windows 10/11 x64 |
| 编译器与运行时 | Cangjie Compiler `1.0.5 (cjnative)`，目标平台 `x86_64-w64-mingw32` |
| 本地数据库 | Windows 系统内置 `winsqlite3.dll`（SQLite `3.43.2`，WAL 模式） |
| 源码规模 | 16 个仓颉源文件（约 4,900 行）+ 1 个单元测试套件（500+ 行）+ 3 个离线前端资源 |
| 复现命令 | 单元测试：`.\test.ps1`；性能压测：`.\build\notemap.exe --bench 1000` |

---

## 二、自动化单元测试结果（`std.unittest`）

通过仓颉标准库 `std.unittest` + `std.unittest.testmacro` 编写 15 项自动化测试用例（见 `tests/notemap_test.cj`），覆盖全部核心算法、存储层、并发协程与边界容错场景。

- **执行结果**：**15 PASSED / 0 FAILED / 0 SKIPPED**（总耗时约 `462.8 ms`，零编译警告）

| # | 用例名称 | 测试模块 | 验证内容 | 状态 |
|---|---|---|---|---|
| 1 | `testParserAstBlocks` | Markdown 解析器 | 标题 H1–H6、加粗/斜体/删除线/代码/链接、嵌套列表、引用、代码块、分隔线 AST 构造 | PASS |
| 2 | `testParserHtmlAndXssSafety` | HTML 渲染器 | `<script>` 转义与 `javascript:` 恶意协议链接拦截（防 XSS） | PASS |
| 3 | `testMindMapConversionAndZeroOverlapLayout` | 思维导图布局 | AST 转层级树、同层任意节点纵坐标间距验证（零重叠） | PASS |
| 4 | `testMindMapMutationsBidirectionalSync` | 导图双向同步 | 新增子节点、重命名、拖拽重挂 Reparent、删除子树并同步 Markdown | PASS |
| 5 | `testPlainArticleAutoMindMap` | 纯文本智能成图 | 自动识别中文「一、/二、/1、」等章节与段落层次 | PASS |
| 6 | `testTfIdfSemanticClusteringOnEnglishArticle` | 统计 NLP 聚段 | 无标题英文长文自动提炼全局主题并按语义分枝 | PASS |
| 7 | `testGlobalNonAdjacentClusteringAndStemmingAndSolidify` | 词干/复合词/跨段聚类 | 英文词干归一、中文 2–4 字完整术语、非相邻段落跨段合并、一键固化为 Markdown 无损重读 | PASS |
| 8 | `testMindMapReorderPromoteDemoteAndCustomPersistence` | 导图自主编辑与保护 | 同级上移、升级、降级、新增根主题，自定义导图持久化至 SQLite 且原文一字未改 | PASS |
| 9 | `testSentenceDistillationConciseNotVerbatim` | 子句精炼压缩 | 过滤让步/背景从句，压缩中英文长句为简短要点（中文 ≤ 22 字、英文 ≤ 68 字符） | PASS |
| 10 | `testHybridTokenizer` | 混合分词器 | 英文小写词边界与中文 Unigram/Bi-gram 混合分词 | PASS |
| 11 | `testInvertedIndexRankingAndIncrementalUpdate` | 倒排检索引擎 | 标题加权排序、单文档增量更新 `upsertDoc`、删除后即时失效 | PASS |
| 12 | `testBenchmark100Notes` | 基准压测 | 100 篇仿真文档建索与倒排/线性双引擎召回校验 | PASS |
| 13 | `testSqlitePersistenceAndMaxFiveSnapshots` | SQLite 与 5 份快照 | `winsqlite3.dll` 建库、连续保存 7 次严格裁剪为 5 份并恢复、重启后设置与标签完整读回 | PASS |
| 14 | `testAsyncTaskRunnerCoroutine` | 协程异步调度 | `spawn` 后台协程执行与状态计数线程安全 | PASS |
| 15 | `testCorruptedFileGracefulRecovery` | 损坏文件容错 | 磁盘写入非法 UTF-8 字节 `[0xFF, 0xFE, 0x80]` 安全降级恢复并提示、缺失笔记抛出明确中文异常 | PASS |

---

## 三、性能对比实测（100 / 500 / 1000 篇笔记）

### 1. 全文检索：自研倒排索引 vs 线性遍历（25 组中英文/多词查询）

| 文档规模 | 词典词项数 | 内存倒排建索耗时 | 倒排检索总耗时（平均/次） | 线性遍历总耗时（平均/次） | 实测检索加速比 |
|---:|---:|---:|---:|---:|---:|
| **100 篇** | 1,160 | `197.61 ms` | `2.30 ms`（`0.09 ms`） | `30.01 ms`（`1.20 ms`） | **13.08x** |
| **500 篇** | 1,960 | `904.33 ms` | `9.92 ms`（`0.40 ms`） | `167.09 ms`（`6.68 ms`） | **16.85x** |
| **1000 篇** | 2,960 | `1,983.22 ms` | `24.55 ms`（`0.98 ms`） | `358.98 ms`（`14.36 ms`） | **14.62x** |

> **关键结论**：在 **1000 篇笔记** 规模下，自研倒排索引单次查询平均仅耗时 **`0.98 ms`**（亚毫秒级响应），较线性遍历（`14.36 ms`）提速 **14.62 倍**；且得益于中文单字 + 二元 Bi-gram 与多词相关性打分机制，检索召回覆盖面显著高于简单子串匹配。

### 2. 冷启动性能：真实磁盘 `.md` + SQLite 沙盒（100 / 500 / 1000 篇）

| 文档规模 | 异步冷启动（UI 立即可交互） | 加载全量文档树目录 | 后台全量读盘 + 建索 + SQLite 索引入库 |
|---:|---:|---:|---:|
| **100 篇** | `2.39 ms` | `2.66 ms` | `225.24 ms`（内存建索 `22.25 ms`） |
| **500 篇** | `2.81 ms` | `4.21 ms` | `3,038.89 ms`（内存建索 `118.29 ms`） |
| **1000 篇** | **`3.11 ms`** | **`5.76 ms`** | `8,698.12 ms`（内存建索 `299.33 ms`） |

> **关键结论**：借助仓颉原生 `spawn` 协程将全量建索与索引表落盘移至后台异步执行，即便本地积累了 **1000 篇笔记**，程序冷启动到界面可交互仍仅需 **`3.11 ms`**、文档树目录加载仅 **`5.76 ms`**，彻底避免主线程与界面卡顿；后续单篇编辑仅触发增量更新，毫秒级完成。

---

## 四、答辩现场实时演示压测方法

1. **网页端可视化压测**：打开 http://127.0.0.1:8777 → 点击顶部 **「检索压测」** → 选择 `100 / 300 / 500 / 1000 篇笔记` → 点击 **「运行压测」**，现场实时展示建索耗时、倒排 vs 线性柱状对比与加速比。
2. **命令行压测**：
   ```powershell
   .\build\notemap.exe --bench 1000
   ```
