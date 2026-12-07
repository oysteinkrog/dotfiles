package app.meetrec.recorder

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update

/** Live state of the recorder, shared by the service, the screen and the uploader. */
data class RecState(
    val recordingId: String? = null,
    val title: String = "",
    val startedAtMs: Long = 0,
    /** Seconds of audio saved so far, from the sample count. */
    val seconds: Long = 0,
    /** Level of the last 100 ms, 0 (silence) to 1 (full scale), on a dB scale. */
    val level: Float = 0f,
    /** Another app (a phone call, a voice assistant) has the microphone. */
    val silenced: Boolean = false,
    val lowSpace: Boolean = false,
    /** Set when the mic stopped and the recorder is trying to get it back. */
    val micProblem: String? = null,
    val lastStopReason: String? = null,
) {
    val recording get() = recordingId != null
}

object RecorderState {
    private val _state = MutableStateFlow(RecState())
    val state: StateFlow<RecState> = _state

    fun update(change: (RecState) -> RecState) = _state.update(change)
}

/** Last result of talking to the desktop, for the screen. */
data class SyncState(
    val running: Boolean = false,
    val reachable: Boolean? = null,
    val message: String? = null,
    val lastOkMs: Long = 0,
)

object SyncStatus {
    private val _state = MutableStateFlow(SyncState())
    val state: StateFlow<SyncState> = _state

    fun update(change: (SyncState) -> SyncState) = _state.update(change)
}
