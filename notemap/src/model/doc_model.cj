package notemap

import std.collection.*

/**
 * 数据模型层：文档、文件夹、快照与应用设置模型。
 */

/** 笔记元数据（正文独立保存为沙盒 .md 文件） */
public class NoteMeta {
    public var id: String
    public var title: String
    public var folderId: String
    public var createdAt: String
    public var updatedAt: String
    public var tags: ArrayList<String>

    public init(id: String, title: String, folderId: String, createdAt: String, updatedAt: String) {
        this.id = id
        this.title = title
        this.folderId = folderId
        this.createdAt = createdAt
        this.updatedAt = updatedAt
        this.tags = ArrayList<String>()
    }
}

/** 文件夹层级节点 */
public class FolderNode {
    public var id: String
    public var name: String
    public var parentId: String
    public var createdAt: String

    public init(id: String, name: String, parentId: String, createdAt: String) {
        this.id = id
        this.name = name
        this.parentId = parentId
        this.createdAt = createdAt
    }
}

/** 历史快照元数据（每篇文档最多保留 5 份） */
public class SnapshotMeta {
    public var id: String
    public var noteId: String
    public var stamp: String
    public var fileName: String
    public var size: Int64
    public var summary: String

    public init(id: String, noteId: String, stamp: String, fileName: String, size: Int64, summary: String) {
        this.id = id
        this.noteId = noteId
        this.stamp = stamp
        this.fileName = fileName
        this.size = size
        this.summary = summary
    }
}

/** 标签及其关联笔记计数 */
public class TagSummary {
    public var name: String
    public var count: Int64

    public init(name: String, count: Int64) {
        this.name = name
        this.count = count
    }
}

/** 应用外观与编辑器设置（持久化至 SQLite settings 表） */
public class AppSettings {
    public var theme: String            // "light" | "dark"
    public var editorFontSize: Int64    // 12..20
    public var previewFontSize: Int64   // 12..20
    public var lineHeight: Float64      // 1.4..2.2

    public init(theme: String, editorFontSize: Int64, previewFontSize: Int64, lineHeight: Float64) {
        this.theme = theme
        this.editorFontSize = editorFontSize
        this.previewFontSize = previewFontSize
        this.lineHeight = lineHeight
    }

    public static func defaults(): AppSettings {
        return AppSettings("light", 14, 15, 1.8)
    }
}
