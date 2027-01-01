package im.rinagi.telegram_client

import android.app.Application

class NagigramApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        CrashLogger.install(this)
        try {
            FirebaseBootstrap.ensureInitialized(this)
        } catch (t: Throwable) {
            CrashLogger.log(this, "firebase_init", t)
        }
        try {
            NagigramNotifications.ensureChannel(this)
        } catch (t: Throwable) {
            CrashLogger.log(this, "notification_channel", t)
        }
    }
}