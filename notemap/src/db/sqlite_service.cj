package notemap

import std.collection.*
import std.convert.*
import std.sync.*

/**
 * 存储层：NoteMap SQLite 持久化服务。
 * 管理 6 张表：folders、notes、note_tags、snapshots、inverted_index、settings。
 * 全方法均由内部 Mutex 串行保护，确保多协程并发访问数据库线程安全。
 */
public class SqliteService {
    let dbPath: String
    let db: SqliteDb
    let mtx: Mutex = Mutex()

    public init(dbPath: String) {
        this.dbPath = dbPath
        this.db = SqliteDb(dbPath)
        initSchema()
    }

    func initSchema(): Unit {
        synchronized(this.mtx) {
            this.db.exec("PRAGMA journal_mode=WAL;")
            this.db.exec("PRAGMA synchronous=NORMAL;")
            this.db.exec("PRAGMA foreign_keys=ON;")
            this.db.exec("""
                CREATE TABLE IF NOT EXISTS folders (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    parent_id TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS notes (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    folder_id TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS note_tags (
                    note_id TEXT NOT NULL,
                    tag TEXT NOT NULL,
                    PRIMARY KEY (note_id, tag)
                );
                CREATE TABLE IF NOT EXISTS snapshots (
                    id TEXT PRIMARY KEY,
                    note_id TEXT NOT NULL,
                    stamp TEXT NOT NULL,
                    file_name TEXT NOT NULL,
                    size INTEGER NOT NULL,
                    summary TEXT NOT NULL DEFAULT ''
                );
                CREATE TABLE IF NOT EXISTS inverted_index (
                    term TEXT NOT NULL,
                    note_id TEXT NOT NULL,
                    title_freq INTEGER NOT NULL,
                    body_freq INTEGER NOT NULL,
                    lines_csv TEXT NOT NULL,
                    PRIMARY KEY (term, note_id)
                );
                CREATE INDEX IF NOT EXISTS idx_snapshots_note ON snapshots(note_id, stamp DESC);
                CREATE INDEX IF NOT EXISTS idx_inv_term ON inverted_index(term);
                CREATE TABLE IF NOT EXISTS settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS mindmaps (
                    note_id TEXT PRIMARY KEY,
                    outline_md TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );
            """)
        }
    }

    public func close(): Unit {
        synchronized(this.mtx) {
            this.db.close()
        }
    }

    // ==================== 文件夹 ====================

    public func listFolders(): ArrayList<FolderNode> {
        synchronized(this.mtx) {
            let out = ArrayList<FolderNode>()
            let stmt = this.db.prepare("SELECT id, name, parent_id, created_at FROM folders ORDER BY created_at ASC, name ASC")
            try {
                while (stmt.step()) {
                    out.add(FolderNode(stmt.colText(0), stmt.colText(1), stmt.colText(2), stmt.colText(3)))
                }
            } finally {
                stmt.close()
            }
            return out
        }
    }

    public func insertFolder(f: FolderNode): Unit {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("INSERT INTO folders (id, name, parent_id, created_at) VALUES (?, ?, ?, ?)")
            try {
                stmt.bindText(1, f.id)
                stmt.bindText(2, f.name)
                stmt.bindText(3, f.parentId)
                stmt.bindText(4, f.createdAt)
                stmt.step()
            } finally {
                stmt.close()
            }
        }
    }

    public func renameFolder(id: String, name: String): Unit {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("UPDATE folders SET name = ? WHERE id = ?")
            try {
                stmt.bindText(1, name)
                stmt.bindText(2, id)
                stmt.step()
            } finally {
                stmt.close()
            }
        }
    }

    public func deleteFolder(id: String): Unit {
        synchronized(this.mtx) {
            this.db.exec("BEGIN TRANSACTION;")
            try {
                // 将下属子文件夹和笔记归入根目录
                let s1 = this.db.prepare("UPDATE folders SET parent_id = '' WHERE parent_id = ?")
                try {
                    s1.bindText(1, id)
                    s1.step()
                } finally {
                    s1.close()
                }
                let s2 = this.db.prepare("UPDATE notes SET folder_id = '' WHERE folder_id = ?")
                try {
                    s2.bindText(1, id)
                    s2.step()
                } finally {
                    s2.close()
                }
                let s3 = this.db.prepare("DELETE FROM folders WHERE id = ?")
                try {
                    s3.bindText(1, id)
                    s3.step()
                } finally {
                    s3.close()
                }
                this.db.exec("COMMIT;")
            } catch (e: Exception) {
                this.db.exec("ROLLBACK;")
                throw e
            }
        }
    }

    // ==================== 笔记 ====================

    public func listNotes(): ArrayList<NoteMeta> {
        synchronized(this.mtx) {
            let out = ArrayList<NoteMeta>()
            let byId = HashMap<String, NoteMeta>()
            let stmt = this.db.prepare("SELECT id, title, folder_id, created_at, updated_at FROM notes ORDER BY updated_at DESC")
            try {
                while (stmt.step()) {
                    let n = NoteMeta(stmt.colText(0), stmt.colText(1), stmt.colText(2), stmt.colText(3), stmt.colText(4))
                    out.add(n)
                    byId[n.id] = n
                }
            } finally {
                stmt.close()
            }
            let tstmt = this.db.prepare("SELECT note_id, tag FROM note_tags ORDER BY tag ASC")
            try {
                while (tstmt.step()) {
                    let nid = tstmt.colText(0)
                    let tag = tstmt.colText(1)
                    match (byId.get(nid)) {
                        case Some(n) => n.tags.add(tag)
                        case None => ()
                    }
                }
            } finally {
                tstmt.close()
            }
            return out
        }
    }

    public func findNote(id: String): Option<NoteMeta> {
        synchronized(this.mtx) {
            var found: Option<NoteMeta> = None
            let stmt = this.db.prepare("SELECT id, title, folder_id, created_at, updated_at FROM notes WHERE id = ?")
            try {
                stmt.bindText(1, id)
                if (stmt.step()) {
                    found = Some(NoteMeta(stmt.colText(0), stmt.colText(1), stmt.colText(2), stmt.colText(3), stmt.colText(4)))
                }
            } finally {
                stmt.close()
            }
            match (found) {
                case Some(n) =>
                    let tstmt = this.db.prepare("SELECT tag FROM note_tags WHERE note_id = ? ORDER BY tag ASC")
                    try {
                        tstmt.bindText(1, id)
                        while (tstmt.step()) {
                            n.tags.add(tstmt.colText(0))
                        }
                    } finally {
                        tstmt.close()
                    }
                    return Some(n)
                case None => return None
            }
        }
    }

    public func countNotes(): Int64 {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("SELECT COUNT(*) FROM notes")
            try {
                if (stmt.step()) {
                    return stmt.colInt64(0)
                }
                return 0
            } finally {
                stmt.close()
            }
        }
    }

    public func insertNote(n: NoteMeta): Unit {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("INSERT INTO notes (id, title, folder_id, created_at, updated_at) VALUES (?, ?, ?, ?, ?)")
            try {
                stmt.bindText(1, n.id)
                stmt.bindText(2, n.title)
                stmt.bindText(3, n.folderId)
                stmt.bindText(4, n.createdAt)
                stmt.bindText(5, n.updatedAt)
                stmt.step()
            } finally {
                stmt.close()
            }
        }
    }

    public func renameNote(id: String, title: String, updatedAt: String): Unit {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("UPDATE notes SET title = ?, updated_at = ? WHERE id = ?")
            try {
                stmt.bindText(1, title)
                stmt.bindText(2, updatedAt)
                stmt.bindText(3, id)
                stmt.step()
            } finally {
                stmt.close()
            }
        }
    }

    public func moveNote(id: String, folderId: String, updatedAt: String): Unit {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("UPDATE notes SET folder_id = ?, updated_at = ? WHERE id = ?")
            try {
                stmt.bindText(1, folderId)
                stmt.bindText(2, updatedAt)
                stmt.bindText(3, id)
                stmt.step()
            } finally {
                stmt.close()
            }
        }
    }

    public func touchNote(id: String, updatedAt: String): Unit {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("UPDATE notes SET updated_at = ? WHERE id = ?")
            try {
                stmt.bindText(1, updatedAt)
                stmt.bindText(2, id)
                stmt.step()
            } finally {
                stmt.close()
            }
        }
    }

    public func deleteNote(id: String): Unit {
        synchronized(this.mtx) {
            this.db.exec("BEGIN TRANSACTION;")
            try {
                let s1 = this.db.prepare("DELETE FROM note_tags WHERE note_id = ?")
                try { s1.bindText(1, id); s1.step() } finally { s1.close() }
                let s2 = this.db.prepare("DELETE FROM snapshots WHERE note_id = ?")
                try { s2.bindText(1, id); s2.step() } finally { s2.close() }
                let s3 = this.db.prepare("DELETE FROM inverted_index WHERE note_id = ?")
                try { s3.bindText(1, id); s3.step() } finally { s3.close() }
                let s3b = this.db.prepare("DELETE FROM mindmaps WHERE note_id = ?")
                try { s3b.bindText(1, id); s3b.step() } finally { s3b.close() }
                let s4 = this.db.prepare("DELETE FROM notes WHERE id = ?")
                try { s4.bindText(1, id); s4.step() } finally { s4.close() }
                this.db.exec("COMMIT;")
            } catch (e: Exception) {
                this.db.exec("ROLLBACK;")
                throw e
            }
        }
    }

    // ==================== 标签 ====================

    public func toggleTag(noteId: String, tag: String): Bool {
        synchronized(this.mtx) {
            var existsRow = false
            let chk = this.db.prepare("SELECT 1 FROM note_tags WHERE note_id = ? AND tag = ?")
            try {
                chk.bindText(1, noteId)
                chk.bindText(2, tag)
                existsRow = chk.step()
            } finally {
                chk.close()
            }
            if (existsRow) {
                let del = this.db.prepare("DELETE FROM note_tags WHERE note_id = ? AND tag = ?")
                try {
                    del.bindText(1, noteId)
                    del.bindText(2, tag)
                    del.step()
                } finally {
                    del.close()
                }
                return false
            } else {
                let ins = this.db.prepare("INSERT OR IGNORE INTO note_tags (note_id, tag) VALUES (?, ?)")
                try {
                    ins.bindText(1, noteId)
                    ins.bindText(2, tag)
                    ins.step()
                } finally {
                    ins.close()
                }
                return true
            }
        }
    }

    public func listTags(): ArrayList<TagSummary> {
        synchronized(this.mtx) {
            let out = ArrayList<TagSummary>()
            let stmt = this.db.prepare("SELECT tag, COUNT(*) AS cnt FROM note_tags GROUP BY tag ORDER BY cnt DESC, tag ASC")
            try {
                while (stmt.step()) {
                    out.add(TagSummary(stmt.colText(0), stmt.colInt64(1)))
                }
            } finally {
                stmt.close()
            }
            return out
        }
    }

    // ==================== 历史快照（保留最近 maxKeep 份） ====================

    public func insertSnapshot(snap: SnapshotMeta): Unit {
        synchronized(this.mtx) {
            let stmt = this.db.prepare(
                "INSERT INTO snapshots (id, note_id, stamp, file_name, size, summary) VALUES (?, ?, ?, ?, ?, ?)"
            )
            try {
                stmt.bindText(1, snap.id)
                stmt.bindText(2, snap.noteId)
                stmt.bindText(3, snap.stamp)
                stmt.bindText(4, snap.fileName)
                stmt.bindInt64(5, snap.size)
                stmt.bindText(6, snap.summary)
                stmt.step()
            } finally {
                stmt.close()
            }
        }
    }

    public func listSnapshots(noteId: String): ArrayList<SnapshotMeta> {
        synchronized(this.mtx) {
            let out = ArrayList<SnapshotMeta>()
            let stmt = this.db.prepare(
                "SELECT id, note_id, stamp, file_name, size, summary FROM snapshots WHERE note_id = ? ORDER BY stamp DESC"
            )
            try {
                stmt.bindText(1, noteId)
                while (stmt.step()) {
                    out.add(SnapshotMeta(
                        stmt.colText(0),
                        stmt.colText(1),
                        stmt.colText(2),
                        stmt.colText(3),
                        stmt.colInt64(4),
                        stmt.colText(5)
                    ))
                }
            } finally {
                stmt.close()
            }
            return out
        }
    }

    /** 裁剪超过 maxKeep（默认 5）份的旧快照记录，并返回被移除的快照文件名列表以便清理磁盘 */
    public func pruneSnapshots(noteId: String, maxKeep: Int64): ArrayList<String> {
        synchronized(this.mtx) {
            let all = ArrayList<SnapshotMeta>()
            let stmt = this.db.prepare(
                "SELECT id, note_id, stamp, file_name, size, summary FROM snapshots WHERE note_id = ? ORDER BY stamp DESC"
            )
            try {
                stmt.bindText(1, noteId)
                while (stmt.step()) {
                    all.add(SnapshotMeta(
                        stmt.colText(0),
                        stmt.colText(1),
                        stmt.colText(2),
                        stmt.colText(3),
                        stmt.colInt64(4),
                        stmt.colText(5)
                    ))
                }
            } finally {
                stmt.close()
            }
            let removedFiles = ArrayList<String>()
            if (all.size <= maxKeep) {
                return removedFiles
            }
            for (i in maxKeep..all.size) {
                let s = all[i]
                let del = this.db.prepare("DELETE FROM snapshots WHERE id = ?")
                try {
                    del.bindText(1, s.id)
                    del.step()
                } finally {
                    del.close()
                }
                removedFiles.add(s.fileName)
            }
            return removedFiles
        }
    }

    // ==================== 倒排索引元数据持久化 ====================

    public func replaceDocIndex(noteId: String, postings: ArrayList<(String, Posting)>): Unit {
        synchronized(this.mtx) {
            this.db.exec("BEGIN TRANSACTION;")
            try {
                let del = this.db.prepare("DELETE FROM inverted_index WHERE note_id = ?")
                try {
                    del.bindText(1, noteId)
                    del.step()
                } finally {
                    del.close()
                }
                for ((term, p) in postings) {
                    let ins = this.db.prepare(
                        "INSERT OR REPLACE INTO inverted_index (term, note_id, title_freq, body_freq, lines_csv) VALUES (?, ?, ?, ?, ?)"
                    )
                    try {
                        ins.bindText(1, term)
                        ins.bindText(2, p.noteId)
                        ins.bindInt64(3, p.titleFreq)
                        ins.bindInt64(4, p.bodyFreq)
                        ins.bindText(5, p.linesCsv())
                        ins.step()
                    } finally {
                        ins.close()
                    }
                }
                this.db.exec("COMMIT;")
            } catch (e: Exception) {
                this.db.exec("ROLLBACK;")
                throw e
            }
        }
    }

    public func deleteDocIndex(noteId: String): Unit {
        synchronized(this.mtx) {
            let del = this.db.prepare("DELETE FROM inverted_index WHERE note_id = ?")
            try {
                del.bindText(1, noteId)
                del.step()
            } finally {
                del.close()
            }
        }
    }

    public func countIndexedTerms(): Int64 {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("SELECT COUNT(DISTINCT term) FROM inverted_index")
            try {
                if (stmt.step()) {
                    return stmt.colInt64(0)
                }
                return 0
            } finally {
                stmt.close()
            }
        }
    }

    // ==================== 应用设置 ====================

    public func loadSettings(): AppSettings {
        synchronized(this.mtx) {
            let s = AppSettings.defaults()
            let stmt = this.db.prepare("SELECT key, value FROM settings")
            try {
                while (stmt.step()) {
                    let k = stmt.colText(0)
                    let v = stmt.colText(1)
                    if (k == "theme" && (v == "light" || v == "dark")) {
                        s.theme = v
                    } else if (k == "editorFontSize") {
                        match (Int64.tryParse(v)) {
                            case Some(n) => if (n >= 12 && n <= 22) { s.editorFontSize = n }
                            case None => ()
                        }
                    } else if (k == "previewFontSize") {
                        match (Int64.tryParse(v)) {
                            case Some(n) => if (n >= 12 && n <= 22) { s.previewFontSize = n }
                            case None => ()
                        }
                    } else if (k == "lineHeight") {
                        match (Float64.tryParse(v)) {
                            case Some(f) => if (f >= 1.3 && f <= 2.4) { s.lineHeight = f }
                            case None => ()
                        }
                    }
                }
            } finally {
                stmt.close()
            }
            return s
        }
    }

    public func saveSettings(s: AppSettings): Unit {
        synchronized(this.mtx) {
            this.db.exec("BEGIN TRANSACTION;")
            try {
                upsertSetting("theme", s.theme)
                upsertSetting("editorFontSize", s.editorFontSize.toString())
                upsertSetting("previewFontSize", s.previewFontSize.toString())
                upsertSetting("lineHeight", formatMs(s.lineHeight))
                this.db.exec("COMMIT;")
            } catch (e: Exception) {
                this.db.exec("ROLLBACK;")
                throw e
            }
        }
    }

    func upsertSetting(k: String, v: String): Unit {
        let stmt = this.db.prepare("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)")
        try {
            stmt.bindText(1, k)
            stmt.bindText(2, v)
            stmt.step()
        } finally {
            stmt.close()
        }
    }

    // ==================== 自定义思维导图持久化（保护纯文本原文不被覆盖） ====================

    public func loadCustomMindMap(noteId: String): Option<String> {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("SELECT outline_md FROM mindmaps WHERE note_id = ?")
            try {
                stmt.bindText(1, noteId)
                if (stmt.step()) {
                    return Some(stmt.colText(0))
                }
                return None
            } finally {
                stmt.close()
            }
        }
    }

    public func saveCustomMindMap(noteId: String, outlineMd: String, updatedAt: String): Unit {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("INSERT OR REPLACE INTO mindmaps (note_id, outline_md, updated_at) VALUES (?, ?, ?)")
            try {
                stmt.bindText(1, noteId)
                stmt.bindText(2, outlineMd)
                stmt.bindText(3, updatedAt)
                stmt.step()
            } finally {
                stmt.close()
            }
        }
    }

    public func deleteCustomMindMap(noteId: String): Unit {
        synchronized(this.mtx) {
            let stmt = this.db.prepare("DELETE FROM mindmaps WHERE note_id = ?")
            try {
                stmt.bindText(1, noteId)
                stmt.step()
            } finally {
                stmt.close()
            }
        }
    }
}
