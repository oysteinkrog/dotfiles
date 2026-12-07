package app.meetrec.recorder

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager

class MeetrecApp : Application() {
    override fun onCreate() {
        super.onCreate()
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannels(
            listOf(
                NotificationChannel(CHANNEL_RECORDING, "Recording", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while a meeting is being recorded"
                    setShowBadge(false)
                },
                NotificationChannel(CHANNEL_UPLOAD, "Upload", NotificationManager.IMPORTANCE_MIN).apply {
                    description = "Shown while recordings are sent to the desktop"
                    setShowBadge(false)
                },
                NotificationChannel(CHANNEL_ALERTS, "Problems", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "A recording stopped early, or the desktop needs pairing again"
                },
            ),
        )
        // Finish anything a killed process left, then make sure it gets uploaded.
        Thread {
            val fixed = Store.recover(this)
            if (fixed.isNotEmpty()) {
                RecorderState.update { it.copy(lastStopReason = "A recording was cut short when the phone stopped the app. The audio up to then is saved.") }
            }
            Uploads.schedulePeriodic(this)
            Uploads.kick(this)
        }.start()
    }

    companion object {
        const val CHANNEL_RECORDING = "recording"
        const val CHANNEL_UPLOAD = "upload"
        const val CHANNEL_ALERTS = "alerts"
    }
}
