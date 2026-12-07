package app.meetrec.recorder

import android.app.NotificationManager
import android.content.Context
import android.content.pm.ServiceInfo
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.UnknownServiceException
import java.util.concurrent.TimeUnit

/** An answer from the desktop that is not 2xx. */
class HttpError(val code: Int, val body: String) : IOException("HTTP $code: $body")

/** Talks to meetrec-inbox on the desktop. Plain HTTP inside the tailnet. */
class DesktopClient(private val base: String, private val token: String) {
    private fun open(path: String, method: String): HttpURLConnection {
        val c = URL(base + path).openConnection() as HttpURLConnection
        c.requestMethod = method
        c.connectTimeout = 10_000
        c.readTimeout = 60_000
        c.setRequestProperty("Authorization", "Bearer $token")
        c.setRequestProperty("Accept", "application/json")
        return c
    }

    private fun answer(c: HttpURLConnection): JSONObject {
        try {
            val code = c.responseCode
            val stream = if (code in 200..299) c.inputStream else c.errorStream
            val text = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (code !in 200..299) {
                val msg = runCatching { JSONObject(text).optString("error") }.getOrNull().orEmpty()
                throw HttpError(code, msg.ifEmpty { text.take(200) })
            }
            return if (text.isBlank()) JSONObject() else JSONObject(text)
        } finally {
            c.disconnect()
        }
    }

    fun ping(): JSONObject = answer(open("/v1/ping", "GET"))

    fun state(id: String): JSONObject = answer(open("/v1/recordings/$id", "GET"))

    fun putChunk(id: String, index: Int, file: File, sha: String): JSONObject {
        val c = open("/v1/recordings/$id/chunks/$index", "PUT")
        c.doOutput = true
        c.setRequestProperty("Content-Type", "audio/wav")
        c.setRequestProperty("X-Sha256", sha)
        c.setFixedLengthStreamingMode(file.length())
        c.outputStream.use { out -> file.inputStream().use { it.copyTo(out, 64 * 1024) } }
        return answer(c)
    }

    fun complete(id: String, manifest: JSONObject): JSONObject {
        val c = open("/v1/recordings/$id/complete", "POST")
        val body = manifest.toString().toByteArray()
        c.doOutput = true
        c.setRequestProperty("Content-Type", "application/json")
        c.setFixedLengthStreamingMode(body.size)
        c.outputStream.use { it.write(body) }
        return answer(c)
    }

    companion object {
        /** A short sentence for the screen about why the desktop could not be reached. */
        fun explain(e: Throwable): String = when (e) {
            is HttpError -> when (e.code) {
                401 -> "The desktop does not know this phone. Pair again."
                507 -> "The desktop disk is nearly full."
                else -> "The desktop answered ${e.code}: ${e.body}"
            }
            is UnknownServiceException ->
                "This desktop address is not allowed for plain HTTP. Add it to meetrec.cleartextHosts and rebuild the app."
            is java.net.SocketTimeoutException -> "The desktop did not answer. Is it awake and on the tailnet?"
            is java.net.ConnectException -> "Cannot reach the desktop. Is Tailscale on, and is the desktop awake?"
            is java.net.UnknownHostException -> "Cannot find the desktop. Is Tailscale on?"
            else -> e.message ?: e.javaClass.simpleName
        }
    }
}

/** Schedules uploads. Every path ends in [UploadWorker]. */
object Uploads {
    private const val NOW = "upload"
    private const val PERIODIC = "upload-periodic"

    private val constraints = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

    private fun request(expedited: Boolean) = OneTimeWorkRequestBuilder<UploadWorker>()
        .setConstraints(constraints)
        .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
        .apply { if (expedited) setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST) }
        .build()

    /** A chunk was saved: upload it soon, unless an upload is already queued. */
    fun kick(ctx: Context) {
        WorkManager.getInstance(ctx).enqueueUniqueWork(NOW, ExistingWorkPolicy.KEEP, request(false))
    }

    /**
     * Upload now. [replace] cancels a retry that waits out its backoff (the "Sync now"
     * button); otherwise the request runs after the current one.
     */
    fun syncNow(ctx: Context, replace: Boolean = true) {
        WorkManager.getInstance(ctx).enqueueUniqueWork(
            NOW,
            if (replace) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.APPEND_OR_REPLACE,
            request(true),
        )
    }

    /** A sweep every 15 minutes catches anything a failed or skipped run left behind. */
    fun schedulePeriodic(ctx: Context) {
        WorkManager.getInstance(ctx).enqueueUniquePeriodicWork(
            PERIODIC,
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<UploadWorker>(15, TimeUnit.MINUTES).setConstraints(constraints).build(),
        )
    }
}

class UploadWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun getForegroundInfo(): ForegroundInfo {
        val n = NotificationCompat.Builder(applicationContext, MeetrecApp.CHANNEL_UPLOAD)
            .setSmallIcon(R.drawable.ic_stat_upload)
            .setContentTitle("Sending recordings to the desktop")
            .setOngoing(true)
            .build()
        return ForegroundInfo(3, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
    }

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        lock.withLock { run() }
    }

    private fun run(): Result {
        val ctx = applicationContext
        Store.recover(ctx)
        val s = Settings(ctx)
        if (!s.paired) return Result.success()
        val client = DesktopClient(s.desktopUrl, s.token)
        val device = "${Build.MANUFACTURER} ${Build.MODEL}"
        val version = ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: "?"
        SyncStatus.update { it.copy(running = true) }
        try {
            // Repeat until a pass finds nothing to send: chunks keep arriving while recording.
            repeat(50) {
                if (!pass(client, device, version)) {
                    SyncStatus.update { it.copy(running = false, reachable = true, message = null, lastOkMs = System.currentTimeMillis()) }
                    Store.cleanup(ctx, s.keepDays)
                    return Result.success()
                }
            }
            return Result.success()
        } catch (e: HttpError) {
            SyncStatus.update { it.copy(running = false, reachable = true, message = DesktopClient.explain(e)) }
            if (e.code == 401) {
                notifyProblem("Pair the phone again", DesktopClient.explain(e))
                return Result.failure()
            }
            return Result.retry()
        } catch (e: IOException) {
            Log.i(TAG, "desktop not reachable: $e")
            SyncStatus.update { it.copy(running = false, reachable = false, message = DesktopClient.explain(e)) }
            return Result.retry()
        } finally {
            SyncStatus.update { it.copy(running = false) }
        }
    }

    /** One pass over every recording. Returns true when it sent or changed anything. */
    private fun pass(client: DesktopClient, device: String, version: String): Boolean {
        var did = false
        for (rec in Store.all(applicationContext).reversed()) {
            if (rec.confirmed() != null || rec.meta().optBoolean("audio_deleted")) continue
            for (c in rec.chunks()) {
                if (!c.finished || c.sha256 == null) continue
                if (rec.receipt(c.index) == c.sha256 || rec.rejectedFile(c.index).exists()) continue
                val wav = rec.wav(c.index)
                if (!wav.exists()) continue
                try {
                    val r = client.putChunk(rec.id, c.index, wav, c.sha256)
                    if (r.optString("sha256") == c.sha256) rec.saveReceipt(c.index, c.sha256)
                } catch (e: HttpError) {
                    when (e.code) {
                        // A different chunk is stored under this number, or the desktop
                        // cannot read it. Keep it on the phone and say so.
                        409, 422 -> Durable.writeText(rec.rejectedFile(c.index), "${e.code} ${e.body}")
                        else -> throw e
                    }
                }
                did = true
            }
            if (rec.isRecording) continue
            val chunks = rec.chunks().filter { it.finished && !rec.rejectedFile(it.index).exists() }
            if (chunks.isEmpty()) continue
            if (chunks.any { rec.receipt(it.index) != it.sha256 }) continue
            val answer = client.complete(rec.id, rec.manifest(device, version))
            if (answer.optBoolean("complete")) {
                Durable.writeText(
                    rec.confirmedFile,
                    JSONObject()
                        .put("queued_as", answer.optString("queued_as"))
                        .put("confirmed_at_ms", System.currentTimeMillis())
                        .toString(),
                )
                rec.updateMeta { it.remove("upload_problem") }
            } else {
                // The desktop lost chunks it had confirmed. Send them again.
                var resend = 0
                for (key in listOf("missing", "mismatch")) {
                    val arr = answer.optJSONArray(key) ?: continue
                    for (i in 0 until arr.length()) {
                        rec.receiptFile(arr.getInt(i)).delete()
                        resend++
                    }
                }
                if (resend == 0) {
                    rec.updateMeta { it.put("upload_problem", "The desktop did not accept the recording. It stays on the phone.") }
                    continue
                }
            }
            did = true
        }
        return did
    }

    private fun notifyProblem(title: String, text: String) {
        val n = NotificationCompat.Builder(applicationContext, MeetrecApp.CHANNEL_ALERTS)
            .setSmallIcon(R.drawable.ic_stat_upload)
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .build()
        applicationContext.getSystemService(NotificationManager::class.java).notify(4, n)
    }

    companion object {
        private const val TAG = "meetrec"
        private val lock = Mutex()
    }
}
