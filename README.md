# NoteMap · 基于仓颉语言的本地结构化笔记与思维导图工具

《仓颉语言程序设计》课程项目（第八组：马钰帛、李嘉宁；指导教师：谢涛）。

用华为仓颉（Cangjie 1.0.5）从零实现的纯本地 Markdown 笔记与思维导图一体化工具：
正文以 `.md` 存本地，元数据存 SQLite（通过 C FFI 直连系统内置 `winsqlite3.dll`），
不联网、不调用外部 API。

## 目录说明

| 路径 | 内容 |
|---|---|
| `notemap/` | 结题版源码（16 个仓颉源文件，约 5100 行）、测试、前端资源、构建脚本与文档 |
| `notemap/src/` | 五层结构：`model / db / util / service / pages` |
| `notemap/tests/` | 15 项 `std.unittest` 自动化单元测试 |
| `notemap/web/` | 离线前端（HTML / CSS / JS） |
| `结题/` | 结题答辩 PPT 与第 8 组结题资料包（报告、源码、文档、免安装包） |
| `NoteMap_开题报告*` / `NoteMap_中期*` | 开题与中期过程材料 |

## 运行

```powershell
cd notemap
./build.ps1                  # 编译（cjc + winsqlite3）
./test.ps1                   # 15 项单元测试
./build/notemap.exe          # 浏览器打开 http://127.0.0.1:8777
./build/notemap.exe --lan    # 局域网共享
./build/notemap.exe --bench 1000   # 千篇文档性能压测
```

## 主要功能

- 多级文档树与标签管理（支持 OR / AND 标签筛选）
- 自研 Markdown ADT 语法树解析与双栏实时预览（HTML 转义 + XSS 防护）
- 交互式思维导图：三种布局、拖拽/折叠/缩放、节点编辑、导图与 Markdown 双向同步、导出 SVG / PNG
- 纯文本长文离线智能成图（TF-IDF 聚段、TextRank 排序、子句压缩），原文不被破坏
- 中英文混合分词倒排索引全文检索 + 后台协程异步建索
- SQLite 7 张业务表 + `.md` 原子写 + 最多 5 份历史快照可回滚
- 深浅主题、字号/行高设置
- 15 项自动化测试全部通过（15/15）

## 文档

结题报告与用户手册见 `结题/` 目录及 `notemap/USER_MANUAL.md`、`notemap/FEATURE_LIST.md`、
`notemap/PERFORMANCE_REPORT.md`。
