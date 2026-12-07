package app.meetrec.recorder

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioRecordingConfiguration
import android.media.AudioTimestamp
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.VibratorManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import app.meetrec.recorder.ui.MainActivity
import org.json.JSONArray
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.math.log10
import kotlin.math.sqrt

/**
 * Records the room in a foreground service, so it keeps going with the screen off.
 *
 * Two threads. The capture thread only reads the microphone and hands 100 ms blocks
 * to the writer through a queue that holds two minutes, so a slow disk never stalls
 * the microphone. If the queue ever overflows, the writer fills the lost stretch with
 * silence so the timeline stays right, and the recording notes it.
 *
 * The writer puts each block straight into a .part file, so a killed process loses at
 * most the last fraction of a second. Every 30 s the chunk is closed: header fixed,
 * synced, renamed to .wav, hashed, and the uploader is told.
 */
class RecorderService : Service() {
    @Volatile private var stopRequested = false
    @Volatile private var stopReason: String? = null
    private var worker: Thread? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val main = Handler(Looper.getMainLooper())
    private var recordingCallback: AudioManager.AudioRecordingCallback? = null
    @Volatile private var sessionId = 0
    private var silencedSince = 0L
    private var rec: RecordingDir? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> try {
                start(
                    intent.getStringExtra(EXTRA_TITLE).orEmpty(),
                    intent.getIntExtra(EXTRA_SPEAKERS, 0),
                    intent.getStringExtra(EXTRA_CONTINUES),
                )
            } catch (e: Exception) {
                Log.e(TAG, "cannot start recording", e)
                val reason = "Android did not allow recording to start: ${e.message}"
                RecorderState.update { RecState(lastStopReason = reason) }
                notifyStopped(reason)
                if (worker == null) stopSelf()
            }
            ACTION_STOP -> requestStop(null)
            else -> restartedBySystem()
        }
        // Sticky: if Android kills the process mid-meeting, it restarts the service and
        // restartedBySystem() picks the meeting up again where Android allows it.
        return START_STICKY
    }

    /**
     * Android restarted the service after killing the process. If a meeting was being
     * recorded, try to carry on as a continued recording. Android may refuse to open
     * the microphone from the background; then a notification offers to continue.
     */
    private fun restartedBySystem() {
        val settings = Settings(this)
        val lost = settings.activeRecording?.let { Store.get(this, it) }
        if (lost == null || worker != null) {
            if (worker == null) stopSelf()
            return
        }
        val m = lost.meta()
        val title = continuedTitle(m.optString("title"))
        try {
            start(title, m.optInt("speakers"), lost.id)
        } catch (e: Exception) {
            Log.w(TAG, "cannot continue the recording from the background", e)
            settings.activeRecording = null
            offerToContinue(lost.id)
            stopSelf()
        }
    }

    private fun start(title: String, speakers: Int, continues: String?) {
        if (worker != null) return
        val started = System.currentTimeMillis()
        // Foreground first: Android allows only a few seconds before this call.
        startForeground(NOTIFICATION_ID, notification(title, started), ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        val settings = Settings(this)
        val source = settings.audioSource
        val r = try {
            if (Store.freeBytes(this) < Audio.MIN_FREE_BYTES) throw java.io.IOException("storage full")
            Store.create(this, title, speakers, source, continues)
        } catch (e: Exception) {
            Log.e(TAG, "cannot create the recording", e)
            val reason = "The phone is out of storage, so recording could not start."
            RecorderState.update { RecState(lastStopReason = reason) }
            notifyStopped(reason)
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }
        rec = r
        settings.activeRecording = r.id
        stopRequested = false
        stopReason = null
        RecorderState.update {
            RecState(recordingId = r.id, title = title, startedAtMs = r.meta().optLong("started_at_ms"))
        }
        val pm = getSystemService(PowerManager::class.java)
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "meetrec:recording").apply {
            setReferenceCounted(false)
            acquire(12 * 60 * 60 * 1000L)
        }
        watchSilencing(r)
        buzz()
        worker = Thread({
            try {
                capture(r, source)
            } catch (e: Throwable) {
                Log.e(TAG, "recorder failed", e)
                if (stopReason == null) stopReason = "The recorder failed: ${e.message}. Audio up to then is saved."
            } finally {
                finish(r)
            }
        }, "meetrec-capture").apply {
            priority = Thread.MAX_PRIORITY
            start()
        }
    }

    private fun requestStop(reason: String?) {
        if (reason != null && stopReason == null) stopReason = reason
        stopRequested = true
        if (worker == null) stopSelf()
    }

    // Capture --------------------------------------------------------------------------

    private sealed class Block {
        class Segment(val id: Int, val startMs: Long) : Block()
        class Pcm(val data: ByteArray, val samples: Int, val droppedBefore: Long) : Block()
        object End : Block()
    }

    @SuppressLint("MissingPermission")
    private fun openMic(source: String): AudioRecord? {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            return null
        }
        val src = when (source) {
            Settings.SOURCE_UNPROCESSED -> if (unprocessedSupported(this)) MediaRecorder.AudioSource.UNPROCESSED else MediaRecorder.AudioSource.VOICE_RECOGNITION
            Settings.SOURCE_MIC -> MediaRecorder.AudioSource.MIC
            else -> MediaRecorder.AudioSource.VOICE_RECOGNITION
        }
        val min = AudioRecord.getMinBufferSize(Audio.RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val ar = try {
            AudioRecord.Builder()
                .setAudioSource(src)
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(Audio.RATE)
                        .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .build(),
                )
                .setBufferSizeInBytes(maxOf(min * 4, Audio.RATE * 2 * 2))
                .build()
        } catch (e: Exception) {
            Log.w(TAG, "AudioRecord failed", e)
            return null
        }
        if (ar.state != AudioRecord.STATE_INITIALIZED) {
            ar.release()
            return null
        }
        // Processing makes quiet speakers quieter and changes their levels against each
        // other. The desktop wants the room as it sounds.
        val id = ar.audioSessionId
        sessionId = id
        quiet { if (AutomaticGainControl.isAvailable()) AutomaticGainControl.create(id)?.enabled = false }
        quiet { if (NoiseSuppressor.isAvailable()) NoiseSuppressor.create(id)?.enabled = false }
        quiet { if (AcousticEchoCanceler.isAvailable()) AcousticEchoCanceler.create(id)?.enabled = false }
        return ar
    }

    /** Read the microphone until stopped. Disk work happens on the writer thread. */
    private fun capture(r: RecordingDir, source: String) {
        val queue = ArrayBlockingQueue<Block>(QUEUE_BLOCKS)
        val writer = Thread({ write(r, queue) }, "meetrec-writer").apply { start() }
        val buf = ShortArray(Audio.RATE / 10)
        var totalSamples = 0L
        var dropped = 0L
        var segment = r.nextSegment()
        var first = true
        try {
            while (!stopRequested) {
                val ar = openMic(source)
                if (ar == null) {
                    RecorderState.update { it.copy(micProblem = "The microphone is not available. Trying again.") }
                    SystemClock.sleep(1000)
                    continue
                }
                try {
                    ar.startRecording()
                } catch (e: Exception) {
                    Log.w(TAG, "startRecording failed", e)
                    ar.release()
                    SystemClock.sleep(1000)
                    continue
                }
                RecorderState.update { it.copy(micProblem = null) }
                if (!first) r.updateMeta { it.put("gaps", it.optInt("gaps") + 1) }
                first = false
                var timed = false
                try {
                    while (!stopRequested) {
                        val n = ar.read(buf, 0, buf.size)
                        if (n < 0) {
                            Log.w(TAG, "read returned $n, reopening the microphone")
                            RecorderState.update { it.copy(micProblem = "The microphone stopped. Reconnecting.") }
                            break
                        }
                        if (n == 0) continue
                        if (!timed) {
                            // Place sample 0 on the wall clock from the audio timestamp, so
                            // a later segment lines up with this one on the desktop.
                            val startMs = frameZeroWallMs(ar) ?: (System.currentTimeMillis() - n * 1000L / Audio.RATE)
                            queue.put(Block.Segment(segment, startMs))
                            timed = true
                        }
                        val bytes = ByteBuffer.allocate(n * 2).order(ByteOrder.LITTLE_ENDIAN)
                        for (i in 0 until n) bytes.putShort(buf[i])
                        if (queue.offer(Block.Pcm(bytes.array(), n, dropped))) {
                            dropped = 0
                        } else {
                            dropped += n
                        }
                        totalSamples += n
                        publishLevel(buf, n, totalSamples)
                    }
                } finally {
                    quiet { ar.stop() }
                    ar.release()
                }
                segment++
            }
        } finally {
            queue.put(Block.End)
            writer.join(TimeUnit.MINUTES.toMillis(2))
        }
    }

    /** Write blocks to chunk files. Runs until it sees Block.End. */
    private fun write(r: RecordingDir, queue: ArrayBlockingQueue<Block>) {
        var chunk: ChunkWriter? = null
        var segment = 0
        var segmentStartMs = 0L
        var offset = 0L
        val silence = ByteArray(Audio.RATE / 10 * 2)
        fun close() {
            val c = chunk ?: return
            chunk = null
            c.finish()
            Uploads.kick(this)
            checkSpace()
        }
        try {
            while (true) {
                when (val b = queue.take()) {
                    is Block.End -> break
                    is Block.Segment -> {
                        close()
                        segment = b.id
                        segmentStartMs = b.startMs
                        offset = 0
                    }
                    is Block.Pcm -> {
                        if (b.droppedBefore > 0) {
                            r.updateMeta { it.put("dropped_samples", it.optLong("dropped_samples") + b.droppedBefore) }
                            var left = b.droppedBefore * 2
                            while (left > 0) {
                                val c = chunk ?: ChunkWriter(r, r.nextIndex(), segment, segmentStartMs, offset).also { chunk = it }
                                val n = minOf(left, silence.size.toLong()).toInt()
                                c.write(silence, n)
                                offset += n / 2
                                left -= n
                                if (c.samples >= Audio.CHUNK_SAMPLES) close()
                            }
                        }
                        val c = chunk ?: ChunkWriter(r, r.nextIndex(), segment, segmentStartMs, offset).also { chunk = it }
                        c.write(b.data, b.samples * 2)
                        offset += b.samples
                        if (c.samples >= Audio.CHUNK_SAMPLES) close()
                    }
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "cannot save audio", e)
            requestStop("The phone could not save audio (${e.message}), so recording stopped. Audio up to then is saved.")
            // Keep draining so the capture thread never blocks on a full queue.
            while (queue.poll(5, TimeUnit.SECONDS).let { it != null && it !is Block.End }) Unit
        } finally {
            quiet { chunk?.finish() }
        }
    }

    private fun frameZeroWallMs(ar: AudioRecord): Long? {
        val ts = AudioTimestamp()
        if (ar.getTimestamp(ts, AudioTimestamp.TIMEBASE_MONOTONIC) != AudioRecord.SUCCESS) return null
        val frameNanos = ts.nanoTime - ts.framePosition * 1_000_000_000L / Audio.RATE
        val ageMs = (System.nanoTime() - frameNanos) / 1_000_000
        return System.currentTimeMillis() - ageMs
    }

    private var lastPublish = 0L

    private fun publishLevel(buf: ShortArray, n: Int, total: Long) {
        val now = SystemClock.elapsedRealtime()
        if (now - lastPublish < 80) return
        lastPublish = now
        var sum = 0.0
        for (i in 0 until n) {
            val v = buf[i] / 32768.0
            sum += v * v
        }
        val rms = sqrt(sum / n)
        // -60 dBFS shows as empty, 0 dBFS as full.
        val level = ((20 * log10(rms + 1e-9) + 60) / 60).coerceIn(0.0, 1.0).toFloat()
        RecorderState.update { it.copy(level = level, seconds = total / Audio.RATE) }
    }

    private fun checkSpace() {
        val free = Store.freeBytes(this)
        RecorderState.update { it.copy(lowSpace = free < Audio.LOW_SPACE_BYTES) }
        if (free < Audio.MIN_FREE_BYTES) {
            requestStop("The phone is almost out of storage, so recording stopped. Everything up to then is saved.")
        }
    }

    private fun finish(r: RecordingDir) {
        try {
            closeSilenced(r)
            r.recoverChunks()
            r.updateMeta {
                it.put("state", "finished").put("ended_at_ms", r.endMs())
                stopReason?.let { reason -> it.put("stop_reason", reason) }
            }
        } catch (e: Exception) {
            Log.e(TAG, "cannot finish the recording; recovery will", e)
        }
        main.post {
            Settings(this).activeRecording = null
            recordingCallback?.let { getSystemService(AudioManager::class.java).unregisterAudioRecordingCallback(it) }
            recordingCallback = null
            wakeLock?.let { if (it.isHeld) it.release() }
            RecorderState.update { RecState(lastStopReason = stopReason) }
            Uploads.syncNow(this, replace = false)
            stopReason?.let { notifyStopped(it) }
            stopForeground(STOP_FOREGROUND_REMOVE)
            worker = null
            rec = null
            stopSelf()
        }
    }

    // Silencing: a phone call or an assistant takes the mic --------------------------

    private fun watchSilencing(r: RecordingDir) {
        val am = getSystemService(AudioManager::class.java)
        val cb = object : AudioManager.AudioRecordingCallback() {
            override fun onRecordingConfigChanged(configs: MutableList<AudioRecordingConfiguration>) {
                val mine = configs.firstOrNull { it.clientAudioSessionId == sessionId } ?: return
                val silenced = mine.isClientSilenced
                if (silenced && silencedSince == 0L) silencedSince = System.currentTimeMillis()
                if (!silenced) closeSilenced(r)
                RecorderState.update { it.copy(silenced = silenced) }
                updateNotification()
            }
        }
        am.registerAudioRecordingCallback(cb, main)
        recordingCallback = cb
    }

    /** Save the stretch the microphone was taken, so the desktop knows it is not silence. */
    private fun closeSilenced(r: RecordingDir) {
        val since = silencedSince
        if (since == 0L) return
        silencedSince = 0L
        r.updateMeta {
            val list = it.optJSONArray("silenced") ?: JSONArray()
            list.put(JSONArray().put(since).put(System.currentTimeMillis()))
            it.put("silenced", list)
        }
    }

    // Notifications --------------------------------------------------------------------

    private fun notification(title: String, startedAt: Long): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        val stop = PendingIntent.getService(
            this, 1, Intent(this, RecorderService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE,
        )
        val s = RecorderState.state.value
        val text = when {
            s.silenced -> "Another app has the microphone. Recording silence until it is free."
            s.lowSpace -> "Phone storage is low."
            else -> "Saved on the phone every 30 seconds."
        }
        return NotificationCompat.Builder(this, MeetrecApp.CHANNEL_RECORDING)
            .setSmallIcon(R.drawable.ic_stat_recording)
            .setContentTitle(if (title.isBlank()) "Recording room meeting" else "Recording: $title")
            .setContentText(text)
            .setColor(0xFFE5484D.toInt())
            .setColorized(true)
            .setWhen(startedAt)
            .setUsesChronometer(true)
            .setShowWhen(true)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(open)
            .addAction(R.drawable.ic_stop, "Stop", stop)
            .build()
    }

    private fun updateNotification() {
        val s = RecorderState.state.value
        if (!s.recording) return
        getSystemService(NotificationManager::class.java)
            .notify(NOTIFICATION_ID, notification(s.title, s.startedAtMs))
    }

    private fun notifyStopped(reason: String) {
        val n = NotificationCompat.Builder(this, MeetrecApp.CHANNEL_ALERTS)
            .setSmallIcon(R.drawable.ic_stat_recording)
            .setContentTitle("Recording stopped")
            .setContentText(reason)
            .setStyle(NotificationCompat.BigTextStyle().bigText(reason))
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_STOPPED_ID, n)
    }

    /** The phone stopped the app mid-meeting: one tap continues as a new part. */
    private fun offerToContinue(lostId: String) {
        val open = Intent(this, MainActivity::class.java).putExtra(MainActivity.EXTRA_CONTINUE, lostId)
        val n = NotificationCompat.Builder(this, MeetrecApp.CHANNEL_ALERTS)
            .setSmallIcon(R.drawable.ic_stat_recording)
            .setContentTitle("Recording was stopped by the phone")
            .setContentText("Audio up to then is saved. Tap to keep recording.")
            .setContentIntent(PendingIntent.getActivity(this, 2, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_STOPPED_ID, n)
    }

    private fun buzz() {
        quiet {
            getSystemService(VibratorManager::class.java).defaultVibrator
                .vibrate(VibrationEffect.createPredefined(VibrationEffect.EFFECT_HEAVY_CLICK))
        }
    }

    override fun onDestroy() {
        stopRequested = true
        super.onDestroy()
    }

    companion object {
        private const val TAG = "meetrec"
        const val ACTION_START = "app.meetrec.recorder.START"
        const val ACTION_STOP = "app.meetrec.recorder.STOP"
        const val EXTRA_TITLE = "title"
        const val EXTRA_SPEAKERS = "speakers"
        const val EXTRA_CONTINUES = "continues"
        const val NOTIFICATION_ID = 1
        const val NOTIFICATION_STOPPED_ID = 2

        /** Two minutes of 100 ms blocks between the capture and writer threads. */
        private const val QUEUE_BLOCKS = 1200

        fun start(ctx: Context, title: String, speakers: Int, continues: String? = null) {
            ctx.startForegroundService(
                Intent(ctx, RecorderService::class.java)
                    .setAction(ACTION_START)
                    .putExtra(EXTRA_TITLE, title)
                    .putExtra(EXTRA_SPEAKERS, speakers)
                    .putExtra(EXTRA_CONTINUES, continues),
            )
        }

        fun stop(ctx: Context) {
            ctx.startService(Intent(ctx, RecorderService::class.java).setAction(ACTION_STOP))
        }

        fun unprocessedSupported(ctx: Context): Boolean =
            ctx.getSystemService(AudioManager::class.java)
                .getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED) == "true"

        fun continuedTitle(title: String): String =
            if (title.isBlank()) "Room meeting (continued)" else if (title.endsWith("(continued)")) title else "$title (continued)"
    }
}

/** Writes one chunk: header placeholder, PCM written as it comes, then finish(). */
class ChunkWriter(
    private val rec: RecordingDir,
    val index: Int,
    segment: Int,
    segmentStartMs: Long,
    sampleOffset: Long,
) {
    private val part: File = rec.part(index)
    private val out: FileOutputStream
    private var info = Chunk(index, segment, segmentStartMs, sampleOffset, 0, null)
    var samples = 0L
        private set

    init {
        // Never overwrite a chunk that already exists.
        if (rec.wav(index).exists() || part.exists()) throw java.io.IOException("chunk $index already exists")
        // The sidecar comes first, so a crash leaves enough to place the .part file.
        Durable.writeText(rec.sidecar(index), info.json().toString())
        out = FileOutputStream(part)
        out.write(Wav.header(0))
    }

    fun write(data: ByteArray, len: Int) {
        // Unbuffered: each write reaches the kernel, so a killed process loses nothing
        // already read from the mic.
        out.write(data, 0, len)
        samples += len / 2
    }

    fun finish(): Chunk {
        out.flush()
        out.fd.sync()
        out.close()
        if (samples == 0L) {
            part.delete()
            rec.sidecar(index).delete()
            return info
        }
        Wav.fixHeader(part)
        val wav = rec.wav(index)
        if (!part.renameTo(wav)) throw java.io.IOException("cannot rename chunk $index")
        Durable.syncDir(rec.dir)
        info = info.copy(samples = samples, sha256 = Durable.sha256(wav))
        Durable.writeText(rec.sidecar(index), info.json().toString())
        return info
    }
}

/** Run [block] and ignore a failure: for optional steps such as audio effects. */
private inline fun quiet(block: () -> Unit) {
    try {
        block()
    } catch (_: Exception) {
    }
}
