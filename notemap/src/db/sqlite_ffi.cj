package notemap

import std.collection.*

/**
 * 存储层：基于仓颉 C FFI 对接 Windows 内置 winsqlite3.dll（SQLite 3.43+）。
 * 所有非托管 C 内存与句柄均封装在 SqliteDb / SqliteStmt 中成对释放，杜绝内存泄漏与野指针。
 */

const SQLITE_OK: Int32 = 0
const SQLITE_ROW: Int32 = 100
const SQLITE_DONE: Int32 = 101

foreign func sqlite3_libversion(): CString
foreign func sqlite3_open(filename: CString, ppDb: CPointer<CPointer<Unit>>): Int32
foreign func sqlite3_close(db: CPointer<Unit>): Int32
foreign func sqlite3_exec(
    db: CPointer<Unit>,
    sql: CString,
    callback: CPointer<Unit>,
    arg: CPointer<Unit>,
    errMsg: CPointer<CString>
): Int32
foreign func sqlite3_prepare_v2(
    db: CPointer<Unit>,
    sql: CString,
    nByte: Int32,
    ppStmt: CPointer<CPointer<Unit>>,
    pzTail: CPointer<CString>
): Int32
foreign func sqlite3_step(stmt: CPointer<Unit>): Int32
foreign func sqlite3_finalize(stmt: CPointer<Unit>): Int32
foreign func sqlite3_bind_text(
    stmt: CPointer<Unit>,
    index: Int32,
    value: CString,
    nByte: Int32,
    destructor: CPointer<Unit>
): Int32
foreign func sqlite3_bind_int64(stmt: CPointer<Unit>, index: Int32, value: Int64): Int32
foreign func sqlite3_column_text(stmt: CPointer<Unit>, col: Int32): CString
foreign func sqlite3_column_int64(stmt: CPointer<Unit>, col: Int32): Int64
foreign func sqlite3_errmsg(db: CPointer<Unit>): CString
foreign func sqlite3_free(ptr: CPointer<Unit>): Unit

/** 获取当前链接的 SQLite 版本号 */
public func sqliteVersion(): String {
    unsafe {
        let cs = sqlite3_libversion()
        if (cs.isNull()) {
            return "unknown"
        }
        return cs.toString()
    }
}

/** SQLite 预编译语句包装（支持安全参数绑定与自动释放绑定内存） */
public class SqliteStmt {
    var handle: CPointer<Unit>
    let dbHandle: CPointer<Unit>
    let boundCStrings: ArrayList<CString> = ArrayList<CString>()
    var closed: Bool = false

    public init(dbHandle: CPointer<Unit>, stmtHandle: CPointer<Unit>) {
        this.dbHandle = dbHandle
        this.handle = stmtHandle
    }

    /** 绑定 1-based 文本参数（生命周期由本对象托管，close 时统一释放） */
    public func bindText(idx: Int32, value: String): Unit {
        unsafe {
            let cs = LibC.mallocCString(value)
            this.boundCStrings.add(cs)
            // 传入 NULL (SQLITE_STATIC)，因为 cs 会在 finalize 之后才释放
            let rc = sqlite3_bind_text(this.handle, idx, cs, -1, CPointer<Unit>())
            if (rc != SQLITE_OK) {
                throw Exception("sqlite3_bind_text failed (rc=" + rc.toString() + "): " + dbErrMsg(this.dbHandle))
            }
        }
    }

    /** 绑定 1-based Int64 参数 */
    public func bindInt64(idx: Int32, value: Int64): Unit {
        unsafe {
            let rc = sqlite3_bind_int64(this.handle, idx, value)
            if (rc != SQLITE_OK) {
                throw Exception("sqlite3_bind_int64 failed (rc=" + rc.toString() + "): " + dbErrMsg(this.dbHandle))
            }
        }
    }

    /** 单步执行：返回 true 表示有结果行（SQLITE_ROW），false 表示结束（SQLITE_DONE） */
    public func step(): Bool {
        unsafe {
            let rc = sqlite3_step(this.handle)
            if (rc == SQLITE_ROW) {
                return true
            }
            if (rc == SQLITE_DONE) {
                return false
            }
            throw Exception("sqlite3_step failed (rc=" + rc.toString() + "): " + dbErrMsg(this.dbHandle))
        }
    }

    /** 读取 0-based 文本列 */
    public func colText(col: Int32): String {
        unsafe {
            let cs = sqlite3_column_text(this.handle, col)
            if (cs.isNull()) {
                return ""
            }
            return cs.toString()
        }
    }

    /** 读取 0-based Int64 列 */
    public func colInt64(col: Int32): Int64 {
        unsafe {
            return sqlite3_column_int64(this.handle, col)
        }
    }

    /** 释放语句句柄与所有绑定的 CString */
    public func close(): Unit {
        if (this.closed) {
            return
        }
        this.closed = true
        unsafe {
            if (!this.handle.isNull()) {
                sqlite3_finalize(this.handle)
                this.handle = CPointer<Unit>()
            }
            for (cs in this.boundCStrings) {
                LibC.free(cs)
            }
            this.boundCStrings.clear()
        }
    }
}

/** SQLite 数据库连接安全封装 */
public class SqliteDb {
    var handle: CPointer<Unit> = CPointer<Unit>()
    var opened: Bool = false

    public init(dbPath: String) {
        unsafe {
            let cPath = LibC.mallocCString(dbPath)
            let ppDb = LibC.malloc<CPointer<Unit>>(count: 1)
            try {
                ppDb.write(CPointer<Unit>())
                let rc = sqlite3_open(cPath, ppDb)
                this.handle = ppDb.read()
                if (rc != SQLITE_OK) {
                    let msg = dbErrMsg(this.handle)
                    if (!this.handle.isNull()) {
                        sqlite3_close(this.handle)
                        this.handle = CPointer<Unit>()
                    }
                    throw Exception("sqlite3_open failed: " + msg)
                }
                this.opened = true
            } finally {
                LibC.free(cPath)
                LibC.free(ppDb)
            }
        }
    }

    /** 执行无结果集的 DDL / PRAGMA / 事务语句 */
    public func exec(sql: String): Unit {
        unsafe {
            let cSql = LibC.mallocCString(sql)
            let ppErr = LibC.malloc<CString>(count: 1)
            try {
                ppErr.write(CString(CPointer<UInt8>()))
                let rc = sqlite3_exec(this.handle, cSql, CPointer<Unit>(), CPointer<Unit>(), ppErr)
                if (rc != SQLITE_OK) {
                    let errCs = ppErr.read()
                    var msg = dbErrMsg(this.handle)
                    if (!errCs.isNull()) {
                        msg = errCs.toString()
                        sqlite3_free(CPointer<Unit>(errCs.getChars()))
                    }
                    throw Exception("sqlite3_exec failed: " + msg)
                }
            } finally {
                LibC.free(cSql)
                LibC.free(ppErr)
            }
        }
    }

    /** 创建参数化预编译语句 */
    public func prepare(sql: String): SqliteStmt {
        unsafe {
            let cSql = LibC.mallocCString(sql)
            let ppStmt = LibC.malloc<CPointer<Unit>>(count: 1)
            try {
                ppStmt.write(CPointer<Unit>())
                let rc = sqlite3_prepare_v2(this.handle, cSql, -1, ppStmt, CPointer<CString>())
                if (rc != SQLITE_OK) {
                    throw Exception("sqlite3_prepare_v2 failed: " + dbErrMsg(this.handle) + " | SQL: " + sql)
                }
                return SqliteStmt(this.handle, ppStmt.read())
            } finally {
                LibC.free(cSql)
                LibC.free(ppStmt)
            }
        }
    }

    public func close(): Unit {
        if (!this.opened) {
            return
        }
        this.opened = false
        unsafe {
            if (!this.handle.isNull()) {
                sqlite3_close(this.handle)
                this.handle = CPointer<Unit>()
            }
        }
    }
}

private func dbErrMsg(db: CPointer<Unit>): String {
    unsafe {
        if (db.isNull()) {
            return "null db handle"
        }
        let cs = sqlite3_errmsg(db)
        if (cs.isNull()) {
            return "unknown sqlite error"
        }
        return cs.toString()
    }
}
