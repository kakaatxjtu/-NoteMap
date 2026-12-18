package notemap

import std.convert.*

/**
 * NoteMap 入口程序。
 * 支持命令行参数：
 *   --lan            监听 0.0.0.0（局域网可访问），默认仅监听 127.0.0.1
 *   --port <端口>    自定义 HTTP 端口，默认 8777
 *   --data <目录>    自定义本地数据沙盒目录，默认 ./data
 *   --bench [篇数]   运行倒排索引 vs 线性遍历性能对比压测并退出（默认 100 篇）
 */
main(args: Array<String>) {
    var host = "127.0.0.1"
    var port: UInt16 = 8777
    var dataDir = "./data"
    var webDir = "./web"
    var lan = false
    var benchMode = false
    var benchCount: Int64 = 100

    var i: Int64 = 0
    while (i < args.size) {
        let a = args[i]
        if (a == "--lan") {
            lan = true
        } else if (a == "--port" && i + 1 < args.size) {
            match (UInt16.tryParse(args[i + 1])) {
                case Some(p) => port = p
                case None => ()
            }
            i += 1
        } else if (a == "--data" && i + 1 < args.size) {
            dataDir = args[i + 1]
            i += 1
        } else if (a == "--web" && i + 1 < args.size) {
            webDir = args[i + 1]
            i += 1
        } else if (a == "--bench") {
            benchMode = true
            if (i + 1 < args.size) {
                match (Int64.tryParse(args[i + 1])) {
                    case Some(c) =>
                        benchCount = c
                        i += 1
                    case None => ()
                }
            }
        } else {
            match (UInt16.tryParse(a)) {
                case Some(p) => port = p
                case None => ()
            }
        }
        i += 1
    }

    if (benchMode) {
        println("======================================================")
        println(" NoteMap 倒排索引 vs 线性扫描 性能对比压测 (Cangjie 1.0.5)")
        println("======================================================")
        let report = SearchEngine.runBenchmark(benchCount)
        println("测试文档数       : " + report.docCount.toString() + " 篇")
        println("词典词项总数     : " + report.termCount.toString() + " 个")
        println("查询样本数       : " + report.queryCount.toString() + " 条中英文/多词查询")
        println("倒排索引构建耗时 : " + formatMs(report.indexBuildMs) + " ms")
        println("------------------------------------------------------")
        println("倒排索引总耗时   : " + formatMs(report.invertedTotalMs) + " ms (平均 " + formatMs(report.invertedAvgMs) + " ms/次, 命中 " + report.invertedHits.toString() + ")")
        println("线性遍历总耗时   : " + formatMs(report.linearTotalMs) + " ms (平均 " + formatMs(report.linearAvgMs) + " ms/次, 命中 " + report.linearHits.toString() + ")")
        println("检索加速比       : " + formatMs(report.speedup) + "x")
        println("------------------------------------------------------")
        runColdStartupBench(benchCount)
        println("======================================================")
        return
    }

    if (lan) {
        host = "0.0.0.0"
    }

    let svc = DocService(dataDir, asyncInitIndex: true)

    println("======================================================")
    println(" NoteMap · 仓颉本地结构化笔记与思维导图工具")
    println("======================================================")
    println("运行引擎   : Cangjie 1.0.5 (cjnative) + SQLite " + sqliteVersion())
    println("数据沙盒   : " + dataDir + " (notemap.db + notes/*.md)")
    if (lan) {
        println("访问地址   : http://127.0.0.1:" + port.toString() + " (已开启 --lan 局域网监听)")
    } else {
        println("访问地址   : http://127.0.0.1:" + port.toString())
    }
    println("离线声明   : 纯本地运行，无外网请求，按 Ctrl+C 退出")
    println("======================================================")

    let server = HttpServer(host, port, svc, webDir)
    server.start()
}

/** 实测 N 篇真实磁盘 .md + SQLite 元数据下的冷启动耗时（UI 秒开不阻塞 + 后台协程建索耗时） */
private func runColdStartupBench(docCount: Int64): Unit {
    let tmpDir = "./build/bench_startup_" + digitsOnly(nowStamp())
    removeDirRecursive(tmpDir)
    ensureDir(tmpDir + "/notes")
    ensureDir(tmpDir + "/snapshots")
    let db = SqliteService(tmpDir + "/notemap.db")
    try {
        let stamp = nowStamp()
        for (i in 0..docCount) {
            let id = "bn_" + i.toString()
            let title = "压测笔记 #" + (i + 1).toString() + " 仓颉倒排索引与导图"
            db.insertNote(NoteMeta(id, title, "", stamp, stamp))
            writeTextFile(tmpDir + "/notes/" + id + ".md",
                "# " + title + "\n\n## 核心要点\n- 本地 SQLite 持久化与协程异步建索验证条目 " + i.toString() + "\n- 支持双栏预览、历史快照与思维导图自动布局。\n")
        }
    } finally {
        db.close()
    }

    // 1. 异步冷启动：测量主线程就绪耗时（界面即可响应，倒排索引在后台 spawn 协程构建）
    let tAsync0 = nowMillis()
    let svcAsync = DocService(tmpDir, asyncInitIndex: true)
    let uiReadyMs = nowMillis() - tAsync0
    let notesLoaded = svcAsync.listNotes().size
    let listNotesMs = nowMillis() - tAsync0
    svcAsync.close()

    // 2. 完整同步建索启动：测量全量扫描磁盘 + 构建内存倒排索引 + 写 SQLite 耗时
    let tFull0 = nowMillis()
    let svcFull = DocService(tmpDir, asyncInitIndex: false)
    let fullReadyMs = nowMillis() - tFull0
    let st = svcFull.getIndexStats()
    svcFull.close()

    removeDirRecursive(tmpDir)
    println("冷启动实测 (" + docCount.toString() + " 篇真实磁盘 .md + SQLite):")
    println("  异步冷启动(UI 可交互耗时) : " + formatMs(uiReadyMs) + " ms (加载 " + notesLoaded.toString() + " 篇目录耗时 " + formatMs(listNotesMs) + " ms)")
    println("  全量读盘+建索+入库总耗时  : " + formatMs(fullReadyMs) + " ms (内存建索 " + formatMs(st.buildMs) + " ms, 词项 " + st.termCount.toString() + ")")
}
