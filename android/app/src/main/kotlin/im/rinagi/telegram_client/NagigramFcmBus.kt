package im.rinagi.telegram_client

/// 同一进程内把 FCM Token 刷新事件转给正在运行的 Flutter 页面。
object NagigramFcmBus {
    @Volatile
    var listener: ((String) -> Unit)? = null

    @Volatile
    private var pendingToken: String? = null

    fun publishToken(token: String) {
        if (token.isBlank()) return
        pendingToken = token
        listener?.invoke(token)
    }

    fun consumePendingToken(): String? {
        val token = pendingToken
        pendingToken = null
        return token
    }
}