package im.rinagi.telegram_client

import android.content.Context
import android.util.Log
import java.io.File

/// 应用级 Java / Kotlin 未捕获异常记录器。
///
/// 由 NagigramApplication 在进程启动最早阶段安装，因此后台 FCM 推送进程
/// 即使没有启动 MainActivity，也能把异常写入应用私有目录 logs/crash.log。
object CrashLogger {
    @Volatile
    private var installed = false

    @Synchronized
    fun install(context: Context) {
        if (installed) return
        installed = true
        val appContext = context.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
            log(appContext, "uncaught:${thread.name}", throwable)
            try {
                previous?.uncaughtException(thread, throwable)
            } catch (_: Throwable) {
            }
        }
    }

    fun log(context: Context, source: String, throwable: Throwable) {
        try {
            val dir = File(File(context.filesDir, "Nagigram"), "logs")
            if (!dir.exists()) dir.mkdirs()
            val file = File(dir, "crash.log")
            if (file.exists() && file.length() > 512 * 1024) file.writeText("")
            val text = Log.getStackTraceString(throwable)
            val line = "[${System.currentTimeMillis()}] source=$source thread=${Thread.currentThread().name}\n$text\n"
            synchronized(this) {
                file.appendText(line)
            }
        } catch (_: Throwable) {
            // 记录日志本身失败时绝不能再影响消息接收或通知流程。
        }
    }
}
