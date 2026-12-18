package notemap

import std.sync.*

/**
 * 协程工具层：封装仓颉原生 spawn 协程调度与并发安全任务计数。
 * 用于后台异步构建倒排索引、增量更新索引与非阻塞并发请求处理。
 */
public class AsyncTaskRunner {
    let mtx: Mutex = Mutex()
    var activeCount: Int64 = 0
    var completedCount: Int64 = 0
    var lastError: String = ""

    public init() {}

    /** 在独立仓颉协程中执行后台任务，自动捕获异常并维护状态计数 */
    public func submit(taskName: String, task: () -> Unit): Future<Unit> {
        synchronized(this.mtx) {
            this.activeCount += 1
        }
        return spawn {
            try {
                task()
            } catch (e: Exception) {
                synchronized(this.mtx) {
                    this.lastError = "[" + taskName + "] " + e.message
                }
                println("[AsyncTask] " + taskName + " error: " + e.message)
            } finally {
                synchronized(this.mtx) {
                    this.activeCount -= 1
                    this.completedCount += 1
                }
            }
        }
    }

    public func getActiveCount(): Int64 {
        synchronized(this.mtx) {
            return this.activeCount
        }
    }

    public func getCompletedCount(): Int64 {
        synchronized(this.mtx) {
            return this.completedCount
        }
    }

    public func getLastError(): String {
        synchronized(this.mtx) {
            return this.lastError
        }
    }
}
