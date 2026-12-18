package notemap

import std.collection.*
import std.fs.*

/**
 * 存储层：沙盒文件与目录的原子读写与损坏文件容错工具。
 * 原始 Markdown 笔记以独立 .md 文件存放在 data/notes/，快照存放在 data/snapshots/<noteId>/。
 */

public func ensureDir(p: String): Unit {
    if (!exists(p)) {
        Directory.create(p, recursive: true)
    }
}

public func pathExists(p: String): Bool {
    return exists(p)
}

/**
 * 带损坏容错的 UTF-8 文本读取：
 * 返回 (文本内容, 告警信息)。
 * - 正常读取时告警信息为空字符串；
 * - 若磁盘文件被外部破坏含非法 UTF-8 字节，不崩溃，自动提取可识别文本并返回中文修复指引。
 */
public func readTextFileSafe(p: String): (String, String) {
    if (!exists(p)) {
        return ("", "未在磁盘找到对应的 .md 正文文件，可尝试从「历史快照」恢复。")
    }
    let raw = try {
        File.readFrom(p)
    } catch (e: Exception) {
        return ("", "读取本地文件失败（可能权限受限或被其他程序占用）：" + e.message)
    }
    try {
        return (String.fromUtf8(raw), "")
    } catch (_: Exception) {
        // 容错恢复：逐字节过滤非法字节并保留可读 ASCII/换行内容，防止程序崩溃
        let recovered = ArrayList<Byte>()
        for (b in raw) {
            if (b == 9 || b == 10 || b == 13 || (b >= 32 && b <= 126)) {
                recovered.add(b)
            }
        }
        let text = try {
            String.fromUtf8(recovered.toArray())
        } catch (_: Exception) {
            ""
        }
        return (text, "检测到该笔记文件可能已损坏或包含非法 UTF-8 编码，已启用安全降级读取；建议点击右上角「历史快照」恢复最近完好版本。")
    }
}

public func readTextFile(p: String): String {
    if (!exists(p)) {
        return ""
    }
    let (content, _) = readTextFileSafe(p)
    return content
}

public func writeTextFile(p: String, content: String): Unit {
    File.writeTo(p, content.toArray())
}

/** 原子写：先落盘 .tmp 临时文件再覆盖重命名，避免写入中断损坏原始笔记 */
public func writeAtomicFile(p: String, content: String): Unit {
    let tmp = p + ".tmp"
    File.writeTo(tmp, content.toArray())
    if (exists(p)) {
        remove(p)
    }
    rename(Path(tmp), to: Path(p), overwrite: true)
}

public func removeFileIfExists(p: String): Unit {
    if (exists(p)) {
        remove(p)
    }
}

public func listDirNames(p: String): ArrayList<String> {
    let out = ArrayList<String>()
    if (!exists(p)) {
        return out
    }
    for (entry in Directory.readFrom(p)) {
        out.add(entry.name)
    }
    return out
}

public func removeDirRecursive(p: String): Unit {
    if (!exists(p)) {
        return
    }
    remove(p, recursive: true)
}
