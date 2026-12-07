package app.meetrec.recorder

import android.content.Context
import android.net.Uri

/** App settings in SharedPreferences. */
class Settings(ctx: Context) {
    private val p = ctx.getSharedPreferences("meetrec", Context.MODE_PRIVATE)

    var desktopUrl: String
        get() = p.getString("desktop_url", "").orEmpty()
        set(v) = p.edit().putString("desktop_url", v.trim().trimEnd('/')).apply()

    var token: String
        get() = p.getString("token", "").orEmpty()
        set(v) = p.edit().putString("token", v.trim()).apply()

    val paired get() = desktopUrl.isNotEmpty() && token.isNotEmpty()

    var audioSource: String
        get() = p.getString("audio_source", SOURCE_VOICE).orEmpty()
        set(v) = p.edit().putString("audio_source", v).apply()

    /** Days to keep audio on the phone after the desktop confirmed it. */
    var keepDays: Int
        get() = p.getInt("keep_days", 3)
        set(v) = p.edit().putInt("keep_days", v).apply()

    var lastSpeakers: Int
        get() = p.getInt("last_speakers", 0)
        set(v) = p.edit().putInt("last_speakers", v).apply()

    /** The recording in progress, so a restart after a kill knows what was lost. */
    var activeRecording: String?
        get() = p.getString("active_recording", null)
        set(v) {
            p.edit().putString("active_recording", v).commit()
        }

    fun unpair() = p.edit().remove("token").apply()

    companion object {
        const val SOURCE_VOICE = "voice_recognition"
        const val SOURCE_UNPROCESSED = "unprocessed"
        const val SOURCE_MIC = "mic"
    }
}

/** A pairing link from `meetrec phone pair`: meetrec://pair?url=...&token=... */
data class Pairing(val url: String, val token: String) {
    companion object {
        fun parse(text: String): Pairing? {
            val uri = runCatching { Uri.parse(text.trim()) }.getOrNull() ?: return null
            if (uri.scheme != "meetrec" || uri.host != "pair") return null
            val url = uri.getQueryParameter("url")?.trim()?.trimEnd('/') ?: return null
            val token = uri.getQueryParameter("token")?.trim() ?: return null
            if (!url.startsWith("http://") && !url.startsWith("https://")) return null
            if (token.length < 16) return null
            return Pairing(url, token)
        }
    }
}
