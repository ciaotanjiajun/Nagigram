package im.rinagi.telegram_client

import android.app.Application

class NagigramApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        FirebaseBootstrap.ensureInitialized(this)
        NagigramNotifications.ensureChannel(this)
        NagigramCalls.initContext(this)
    }
}