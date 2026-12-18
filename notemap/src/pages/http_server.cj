package notemap

import std.collection.*
import std.convert.*
import std.fs.*
import std.net.*

/**
 * UI 表现层后端：基于仓颉原生协程 (spawn) 的并发本地 HTTP 服务。
 * 负责静态资源分发、全套 JSON API 路由与统一错误处理。
 */
public class HttpServer {
    let host: String
    let port: UInt16
    let svc: DocService
    let webDir: String

    public init(host: String, port: UInt16, svc: DocService, webDir: String) {
        this.host = host
        this.port = port
        this.svc = svc
        this.webDir = webDir
    }

    public func start(): Unit {
        let server = TcpServerSocket(bindAt: IPSocketAddress(this.host, this.port))
        server.bind()
        while (true) {
            let conn = server.accept()
            // 每个连接在独立仓颉协程中处理，杜绝单连接阻塞
            spawn {
                try {
                    handleConnection(conn)
                } catch (e: Exception) {
                    println("[HTTP] connection error: " + e.message)
                } finally {
                    try {
                        conn.close()
                    } catch (_: Exception) {
                        ()
                    }
                }
            }
        }
    }

    func handleConnection(conn: TcpSocket): Unit {
        let buf = ArrayList<Byte>()
        let chunk = Array<Byte>(8192, repeat: 0)
        var headerEnd: Int64 = -1

        while (headerEnd < 0) {
            let n = conn.read(chunk)
            if (n <= 0) {
                return
            }
            for (i in 0..n) {
                buf.add(chunk[i])
            }
            headerEnd = findHeaderEnd(buf)
            if (buf.size > 4194304) {
                sendResponse(conn, HttpResponse(413, "application/json; charset=utf-8", "{\"error\":\"payload too large\"}"))
                return
            }
        }

        let headBytes = Array<Byte>(headerEnd, repeat: 0)
        for (i in 0..headerEnd) {
            headBytes[i] = buf[i]
        }
        let head = String.fromUtf8(headBytes)
        let lines = head.split("\r\n")
        if (lines.size == 0) {
            return
        }
        let reqLine = lines[0].split(" ")
        if (reqLine.size < 2) {
            return
        }
        let method = reqLine[0]
        let target = reqLine[1]

        var contentLength: Int64 = 0
        for (i in 1..lines.size) {
            let ln = lines[i]
            if (startsWithAsciiLower(ln, "content-length:")) {
                match (ln.indexOf(":")) {
                    case Some(p) =>
                        match (Int64.tryParse(ln[(p + 1)..].trimAscii())) {
                            case Some(v) => contentLength = v
                            case None => ()
                        }
                    case None => ()
                }
            }
        }

        let bodyBuf = ArrayList<Byte>()
        var offset = headerEnd + 4
        while (offset < buf.size) {
            bodyBuf.add(buf[offset])
            offset += 1
        }
        while (bodyBuf.size < contentLength) {
            let n = conn.read(chunk)
            if (n <= 0) {
                break
            }
            for (i in 0..n) {
                bodyBuf.add(chunk[i])
            }
        }
        let body = String.fromUtf8(bodyBuf.toArray())

        var rawPath = target
        var query = ""
        match (target.indexOf("?")) {
            case Some(p) =>
                rawPath = target[..p]
                query = target[(p + 1)..]
            case None => ()
        }
        let path = urlDecode(rawPath)

        let resp = try {
            route(method, path, query, body)
        } catch (e: Exception) {
            jsonResp(500, "{\"error\":" + jsonStr(e.message) + "}")
        }
        sendResponse(conn, resp)
    }

    func route(method: String, path: String, query: String, body: String): HttpResponse {
        if (method == "GET") {
            if (path == "/" || path == "/index.html") {
                return staticFileResp(this.webDir + "/index.html", "text/html; charset=utf-8")
            }
            if (path == "/app.css") {
                return staticFileResp(this.webDir + "/app.css", "text/css; charset=utf-8")
            }
            if (path == "/app.js") {
                return staticFileResp(this.webDir + "/app.js", "application/javascript; charset=utf-8")
            }
            if (path == "/api/tree") {
                return jsonResp(200, buildTreeJson())
            }
            if (path == "/api/note") {
                let id = formGet(query, "id")
                match (this.svc.findNote(id)) {
                    case Some(_) => return jsonResp(200, buildNoteJson(id))
                    case None => return jsonResp(404, "{\"error\":\"找不到该笔记，可能已被删除或 ID 无效\"}")
                }
            }
            if (path == "/api/tags") {
                return jsonResp(200, buildTagsJson())
            }
            if (path == "/api/snapshots") {
                return jsonResp(200, buildSnapshotsJson(formGet(query, "id")))
            }
            if (path == "/api/snapshot/content") {
                let nid = formGet(query, "id")
                let fn = formGet(query, "file")
                let content = this.svc.readSnapshotContent(nid, fn)
                return jsonResp(200, "{\"content\":" + jsonStr(content) + "}")
            }
            if (path == "/api/mindmap") {
                let (nodes, mode, outlineMd) = this.svc.buildMindMapWithMode(formGet(query, "id"))
                let autoFlag = (mode == "auto").toString()
                return jsonResp(200, "{\"mode\":" + jsonStr(mode) + ",\"autoAnalyzed\":" + autoFlag +
                    ",\"outline\":" + jsonStr(outlineMd) + ",\"nodes\":" + mindNodesJson(nodes) + "}")
            }
            if (path == "/api/search") {
                let q = formGet(query, "q")
                let mode = formGet(query, "mode")
                let useMode = if (mode == "linear") { "linear" } else { "inverted" }
                let t0 = nowMillis()
                let hits = this.svc.search(q, useMode)
                let elapsed = nowMillis() - t0
                return jsonResp(200, buildSearchJson(hits, useMode, elapsed))
            }
            if (path == "/api/index/stats") {
                return jsonResp(200, buildIndexStatsJson(this.svc.getIndexStats()))
            }
            if (path == "/api/benchmark") {
                var count: Int64 = 100
                match (Int64.tryParse(formGet(query, "count"))) {
                    case Some(c) => count = c
                    case None => ()
                }
                let report = this.svc.runSearchBenchmark(count)
                return jsonResp(200, buildBenchJson(report))
            }
            if (path == "/api/settings") {
                return jsonResp(200, buildSettingsJson(this.svc.loadSettings()))
            }
        }

        if (method == "POST") {
            if (path == "/api/preview") {
                let html = this.svc.previewHtml(formGet(body, "content"))
                return jsonResp(200, "{\"html\":" + jsonStr(html) + "}")
            }
            if (path == "/api/save") {
                let id = formGet(body, "id")
                if (id.size == 0) {
                    return jsonResp(400, "{\"error\":\"missing note id\"}")
                }
                let changed = this.svc.saveNoteContent(id, formGet(body, "content"), true)
                return jsonResp(200, "{\"ok\":true,\"changed\":" + changed.toString() + "}")
            }
            if (path == "/api/note/new") {
                let n = this.svc.createNote(formGet(body, "folder"), formGet(body, "title"))
                return jsonResp(200, "{\"id\":" + jsonStr(n.id) + ",\"title\":" + jsonStr(n.title) + ",\"folder\":" + jsonStr(n.folderId) + "}")
            }
            if (path == "/api/note/rename") {
                this.svc.renameNote(formGet(body, "id"), formGet(body, "title"))
                return jsonResp(200, "{\"ok\":true}")
            }
            if (path == "/api/note/move") {
                this.svc.moveNote(formGet(body, "id"), formGet(body, "folder"))
                return jsonResp(200, "{\"ok\":true}")
            }
            if (path == "/api/note/delete") {
                this.svc.deleteNote(formGet(body, "id"))
                return jsonResp(200, "{\"ok\":true}")
            }
            if (path == "/api/folder/new") {
                let f = this.svc.createFolder(formGet(body, "parent"), formGet(body, "name"))
                return jsonResp(200, "{\"id\":" + jsonStr(f.id) + ",\"name\":" + jsonStr(f.name) + ",\"parent\":" + jsonStr(f.parentId) + "}")
            }
            if (path == "/api/folder/rename") {
                this.svc.renameFolder(formGet(body, "id"), formGet(body, "name"))
                return jsonResp(200, "{\"ok\":true}")
            }
            if (path == "/api/folder/delete") {
                this.svc.deleteFolder(formGet(body, "id"))
                return jsonResp(200, "{\"ok\":true}")
            }
            if (path == "/api/tag/toggle") {
                let added = this.svc.toggleTag(formGet(body, "id"), formGet(body, "tag"))
                return jsonResp(200, "{\"ok\":true,\"added\":" + added.toString() + "}")
            }
            if (path == "/api/snapshot/restore") {
                let content = this.svc.restoreSnapshot(formGet(body, "id"), formGet(body, "file"))
                return jsonResp(200, "{\"ok\":true,\"content\":" + jsonStr(content) + "}")
            }
            if (path == "/api/mindmap/solidify") {
                let noteId = formGet(body, "id")
                let (newMd, nodes) = this.svc.solidifyMindMap(noteId)
                return jsonResp(200, "{\"ok\":true,\"mode\":\"synced\",\"autoAnalyzed\":false,\"content\":" + jsonStr(newMd) +
                    ",\"outline\":" + jsonStr(newMd) + ",\"nodes\":" + mindNodesJson(nodes) + "}")
            }
            if (path == "/api/mindmap/reset") {
                let noteId = formGet(body, "id")
                let (nodes, mode, outlineMd) = this.svc.resetCustomMindMap(noteId)
                let autoFlag = (mode == "auto").toString()
                return jsonResp(200, "{\"ok\":true,\"mode\":" + jsonStr(mode) + ",\"autoAnalyzed\":" + autoFlag +
                    ",\"outline\":" + jsonStr(outlineMd) + ",\"nodes\":" + mindNodesJson(nodes) + "}")
            }
            if (path == "/api/mindmap/save_custom") {
                let noteId = formGet(body, "id")
                let outlineMd = formGet(body, "outline")
                let nodes = this.svc.saveCustomMindMapOutline(noteId, outlineMd)
                return jsonResp(200, "{\"ok\":true,\"mode\":\"custom\",\"outline\":" + jsonStr(outlineMd) +
                    ",\"nodes\":" + mindNodesJson(nodes) + "}")
            }
            if (path == "/api/mindmap/mutate") {
                let noteId = formGet(body, "id")
                let op = formGet(body, "op")
                let nodeId = formGet(body, "nodeId")
                let targetId = formGet(body, "targetId")
                let text = formGet(body, "text")
                let actionOpt: Option<MindAction> = if (op == "add_child") {
                    Some(MindAction.AddChild(nodeId, text))
                } else if (op == "add_sibling") {
                    Some(MindAction.AddSibling(nodeId, text))
                } else if (op == "add_root") {
                    Some(MindAction.AddRoot(text))
                } else if (op == "rename") {
                    Some(MindAction.RenameNode(nodeId, text))
                } else if (op == "delete") {
                    Some(MindAction.DeleteNode(nodeId))
                } else if (op == "reparent") {
                    Some(MindAction.ReparentNode(nodeId, targetId))
                } else if (op == "move_up") {
                    Some(MindAction.MoveUp(nodeId))
                } else if (op == "move_down") {
                    Some(MindAction.MoveDown(nodeId))
                } else if (op == "promote") {
                    Some(MindAction.PromoteNode(nodeId))
                } else if (op == "demote") {
                    Some(MindAction.DemoteNode(nodeId))
                } else {
                    None
                }
                match (actionOpt) {
                    case Some(act) =>
                        let (syncedDoc, outText, mode, nodes) = this.svc.mutateMindMap(noteId, act)
                        return jsonResp(200, "{\"ok\":true,\"syncedDoc\":" + syncedDoc.toString() +
                            ",\"mode\":" + jsonStr(mode) + ",\"content\":" + jsonStr(outText) +
                            ",\"outline\":" + jsonStr(outText) + ",\"nodes\":" + mindNodesJson(nodes) + "}")
                    case None =>
                        return jsonResp(400, "{\"error\":\"unknown mindmap op\"}")
                }
            }
            if (path == "/api/index/rebuild") {
                let stats = this.svc.rebuildIndexSync()
                return jsonResp(200, buildIndexStatsJson(stats))
            }
            if (path == "/api/settings") {
                let cur = this.svc.loadSettings()
                let theme = formGet(body, "theme")
                if (theme == "light" || theme == "dark") {
                    cur.theme = theme
                }
                match (Int64.tryParse(formGet(body, "editorFontSize"))) {
                    case Some(v) => if (v >= 12 && v <= 22) { cur.editorFontSize = v }
                    case None => ()
                }
                match (Int64.tryParse(formGet(body, "previewFontSize"))) {
                    case Some(v) => if (v >= 12 && v <= 22) { cur.previewFontSize = v }
                    case None => ()
                }
                match (Float64.tryParse(formGet(body, "lineHeight"))) {
                    case Some(v) => if (v >= 1.3 && v <= 2.4) { cur.lineHeight = v }
                    case None => ()
                }
                this.svc.saveSettings(cur)
                return jsonResp(200, buildSettingsJson(cur))
            }
        }

        return jsonResp(404, "{\"error\":\"not found\"}")
    }

    // ==================== JSON 序列化 ====================

    func buildTreeJson(): String {
        let sb = StringBuilder()
        sb.append("{\"sqliteVersion\":" + jsonStr(sqliteVersion()) + ",\"folders\":[")
        let folders = this.svc.listFolders()
        for (i in 0..folders.size) {
            if (i > 0) { sb.append(",") }
            let f = folders[i]
            sb.append("{\"id\":" + jsonStr(f.id) + ",\"name\":" + jsonStr(f.name) + ",\"parent\":" + jsonStr(f.parentId) + "}")
        }
        sb.append("],\"notes\":[")
        let notes = this.svc.listNotes()
        for (i in 0..notes.size) {
            if (i > 0) { sb.append(",") }
            let n = notes[i]
            sb.append("{\"id\":" + jsonStr(n.id) + ",\"title\":" + jsonStr(n.title) +
                ",\"folder\":" + jsonStr(n.folderId) + ",\"updated\":" + jsonStr(n.updatedAt) + ",\"tags\":[")
            for (j in 0..n.tags.size) {
                if (j > 0) { sb.append(",") }
                sb.append(jsonStr(n.tags[j]))
            }
            sb.append("]}")
        }
        sb.append("],\"tags\":")
        sb.append(tagsArrayJson(this.svc.listTags()))
        sb.append("}")
        return sb.toString()
    }

    func buildNoteJson(id: String): String {
        match (this.svc.findNote(id)) {
            case Some(n) =>
                let (content, warning) = this.svc.readNoteContentSafe(id)
                let sb = StringBuilder()
                sb.append("{\"id\":" + jsonStr(n.id) + ",\"title\":" + jsonStr(n.title) +
                    ",\"folder\":" + jsonStr(n.folderId) + ",\"created\":" + jsonStr(n.createdAt) +
                    ",\"updated\":" + jsonStr(n.updatedAt) + ",\"content\":" + jsonStr(content) +
                    ",\"warning\":" + jsonStr(warning) + ",\"tags\":[")
                for (j in 0..n.tags.size) {
                    if (j > 0) { sb.append(",") }
                    sb.append(jsonStr(n.tags[j]))
                }
                sb.append("]}")
                return sb.toString()
            case None =>
                return "{\"error\":\"找不到该笔记，可能已被删除\"}"
        }
    }

    func buildTagsJson(): String {
        return "{\"tags\":" + tagsArrayJson(this.svc.listTags()) + "}"
    }

    func tagsArrayJson(tags: ArrayList<TagSummary>): String {
        let sb = StringBuilder()
        sb.append("[")
        for (i in 0..tags.size) {
            if (i > 0) { sb.append(",") }
            sb.append("{\"name\":" + jsonStr(tags[i].name) + ",\"count\":" + tags[i].count.toString() + "}")
        }
        sb.append("]")
        return sb.toString()
    }

    func buildSnapshotsJson(noteId: String): String {
        let items = this.svc.listSnapshots(noteId)
        let sb = StringBuilder()
        sb.append("{\"maxKeep\":5,\"items\":[")
        for (i in 0..items.size) {
            if (i > 0) { sb.append(",") }
            let s = items[i]
            sb.append("{\"id\":" + jsonStr(s.id) + ",\"stamp\":" + jsonStr(s.stamp) +
                ",\"file\":" + jsonStr(s.fileName) + ",\"size\":" + s.size.toString() +
                ",\"summary\":" + jsonStr(s.summary) + "}")
        }
        sb.append("]}")
        return sb.toString()
    }

    func mindNodesJson(nodes: ArrayList<MindNode>): String {
        let sb = StringBuilder()
        sb.append("[")
        for (i in 0..nodes.size) {
            if (i > 0) { sb.append(",") }
            let m = nodes[i]
            sb.append("{\"id\":" + jsonStr(m.id) + ",\"text\":" + jsonStr(m.text) +
                ",\"parent\":" + jsonStr(m.parentId) + ",\"depth\":" + m.depth.toString() +
                ",\"line\":" + m.lineNo.toString() + ",\"kind\":" + jsonStr(m.kind) +
                ",\"level\":" + m.level.toString() + ",\"x\":" + formatMs(m.x) +
                ",\"y\":" + formatMs(m.y) + ",\"childCount\":" + m.childCount.toString() + "}")
        }
        sb.append("]")
        return sb.toString()
    }

    func buildSearchJson(hits: ArrayList<SearchHit>, mode: String, elapsedMs: Float64): String {
        let sb = StringBuilder()
        sb.append("{\"mode\":" + jsonStr(mode) + ",\"elapsedMs\":" + formatMs(elapsedMs) + ",\"hits\":[")
        for (i in 0..hits.size) {
            if (i > 0) { sb.append(",") }
            let h = hits[i]
            sb.append("{\"id\":" + jsonStr(h.noteId) + ",\"title\":" + jsonStr(h.title) +
                ",\"line\":" + h.lineNo.toString() + ",\"snippet\":" + jsonStr(h.snippet) +
                ",\"score\":" + formatMs(h.score) + ",\"terms\":[")
            for (j in 0..h.matchedTerms.size) {
                if (j > 0) { sb.append(",") }
                sb.append(jsonStr(h.matchedTerms[j]))
            }
            sb.append("]}")
        }
        sb.append("]}")
        return sb.toString()
    }

    func buildIndexStatsJson(s: IndexStats): String {
        return "{\"ready\":" + s.ready.toString() +
            ",\"building\":" + s.building.toString() +
            ",\"docCount\":" + s.docCount.toString() +
            ",\"termCount\":" + s.termCount.toString() +
            ",\"buildMs\":" + formatMs(s.buildMs) + "}"
    }

    func buildBenchJson(r: BenchReport): String {
        return "{\"docCount\":" + r.docCount.toString() +
            ",\"queryCount\":" + r.queryCount.toString() +
            ",\"termCount\":" + r.termCount.toString() +
            ",\"indexBuildMs\":" + formatMs(r.indexBuildMs) +
            ",\"invertedTotalMs\":" + formatMs(r.invertedTotalMs) +
            ",\"linearTotalMs\":" + formatMs(r.linearTotalMs) +
            ",\"invertedAvgMs\":" + formatMs(r.invertedAvgMs) +
            ",\"linearAvgMs\":" + formatMs(r.linearAvgMs) +
            ",\"speedup\":" + formatMs(r.speedup) +
            ",\"invertedHits\":" + r.invertedHits.toString() +
            ",\"linearHits\":" + r.linearHits.toString() + "}"
    }

    func buildSettingsJson(s: AppSettings): String {
        return "{\"theme\":" + jsonStr(s.theme) +
            ",\"editorFontSize\":" + s.editorFontSize.toString() +
            ",\"previewFontSize\":" + s.previewFontSize.toString() +
            ",\"lineHeight\":" + formatMs(s.lineHeight) + "}"
    }

    func staticFileResp(p: String, contentType: String): HttpResponse {
        if (!exists(p)) {
            return HttpResponse(404, "text/plain; charset=utf-8", "Missing static resource: " + p)
        }
        return HttpResponse(200, contentType, String.fromUtf8(File.readFrom(p)))
    }

    func jsonResp(status: Int64, body: String): HttpResponse {
        return HttpResponse(status, "application/json; charset=utf-8", body)
    }

    func sendResponse(conn: TcpSocket, resp: HttpResponse): Unit {
        let bodyBytes = resp.body.toArray()
        let head = "HTTP/1.1 " + resp.status.toString() + " " + httpStatusText(resp.status) + "\r\n" +
            "Content-Type: " + resp.contentType + "\r\n" +
            "Content-Length: " + bodyBytes.size.toString() + "\r\n" +
            "Cache-Control: no-store\r\n" +
            "Connection: close\r\n\r\n"
        conn.write(head.toArray())
        if (bodyBytes.size > 0) {
            conn.write(bodyBytes)
        }
    }
}

public class HttpResponse {
    public var status: Int64
    public var contentType: String
    public var body: String

    public init(status: Int64, contentType: String, body: String) {
        this.status = status
        this.contentType = contentType
        this.body = body
    }
}

private func httpStatusText(code: Int64): String {
    if (code == 200) { return "OK" }
    if (code == 400) { return "Bad Request" }
    if (code == 404) { return "Not Found" }
    if (code == 413) { return "Payload Too Large" }
    return "Internal Server Error"
}

private func findHeaderEnd(buf: ArrayList<Byte>): Int64 {
    let n = buf.size
    if (n < 4) {
        return -1
    }
    var i: Int64 = 0
    while (i + 3 < n) {
        if (buf[i] == 13 && buf[i + 1] == 10 && buf[i + 2] == 13 && buf[i + 3] == 10) {
            return i
        }
        i += 1
    }
    return -1
}

private func startsWithAsciiLower(s: String, prefix: String): Bool {
    if (s.size < prefix.size) {
        return false
    }
    return s[..prefix.size].toAsciiLower() == prefix
}
