package app.meetrec.recorder

import android.content.Context
import android.os.StatFs
import android.system.Os
import android.system.OsConstants
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID

/** Audio format of every chunk: 16 kHz mono 16-bit PCM in a WAV file. */
object Audio {
    const val RATE = 16_000
    const val CHUNK_SECONDS = 30
    const val CHUNK_SAMPLES = RATE * CHUNK_SECONDS
    const val HEADER_BYTES = 44
    const val BYTES_PER_SECOND = RATE * 2L

    /** Stop recording below this much free space, and warn below [LOW_SPACE_BYTES]. */
    const val MIN_FREE_BYTES = 300L * 1024 * 1024
    const val LOW_SPACE_BYTES = 1024L * 1024 * 1024
}

/** Disk helpers that leave a file complete on disk or not there at all. */
object Durable {
    fun syncDir(dir: File) {
        try {
            val fd = Os.open(dir.path, OsConstants.O_RDONLY, 0)
            try {
                Os.fsync(fd)
            } finally {
                Os.close(fd)
            }
        } catch (_: Exception) {
            // Some file systems refuse fsync on a folder; the rename is still atomic.
        }
    }

    fun writeText(file: File, text: String) {
        val tmp = File(file.parentFile, ".${file.name}.tmp")
        FileOutputStream(tmp).use {
            it.write(text.toByteArray())
            it.flush()
            it.fd.sync()
        }
        if (!tmp.renameTo(file)) throw java.io.IOException("rename failed: $file")
        syncDir(file.parentFile!!)
    }

    fun sha256(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { String.format(Locale.ROOT, "%02x", it) }
    }
}

object Wav {
    /** A 44-byte header for [samples] of 16 kHz mono 16-bit PCM. */
    fun header(samples: Long): ByteArray {
        val data = samples * 2
        val b = java.nio.ByteBuffer.allocate(Audio.HEADER_BYTES).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        b.put("RIFF".toByteArray()).putInt((36 + data).toInt()).put("WAVE".toByteArray())
        b.put("fmt ".toByteArray()).putInt(16).putShort(1).putShort(1)
        b.putInt(Audio.RATE).putInt(Audio.RATE * 2).putShort(2).putShort(16)
        b.put("data".toByteArray()).putInt(data.toInt())
        return b.array()
    }

    /** Write the real header into a file whose header is a placeholder. Returns samples. */
    fun fixHeader(file: File): Long {
        RandomAccessFile(file, "rw").use { raf ->
            val dataBytes = ((raf.length() - Audio.HEADER_BYTES).coerceAtLeast(0)) and 1L.inv()
            raf.setLength(Audio.HEADER_BYTES + dataBytes)
            raf.seek(0)
            raf.write(header(dataBytes / 2))
            raf.fd.sync()
            return dataBytes / 2
        }
    }
}

data class Chunk(
    val index: Int,
    val segment: Int,
    val segmentStartMs: Long,
    val sampleOffset: Long,
    val samples: Long,
    val sha256: String?,
) {
    val finished get() = sha256 != null

    fun json(): JSONObject = JSONObject()
        .put("index", index)
        .put("segment", segment)
        .put("segment_start_ms", segmentStartMs)
        .put("sample_offset", sampleOffset)
        .put("samples", samples)
        .put("rate", Audio.RATE)
        .apply { if (sha256 != null) put("sha256", sha256) }

    companion object {
        fun from(j: JSONObject) = Chunk(
            index = j.getInt("index"),
            segment = j.optInt("segment"),
            segmentStartMs = j.optLong("segment_start_ms"),
            sampleOffset = j.optLong("sample_offset"),
            samples = j.optLong("samples"),
            sha256 = j.optString("sha256").ifEmpty { null },
        )
    }
}

/** What the recordings list shows for one recording. */
enum class Phase { RECORDING, ON_PHONE, UPLOADING, SAFE, PROBLEM }

data class Summary(
    val id: String,
    val title: String,
    val startedAtMs: Long,
    val seconds: Long,
    val chunks: Int,
    val receipted: Int,
    val phase: Phase,
    val interrupted: Boolean,
    val stopReason: String?,
    val audioDeleted: Boolean,
    val problem: String?,
)

/**
 * One recording on the phone: filesDir/recordings/<id>/.
 *
 *     recording.json           title, start, state, segments
 *     chunk-00012.wav          a finished 30 s chunk
 *     chunk-00012.wav.part     the chunk being written (or left by a crash)
 *     chunk-00012.json         where the chunk sits on the timeline, its sha256
 *     chunk-00012.receipt      the sha256 the desktop confirmed
 *     chunk-00012.rejected     the desktop refused this chunk (kept on the phone)
 *     confirmed.json           the desktop has the whole recording
 */
class RecordingDir(val dir: File) {
    val id: String get() = dir.name
    private val metaFile get() = File(dir, "recording.json")

    fun meta(): JSONObject = try {
        JSONObject(metaFile.readText())
    } catch (_: Exception) {
        JSONObject().put("id", id).put("state", "finished").put("started_at_ms", dir.lastModified())
    }

    @Synchronized
    fun updateMeta(change: (JSONObject) -> Unit) {
        val m = meta()
        change(m)
        Durable.writeText(metaFile, m.toString(1))
    }

    val isRecording get() = meta().optString("state") == "recording"

    // Locale.ROOT: file names must use ASCII digits whatever the phone's language.
    fun name(index: Int) = String.format(Locale.ROOT, "chunk-%05d", index)
    fun wav(index: Int) = File(dir, name(index) + ".wav")
    fun part(index: Int) = File(dir, name(index) + ".wav.part")
    fun sidecar(index: Int) = File(dir, name(index) + ".json")
    fun receiptFile(index: Int) = File(dir, name(index) + ".receipt")
    fun rejectedFile(index: Int) = File(dir, name(index) + ".rejected")
    val confirmedFile get() = File(dir, "confirmed.json")

    fun chunks(): List<Chunk> = dir.listFiles { f -> f.name.matches(Regex("chunk-\\d{5}\\.json")) }
        .orEmpty()
        .mapNotNull { runCatching { Chunk.from(JSONObject(it.readText())) }.getOrNull() }
        .sortedBy { it.index }

    fun receipt(index: Int): String? = receiptFile(index).takeIf { it.exists() }?.readText()?.trim()

    fun saveReceipt(index: Int, sha: String) = Durable.writeText(receiptFile(index), sha)

    fun confirmed(): JSONObject? = confirmedFile.takeIf { it.exists() }?.let {
        runCatching { JSONObject(it.readText()) }.getOrNull()
    }

    fun nextIndex(): Int = (chunks().maxOfOrNull { it.index } ?: -1) + 1

    fun nextSegment(): Int = (chunks().maxOfOrNull { it.segment } ?: -1) + 1

    /**
     * Turn whatever a killed process left into finished chunks: a .part file gets its
     * header fixed from its length; a .wav whose sidecar lacks a hash gets one.
     */
    fun recoverChunks() {
        for (c in chunks().filter { !it.finished }) {
            val part = part(c.index)
            val wav = wav(c.index)
            if (part.exists()) {
                if (part.length() <= Audio.HEADER_BYTES + 1) {
                    part.delete()
                    sidecar(c.index).delete()
                    continue
                }
                Wav.fixHeader(part)
                if (!part.renameTo(wav)) continue
                Durable.syncDir(dir)
            }
            if (part.exists()) continue // the rename failed; keep both files for a later try
            if (wav.exists()) {
                val samples = (wav.length() - Audio.HEADER_BYTES) / 2
                val done = c.copy(samples = samples, sha256 = Durable.sha256(wav))
                Durable.writeText(sidecar(c.index), done.json().toString())
            } else {
                sidecar(c.index).delete()
            }
        }
    }

    /** End of the audio on the wall clock, from the last chunk. */
    fun endMs(): Long {
        val last = chunks().filter { it.finished }.maxByOrNull { it.index } ?: return meta().optLong("started_at_ms")
        return last.segmentStartMs + (last.sampleOffset + last.samples) * 1000 / Audio.RATE
    }

    fun summary(): Summary {
        val m = meta()
        val chunks = chunks().filter { it.finished }
        val receipted = chunks.count { receipt(it.index) == it.sha256 }
        val rejected = chunks.count { rejectedFile(it.index).exists() }
        val confirmed = confirmed()
        val recording = m.optString("state") == "recording"
        val problem = m.optString("upload_problem").ifEmpty { null }
            ?: if (rejected > 0) "The desktop refused $rejected chunk(s). They stay on the phone." else null
        val phase = when {
            recording -> Phase.RECORDING
            rejected > 0 -> Phase.PROBLEM
            confirmed != null -> Phase.SAFE
            problem != null -> Phase.PROBLEM
            receipted > 0 -> Phase.UPLOADING
            else -> Phase.ON_PHONE
        }
        return Summary(
            id = id,
            title = m.optString("title").ifEmpty { "Room meeting" },
            startedAtMs = m.optLong("started_at_ms"),
            seconds = chunks.sumOf { it.samples } / Audio.RATE,
            chunks = chunks.size,
            receipted = receipted,
            phase = phase,
            interrupted = m.optBoolean("interrupted"),
            stopReason = m.optString("stop_reason").ifEmpty { null },
            audioDeleted = m.optBoolean("audio_deleted"),
            problem = problem,
        )
    }

    /** What the desktop needs to join the chunks: sent with POST /complete. */
    fun manifest(device: String, version: String): JSONObject {
        val m = meta()
        val list = JSONArray()
        val excluded = JSONArray()
        for (c in chunks().filter { it.finished }) {
            if (rejectedFile(c.index).exists()) excluded.put(c.index) else list.put(c.json())
        }
        return JSONObject()
            .put("id", id)
            .put("title", m.optString("title"))
            .put("started_at_ms", m.optLong("started_at_ms"))
            .put("ended_at_ms", endMs())
            .put("speakers", m.optInt("speakers"))
            .put("audio_source", m.optString("audio_source"))
            .put("interrupted", m.optBoolean("interrupted"))
            .put("gaps", m.optInt("gaps"))
            .put("device", device)
            .put("app_version", version)
            .put("chunks", list)
            .put("excluded", excluded)
            .put("silenced", m.optJSONArray("silenced") ?: JSONArray())
            .put("dropped_samples", m.optLong("dropped_samples"))
            .apply { m.optString("continues").ifEmpty { null }?.let { put("continues", it) } }
    }

    /**
     * Delete the audio the desktop confirmed. A file is deleted only when its sidecar
     * hash matches the desktop's receipt; anything else stays, and the recording keeps
     * showing a problem.
     */
    fun deleteAudio(): Boolean {
        val chunks = chunks().associateBy { it.index }
        var kept = 0
        for (f in dir.listFiles { f -> f.name.endsWith(".wav") || f.name.endsWith(".part") }.orEmpty()) {
            val index = f.name.removePrefix("chunk-").take(5).toIntOrNull()
            val c = index?.let { chunks[it] }
            if (f.name.endsWith(".wav") && c?.sha256 != null && receipt(c.index) == c.sha256) f.delete() else kept++
        }
        updateMeta {
            if (kept == 0) it.put("audio_deleted", true) else it.put("upload_problem", "$kept audio file(s) were never confirmed by the desktop. They stay on the phone.")
        }
        return kept == 0
    }
}

object Store {
    fun root(ctx: Context) = File(ctx.filesDir, "recordings").apply { mkdirs() }

    fun create(ctx: Context, title: String, speakers: Int, source: String, continues: String? = null): RecordingDir {
        val id = UUID.randomUUID().toString().replace("-", "").take(20)
        val dir = File(root(ctx), id).apply { mkdirs() }
        val rec = RecordingDir(dir)
        rec.updateMeta {
            it.put("id", id)
                .put("title", title.trim())
                .put("speakers", speakers)
                .put("started_at_ms", System.currentTimeMillis())
                .put("state", "recording")
                .put("audio_source", source)
            if (continues != null) it.put("continues", continues)
        }
        return rec
    }

    fun all(ctx: Context): List<RecordingDir> = root(ctx).listFiles { f -> f.isDirectory }
        .orEmpty()
        .map { RecordingDir(it) }
        .sortedByDescending { it.meta().optLong("started_at_ms") }

    fun get(ctx: Context, id: String) = RecordingDir(File(root(ctx), id)).takeIf { it.dir.isDirectory }

    /**
     * Finish recordings that a killed process left in the "recording" state. Called at
     * app start and before each upload; skips the recording the service is writing.
     * Returns the recordings it finished.
     */
    @Synchronized
    fun recover(ctx: Context): List<RecordingDir> {
        val active = RecorderState.state.value.recordingId
        val fixed = mutableListOf<RecordingDir>()
        for (rec in all(ctx)) {
            if (rec.id == active) continue
            // A recording made in the last minute may be one the service is starting.
            if (System.currentTimeMillis() - rec.meta().optLong("started_at_ms") < 60_000) continue
            if (rec.isRecording || rec.dir.listFiles { f -> f.name.endsWith(".part") }.orEmpty().isNotEmpty()) {
                rec.recoverChunks()
                if (rec.isRecording) {
                    rec.updateMeta {
                        it.put("state", "finished")
                            .put("interrupted", true)
                            .put("ended_at_ms", rec.endMs())
                            .put("stop_reason", "The app was stopped by the phone. Audio up to then is saved.")
                    }
                    fixed += rec
                }
            }
        }
        return fixed
    }

    fun freeBytes(ctx: Context): Long = StatFs(ctx.filesDir.path).availableBytes

    /** Delete audio the desktop confirmed more than [keepDays] days ago. */
    fun cleanup(ctx: Context, keepDays: Int) {
        val cutoff = System.currentTimeMillis() - keepDays * 86_400_000L
        for (rec in all(ctx)) {
            val c = rec.confirmed() ?: continue
            if (rec.meta().optBoolean("audio_deleted")) continue
            if (rec.chunks().any { rec.rejectedFile(it.index).exists() }) continue
            if (rec.meta().has("upload_problem")) continue
            if (c.optLong("confirmed_at_ms") < cutoff) rec.deleteAudio()
        }
    }

    /** Remove a recording from the list. Only allowed once the desktop has it. */
    fun forget(ctx: Context, id: String): Boolean {
        val rec = get(ctx, id) ?: return false
        if (rec.confirmed() == null) return false
        // Only once no audio is left that the desktop has not confirmed.
        if (!rec.meta().optBoolean("audio_deleted") && !rec.deleteAudio()) return false
        return rec.dir.deleteRecursively()
    }
}
