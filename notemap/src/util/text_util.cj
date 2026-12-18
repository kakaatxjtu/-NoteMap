package notemap

import std.collection.*
import std.time.*

/**
 * 基础工具层：UTF-8 字符串处理、HTML/JSON 转义、URL 编解码、时间戳与微秒计时。
 */

/** HTML 特殊字符转义（防 XSS） */
public func htmlEscape(s: String): String {
    let sb = StringBuilder()
    for (r in s.toRuneArray()) {
        if (r == r'&') {
            sb.append("&amp;")
        } else if (r == r'<') {
            sb.append("&lt;")
        } else if (r == r'>') {
            sb.append("&gt;")
        } else if (r == r'"') {
            sb.append("&quot;")
        } else if (r == r'\'') {
            sb.append("&#39;")
        } else {
            sb.append(r)
        }
    }
    return sb.toString()
}

/** 构造合法 JSON 字符串字面量（含首尾双引号） */
public func jsonStr(s: String): String {
    let sb = StringBuilder()
    sb.append("\"")
    for (r in s.toRuneArray()) {
        if (r == r'"') {
            sb.append("\\\"")
        } else if (r == r'\\') {
            sb.append("\\\\")
        } else if (r == r'\n') {
            sb.append("\\n")
        } else if (r == r'\r') {
            sb.append("\\r")
        } else if (r == r'\t') {
            sb.append("\\t")
        } else {
            let code = UInt32(r)
            if (code < 32) {
                sb.append(" ")
            } else {
                sb.append(r)
            }
        }
    }
    sb.append("\"")
    return sb.toString()
}

private func hexDigitVal(b: Int64): Int64 {
    if (b >= 48 && b <= 57) {
        return b - 48
    }
    if (b >= 65 && b <= 70) {
        return b - 55
    }
    if (b >= 97 && b <= 102) {
        return b - 87
    }
    return -1
}

/** UTF-8 安全的 URL 百分号解码（兼容 '+' -> 空格） */
public func urlDecode(s: String): String {
    let src = s.toArray()
    let out = ArrayList<Byte>()
    var i: Int64 = 0
    let n = src.size
    while (i < n) {
        let b = Int64(src[i])
        if (b == 37 && i + 2 < n) {
            let h1 = hexDigitVal(Int64(src[i + 1]))
            let h2 = hexDigitVal(Int64(src[i + 2]))
            if (h1 >= 0 && h2 >= 0) {
                out.add(UInt8(h1 * 16 + h2))
                i += 3
                continue
            }
        }
        if (b == 43) {
            out.add(32)
        } else {
            out.add(UInt8(b))
        }
        i += 1
    }
    return String.fromUtf8(out.toArray())
}

/** 解析 application/x-www-form-urlencoded 或 query string 中指定 key 的值 */
public func formGet(body: String, key: String): String {
    if (body.size == 0) {
        return ""
    }
    for (pair in body.split("&")) {
        if (pair.size == 0) {
            continue
        }
        match (pair.indexOf("=")) {
            case Some(pos) =>
                let k = urlDecode(pair[..pos])
                if (k == key) {
                    return urlDecode(pair[(pos + 1)..])
                }
            case None =>
                if (urlDecode(pair) == key) {
                    return ""
                }
        }
    }
    return ""
}

/** 当前 ISO 时间戳字符串 */
public func nowStamp(): String {
    return DateTime.now().toString()
}

/** 高精度当前时间（毫秒浮点，供性能计时与基准压测使用） */
public func nowMillis(): Float64 {
    return Float64(DateTime.now().toUnixTimeStamp().toNanoseconds()) / 1000000.0
}

/** 仅保留数字字符（用于生成文件名安全 ID） */
public func digitsOnly(s: String): String {
    let sb = StringBuilder()
    for (r in s.toRuneArray()) {
        if (r >= r'0' && r <= r'9') {
            sb.append(r)
        }
    }
    return sb.toString()
}

/** 将任意文本转换为安全的文件名片段（按 Rune 截断，避免切坏 UTF-8 字节） */
public func safeFileName(s: String, maxRunes: Int64): String {
    let sb = StringBuilder()
    var count: Int64 = 0
    for (r in s.toRuneArray()) {
        if (count >= maxRunes) {
            break
        }
        let bad = r == r'/' || r == r'\\' || r == r':' || r == r'*' || r == r'?' ||
            r == r'"' || r == r'<' || r == r'>' || r == r'|' || r == r'\n' || r == r'\r' || r == r'\t'
        if (bad) {
            sb.append("_")
        } else {
            sb.append(r)
        }
        count += 1
    }
    let out = sb.toString()
    if (out.size == 0) {
        return "item"
    }
    return out
}

/** 按 Rune 长度安全截断并追加省略号 */
public func truncateRunes(s: String, maxRunes: Int64): String {
    let runes = s.toRuneArray()
    if (runes.size <= maxRunes) {
        return s
    }
    let sb = StringBuilder()
    for (i in 0..maxRunes) {
        sb.append(runes[i])
    }
    sb.append("…")
    return sb.toString()
}

/** 去除行尾 \r */
public func stripCR(s: String): String {
    if (s.size == 0) {
        return s
    }
    let b = s.toArray()
    if (b[b.size - 1] == 13) {
        return s[..(s.size - 1)]
    }
    return s
}

/** 判断字节前缀 */
public func strStartsWith(s: String, prefix: String): Bool {
    let a = s.toArray()
    let b = prefix.toArray()
    if (a.size < b.size) {
        return false
    }
    for (i in 0..b.size) {
        if (a[i] != b[i]) {
            return false
        }
    }
    return true
}

/** 去除左侧空格与 Tab */
public func trimLeftSpace(s: String): String {
    let bytes = s.toArray()
    var i: Int64 = 0
    while (i < bytes.size && (bytes[i] == 32 || bytes[i] == 9)) {
        i += 1
    }
    return s[i..]
}

/** 生成简短文本摘要（用于历史快照预览） */
public func makeSummary(content: String): String {
    for (raw in content.split("\n")) {
        let line = trimLeftSpace(stripCR(raw)).trimAscii()
        if (line.size > 0) {
            return truncateRunes(line, 36)
        }
    }
    return "（空文档）"
}

/** 格式化保留 2 位小数的浮点数 */
public func formatMs(v: Float64): String {
    let scaled = Int64(v * 100.0 + 0.5)
    let intPart = scaled / 100
    let fracPart = scaled % 100
    let fracStr = if (fracPart < 10) { "0" + fracPart.toString() } else { fracPart.toString() }
    return intPart.toString() + "." + fracStr
}
