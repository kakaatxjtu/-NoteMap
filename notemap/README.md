# NoteMap · 本地结构化笔记与思维导图工具（仓颉版）

NoteMap 是一款基于 **仓颉语言（Cangjie 1.0.5）** 从零开发的本地优先结构化 Markdown 笔记与思维导图一体化工具。所有数据（原始 `.md` 文件、历史快照与 SQLite 数据库）均保存在本机沙盒目录，**不联网、不调用任何外部 API、零第三方二进制依赖**。

## 核心亮点与仓颉语言特性

- **代数数据类型（ADT）一树两用**：在 [ast_node.cj](src/model/ast_node.cj) 中用仓颉 `enum` 定义 `BlockNode` / `InlineNode` 抽象语法树，一次解析后分别通过模式匹配驱动**双栏实时 HTML 预览**与**思维导图结构转换**。
- **自研倒排索引全文检索**：在 [search_engine.cj](src/service/search_engine.cj) 中自研中英文混合分词器（英文词边界小写 + 中文 Unigram/Bi-gram）与倒排表，支持多关键词相关性排序、行号定位、SQLite 索引元数据持久化以及内置「倒排索引 vs 线性遍历」性能压测。
- **原生协程（`spawn`）与并发安全**：启动时后台协程异步构建倒排索引、保存时增量异步更新索引、HTTP 服务每连接独立协程并发处理，全程以 `Mutex` 保护共享状态与数据库连接。
- **真实 SQLite 持久化（C FFI）**：通过仓颉 `foreign func` 直接链接 Windows 内置 `winsqlite3.dll`（SQLite 3.43+），管理文件夹、笔记、标签、最多 5 份历史快照、倒排索引与外观设置 6 张表，正文以原子写 `.md` 独立存盘。
- **双向联动交互式思维导图**：支持画布滚轮缩放与拖拽平移、节点增删改并自动反向同步 Markdown、节点折叠展开、拖拽节点改变父子归属、点击节点定位源码行、离线导出 2× 高清 PNG。
- **深浅双主题与排版设置**：纸墨浅色 / 夜览深色双主题切换，源码字号、预览字号与行高实时调节并持久化到 SQLite。

## 四层目录结构

```text
d:\notemap\
├── cjpm.toml                    # 仓颉包配置
├── build.ps1                    # 一键编译主程序
├── test.ps1                     # 一键运行 std.unittest 单元测试
├── run.cmd                      # 双击启动
├── src/
│   ├── main.cj                  # 程序入口（支持 --port / --lan / --data / --bench）
│   ├── model/                   # 数据模型层（仓颉 ADT & 纯数据结构）
│   │   ├── ast_node.cj          # BlockNode / InlineNode ADT
│   │   ├── doc_model.cj         # NoteMeta / FolderNode / SnapshotMeta / AppSettings
│   │   ├── mind_node.cj         # MindNode / MindAction ADT
│   │   └── index_item.cj        # Posting / SearchHit / IndexStats / BenchReport
│   ├── db/                      # 存储层（SQLite C FFI + 沙盒原子写）
│   │   ├── sqlite_ffi.cj        # winsqlite3.dll C FFI 安全包装
│   │   ├── sqlite_service.cj    # SQLite 6 张业务表事务化 CRUD
│   │   └── file_store.cj        # .md 与快照原子读写
│   ├── util/                    # 基础工具层
│   │   ├── async_task.cj        # 仓颉 spawn 协程调度器
│   │   └── text_util.cj         # UTF-8 处理、JSON/HTML/URL 编解码、计时
│   ├── service/                 # 业务逻辑层（核心算法）
│   │   ├── md_parser.cj         # 自研 Markdown 解析器 + HTML 渲染器
│   │   ├── mind_converter.cj    # AST <-> 导图双向转换 + 横向自动布局
│   │   ├── search_engine.cj     # 自研倒排索引 + 相关性排序 + 压测
│   │   └── doc_service.cj       # 统一业务门面（含最多 5 份快照裁剪）
│   └── pages/                   # UI 表现层后端
│       └── http_server.cj       # 多协程本地 HTTP 服务与 REST API
├── tests/
│   └── notemap_test.cj          # std.unittest 单元测试套件
└── web/                         # UI 表现层前端（零外网依赖）
    ├── index.html
    ├── app.css
    └── app.js
```

## 文档与测试报告

- **完整用户手册**：[USER_MANUAL.md](USER_MANUAL.md)（环境安装、启动参数、全功能指南、快捷键速查与备份排错）
- **测试与性能压测报告**：[PERFORMANCE_REPORT.md](PERFORMANCE_REPORT.md)（15/15 单元测试结果 + 100/500/1000 篇冷启动与检索加速比实测）

## 快速构建、测试与运行

```powershell
# 1. 编译主程序
.\build.ps1

# 2. 运行全部单元测试（std.unittest，15 项用例）
.\test.ps1

# 3. 运行 1000 篇笔记倒排索引与冷启动性能对比压测
.\build\notemap.exe --bench 1000

# 4. 启动本地服务（默认 http://127.0.0.1:8777）
.\build\notemap.exe
```
