package app.meetrec.recorder.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.BatteryAlert
import androidx.compose.material.icons.rounded.CloudDone
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.CloudUpload
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.MicOff
import androidx.compose.material.icons.rounded.PhoneAndroid
import androidx.compose.material.icons.rounded.RecordVoiceOver
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.SdStorage
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.meetrec.recorder.Phase
import app.meetrec.recorder.RecState
import app.meetrec.recorder.Settings
import app.meetrec.recorder.Summary
import app.meetrec.recorder.SyncState
import kotlinx.coroutines.delay
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

@Composable
fun HomeScreen(
    rec: RecState,
    sync: SyncState,
    recordings: List<Summary>,
    batteryOk: Boolean,
    actions: Actions,
    openSettings: () -> Unit,
) {
    val ctx = LocalContext.current
    val settings = remember { Settings(ctx) }
    LazyColumn(
        contentPadding = androidx.compose.foundation.layout.PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item { Header(sync = sync, paired = settings.paired, openSettings = openSettings) }

        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Reveal(!settings.paired) {
                    Notice(Icons.Rounded.Link, "Not paired with the desktop yet", "Recordings stay on the phone until you pair. Run `meetrec phone pair` on the desktop and scan the code.", "Pair", openSettings)
                }
                Reveal(!batteryOk) {
                    Notice(Icons.Rounded.BatteryAlert, "Battery saving can stop a recording", "Let meetrec run without battery limits, so Android does not stop it with the screen off.", "Allow", actions.fixBattery)
                }
                Reveal(rec.silenced) {
                    Notice(Icons.Rounded.MicOff, "Another app has the microphone", "Recording silence until it is free. The recording keeps its timeline.", tone = Tone.Error)
                }
                Reveal(rec.micProblem != null) {
                    Notice(Icons.Rounded.Warning, "Microphone problem", rec.micProblem.orEmpty(), tone = Tone.Error)
                }
                Reveal(rec.lowSpace) {
                    Notice(Icons.Rounded.SdStorage, "Phone storage is low", "Recording stops by itself below 300 MB free, and keeps what it has.", tone = Tone.Error)
                }
                Reveal(!rec.recording && rec.lastStopReason != null) {
                    Notice(Icons.Rounded.ErrorOutline, "Recording stopped early", rec.lastStopReason.orEmpty(), tone = Tone.Error)
                }
            }
        }

        item { Hero(rec = rec, settings = settings, actions = actions) }

        item {
            Row(
                Modifier.fillMaxWidth().padding(top = 12.dp, start = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("Recordings", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                TextButton(onClick = actions.syncNow, enabled = settings.paired && !sync.running) {
                    Icon(Icons.Rounded.Sync, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(if (sync.running) "Sending" else "Sync now")
                }
            }
        }
        if (recordings.isEmpty()) {
            item {
                Text(
                    "Nothing recorded yet. Recordings appear here and go to the desktop by themselves.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 4.dp),
                )
            }
        }
        items(recordings, key = { it.id }) { RecordingRow(it, sync) }
    }
}

@Composable
private fun Header(sync: SyncState, paired: Boolean, openSettings: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(start = 4.dp, top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text("meetrec", style = MaterialTheme.typography.headlineSmall)
            Spacer(Modifier.height(2.dp))
            val (color, text) = when {
                !paired -> MaterialTheme.colorScheme.outline to "Not paired"
                sync.running -> WaitAmber to "Sending to the desktop"
                sync.reachable == true -> SafeGreen to "Desktop connected"
                sync.reachable == false -> RecordRed to "Desktop not reachable"
                else -> MaterialTheme.colorScheme.outline to "Desktop paired"
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(8.dp).clip(CircleShape).background(color))
                Spacer(Modifier.width(6.dp))
                Text(text, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        IconButton(onClick = openSettings) { Icon(Icons.Rounded.Settings, contentDescription = "Settings") }
    }
}

// Recorder card ----------------------------------------------------------------------

@Composable
private fun Hero(rec: RecState, settings: Settings, actions: Actions) {
    var title by rememberSaveable { mutableStateOf("") }
    var speakers by rememberSaveable { mutableStateOf(settings.lastSpeakers) }
    val bg by animateColorAsState(
        if (rec.recording) RecordRed.copy(alpha = 0.10f) else MaterialTheme.colorScheme.surfaceContainer,
        tween(600),
        label = "heroBg",
    )
    Surface(shape = RoundedCornerShape(32.dp), color = bg, modifier = Modifier.fillMaxWidth()) {
        Column(
            Modifier.padding(horizontal = 20.dp, vertical = 24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            AnimatedContent(
                targetState = rec.recording,
                transitionSpec = { fadeIn(tween(300)) togetherWith fadeOut(tween(200)) },
                label = "hero",
            ) { recording ->
                if (recording) RecordingPanel(rec) else IdlePanel(title, { title = it }, speakers, { speakers = it })
            }
            Spacer(Modifier.height(20.dp))
            RecordButton(
                recording = rec.recording,
                level = rec.level,
                onClick = { if (rec.recording) actions.stop() else actions.start(title, speakers) },
            )
            Spacer(Modifier.height(12.dp))
            Text(
                if (rec.recording) "Tap to stop" else "Tap to record",
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun IdlePanel(title: String, setTitle: (String) -> Unit, speakers: Int, setSpeakers: (Int) -> Unit) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        OutlinedTextField(
            value = title,
            onValueChange = { setTitle(it.take(100)) },
            label = { Text("Meeting name (optional)") },
            singleLine = true,
            shape = RoundedCornerShape(16.dp),
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(16.dp))
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Rounded.Groups, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(8.dp))
            Text("People in the room", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Spacer(Modifier.height(6.dp))
        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
            items(listOf(0, 2, 3, 4, 5, 6, 7, 8)) { n ->
                FilterChip(
                    selected = speakers == n,
                    onClick = { setSpeakers(n) },
                    label = { Text(if (n == 0) "Not sure" else "$n") },
                    shape = RoundedCornerShape(12.dp),
                )
            }
        }
    }
}

@Composable
private fun RecordingPanel(rec: RecState) {
    var consent by remember(rec.recordingId) { mutableStateOf(true) }
    LaunchedEffect(rec.recordingId) {
        delay(20_000)
        consent = false
    }
    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
        Reveal(consent) {
            Surface(
                shape = RoundedCornerShape(20.dp),
                color = MaterialTheme.colorScheme.tertiaryContainer,
                modifier = Modifier.fillMaxWidth().padding(bottom = 16.dp),
            ) {
                Row(Modifier.padding(start = 16.dp, top = 8.dp, bottom = 8.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Rounded.RecordVoiceOver, null, tint = MaterialTheme.colorScheme.onTertiaryContainer)
                    Spacer(Modifier.width(12.dp))
                    Text(
                        "Tell the room you are recording.",
                        style = MaterialTheme.typography.bodyLarge,
                        fontWeight = FontWeight.Medium,
                        color = MaterialTheme.colorScheme.onTertiaryContainer,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = { consent = false }) { Text("Done") }
                }
            }
        }
        LiveDot()
        Spacer(Modifier.height(4.dp))
        Text(
            clock(rec.seconds),
            style = MaterialTheme.typography.displayLarge,
            modifier = Modifier.semantics { contentDescription = "Recorded ${rec.seconds / 60} minutes" },
        )
        if (rec.title.isNotBlank()) {
            Text(rec.title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Spacer(Modifier.height(16.dp))
        LevelMeter(rec.level, Modifier.fillMaxWidth().height(56.dp))
    }
}

@Composable
private fun LiveDot() {
    val t = rememberInfiniteTransition(label = "live")
    val a by t.animateFloat(1f, 0.25f, infiniteRepeatable(tween(900, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "liveAlpha")
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(10.dp).clip(CircleShape).background(RecordRed.copy(alpha = a)))
        Spacer(Modifier.width(8.dp))
        Text("RECORDING", style = MaterialTheme.typography.labelLarge, color = RecordRed, fontWeight = FontWeight.Bold)
    }
}

/** A rolling waveform of the last few seconds of level readings. */
@Composable
private fun LevelMeter(level: Float, modifier: Modifier) {
    val history = remember { mutableStateListOf<Float>().apply { repeat(40) { add(0f) } } }
    LaunchedEffect(level) {
        history.removeAt(0)
        history.add(level)
    }
    Canvas(modifier) {
        val n = history.size
        val gap = 4.dp.toPx()
        val w = (size.width - gap * (n - 1)) / n
        for ((i, v) in history.withIndex()) {
            val h = (size.height * (0.06f + 0.94f * v * v)).coerceAtLeast(w)
            val alpha = 0.25f + 0.75f * (i + 1) / n
            drawRoundRect(
                color = RecordRed.copy(alpha = alpha),
                topLeft = Offset(i * (w + gap), (size.height - h) / 2),
                size = Size(w, h),
                cornerRadius = CornerRadius(w / 2),
            )
        }
    }
}

@Composable
private fun RecordButton(recording: Boolean, level: Float, onClick: () -> Unit) {
    val haptics = LocalHapticFeedback.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) 0.92f else 1f, spring(dampingRatio = 0.5f), label = "press")
    val color by animateColorAsState(if (recording) RecordRed else MaterialTheme.colorScheme.primary, tween(400), label = "btn")
    val voice by animateFloatAsState(level, tween(120, easing = LinearEasing), label = "voice")
    val t = rememberInfiniteTransition(label = "rings")
    val phase by t.animateFloat(0f, 1f, infiniteRepeatable(tween(2400, easing = LinearEasing)), label = "ringPhase")
    val inner by animateFloatAsState(if (recording) 0.32f else 0.5f, spring(dampingRatio = 0.6f), label = "inner")

    Box(Modifier.size(200.dp), contentAlignment = Alignment.Center) {
        Canvas(Modifier.size(200.dp)) {
            val r0 = size.minDimension * 0.30f
            if (recording) {
                // Rings that spread out from the button, wider when someone speaks.
                for (k in 0 until 3) {
                    val p = (phase + k / 3f) % 1f
                    val r = r0 + (size.minDimension * 0.2f) * p * (0.6f + 0.6f * voice)
                    drawCircle(RecordRed.copy(alpha = (1 - p) * 0.35f), radius = r, style = Stroke(width = 3.dp.toPx()))
                }
                drawCircle(RecordRed.copy(alpha = 0.18f), radius = r0 * (1.08f + 0.22f * voice))
            } else {
                drawCircle(color.copy(alpha = 0.12f), radius = r0 * 1.22f)
            }
        }
        Surface(
            onClick = {
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                onClick()
            },
            shape = CircleShape,
            color = color,
            shadowElevation = 6.dp,
            interactionSource = interaction,
            modifier = Modifier.size(120.dp).scale(scale)
                .semantics { contentDescription = if (recording) "Stop recording" else "Start recording" },
        ) {
            Box(contentAlignment = Alignment.Center) {
                if (recording) {
                    // A rounded square: the stop shape.
                    Box(Modifier.size(120.dp * inner).clip(RoundedCornerShape(10.dp)).background(Color.White))
                } else {
                    Icon(Icons.Rounded.Mic, null, tint = MaterialTheme.colorScheme.onPrimary, modifier = Modifier.size(52.dp))
                }
            }
        }
    }
}

// Recordings list --------------------------------------------------------------------

@Composable
private fun RecordingRow(s: Summary, sync: SyncState) {
    val (icon, tint, status) = when (s.phase) {
        Phase.RECORDING -> Triple(Icons.Rounded.Mic, RecordRed, "Recording")
        Phase.SAFE -> Triple(Icons.Rounded.CloudDone, SafeGreen, if (s.audioDeleted) "On the desktop" else "Safe on the desktop")
        Phase.UPLOADING -> Triple(Icons.Rounded.CloudUpload, WaitAmber, "Sent ${s.receipted} of ${s.chunks} parts")
        Phase.PROBLEM -> Triple(Icons.Rounded.ErrorOutline, RecordRed, "Needs attention")
        Phase.ON_PHONE -> if (sync.reachable == false) {
            Triple(Icons.Rounded.CloudOff, MaterialTheme.colorScheme.outline, "Waiting for the desktop")
        } else {
            Triple(Icons.Rounded.PhoneAndroid, MaterialTheme.colorScheme.outline, "On the phone")
        }
    }
    Card(
        shape = RoundedCornerShape(20.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.6f)),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(44.dp).clip(CircleShape).background(tint.copy(alpha = 0.14f)),
                contentAlignment = Alignment.Center,
            ) { Icon(icon, null, tint = tint) }
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                Text(s.title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(
                    "${dateLabel(s.startedAtMs)} · ${lengthLabel(s.seconds)}",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(4.dp))
                Text(status, style = MaterialTheme.typography.labelLarge, color = tint)
                if (s.phase == Phase.UPLOADING && s.chunks > 0) {
                    Spacer(Modifier.height(6.dp))
                    LinearProgressIndicator(
                        progress = { s.receipted.toFloat() / s.chunks },
                        color = WaitAmber,
                        trackColor = WaitAmber.copy(alpha = 0.2f),
                        modifier = Modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(2.dp)),
                    )
                }
                val note = s.problem ?: s.stopReason?.takeIf { s.interrupted || it.isNotBlank() }
                if (note != null) {
                    Spacer(Modifier.height(4.dp))
                    Text(note, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

// Shared pieces ----------------------------------------------------------------------

enum class Tone { Info, Error }

@Composable
fun Notice(
    icon: ImageVector,
    title: String,
    body: String,
    action: String? = null,
    onAction: (() -> Unit)? = null,
    tone: Tone = Tone.Info,
) {
    val bg = if (tone == Tone.Error) MaterialTheme.colorScheme.errorContainer else MaterialTheme.colorScheme.secondaryContainer
    val fg = if (tone == Tone.Error) MaterialTheme.colorScheme.onErrorContainer else MaterialTheme.colorScheme.onSecondaryContainer
    Surface(shape = RoundedCornerShape(20.dp), color = bg, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(start = 16.dp, top = 14.dp, bottom = 14.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, tint = fg)
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.titleSmall, color = fg)
                Text(body, style = MaterialTheme.typography.bodySmall, color = fg)
            }
            if (action != null && onAction != null) TextButton(onClick = onAction) { Text(action) }
        }
    }
}

fun clock(seconds: Long): String {
    val h = seconds / 3600
    val m = seconds % 3600 / 60
    val s = seconds % 60
    return if (h > 0) "%d:%02d:%02d".format(h, m, s) else "%d:%02d".format(m, s)
}

fun lengthLabel(seconds: Long): String = when {
    seconds < 60 -> "$seconds s"
    seconds < 3600 -> "${seconds / 60} min"
    else -> "${seconds / 3600} h ${seconds % 3600 / 60} min"
}

fun dateLabel(ms: Long): String = SimpleDateFormat("EEE d MMM, HH:mm", Locale.getDefault()).format(Date(ms))
