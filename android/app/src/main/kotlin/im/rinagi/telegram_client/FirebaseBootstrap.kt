package im.rinagi.telegram_client

import android.content.Context
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import org.json.JSONObject
import java.io.File

/// 运行时解析 assets/google-services.json 并手动初始化 Firebase。
/// 这样未提供 Firebase 配置时仍可正常编译与使用其它功能；提供配置后重启即可启用 FCM。
object FirebaseBootstrap {
    @Volatile
    private var initialized = false

    fun ensureInitialized(context: Context): Boolean {
        if (initialized && FirebaseApp.getApps(context).isNotEmpty()) return true
        if (FirebaseApp.getApps(context).isNotEmpty()) {
            initialized = true
            return true
        }
        return try {
            val raw = readConfig(context) ?: return false
            val root = JSONObject(raw)
            val projectInfo = root.optJSONObject("project_info") ?: return false
            val clients = root.optJSONArray("client") ?: return false
            var client: JSONObject? = null
            for (i in 0 until clients.length()) {
                val c = clients.optJSONObject(i) ?: continue
                val pkg = c.optJSONObject("client_info")
                    ?.optJSONObject("android_client_info")
                    ?.optString("package_name")
                if (pkg == context.packageName) {
                    client = c
                    break
                }
            }
            if (client == null && clients.length() > 0) client = clients.optJSONObject(0)
            if (client == null) return false
            val appId = client.optJSONObject("client_info")
                ?.optString("mobilesdk_app_id")
                .orEmpty()
            val apiKey = client.optJSONArray("api_key")
                ?.optJSONObject(0)
                ?.optString("current_key")
                .orEmpty()
            val senderId = projectInfo.optString("project_number").orEmpty()
            val projectId = projectInfo.optString("project_id").orEmpty()
            val storage = projectInfo.optString("storage_bucket").orEmpty()
            if (appId.isEmpty() || apiKey.isEmpty() || senderId.isEmpty() || projectId.isEmpty()) {
                return false
            }
            val options = FirebaseOptions.Builder()
                .setApplicationId(appId)
                .setApiKey(apiKey)
                .setGcmSenderId(senderId)
                .setProjectId(projectId)
                .apply {
                    if (storage.isNotEmpty()) setStorageBucket(storage)
                }
                .build()
            FirebaseApp.initializeApp(context, options)
            initialized = true
            true
        } catch (_: Exception) {
            false
        }
    }

    /// 优先读取安装包内置配置，其次读取用户在应用内导入的配置。
    private fun readConfig(context: Context): String? {
        try {
            return context.assets.open("google-services.json")
                .bufferedReader(Charsets.UTF_8)
                .use { it.readText() }
        } catch (_: Exception) {
            // 安装包里没有配置时继续尝试应用目录里的导入文件。
        }
        return try {
            val file = File(context.filesDir, "google-services.json")
            if (file.exists()) file.readText(Charsets.UTF_8) else null
        } catch (_: Exception) {
            null
        }
    }

    fun saveImportedConfig(context: Context, raw: String): Boolean {
        return try {
            JSONObject(raw)
            File(context.filesDir, "google-services.json").writeText(raw, Charsets.UTF_8)
            initialized = false
            FirebaseApp.getApps(context).forEach { it.delete() }
            ensureInitialized(context)
        } catch (_: Exception) {
            false
        }
    }
}