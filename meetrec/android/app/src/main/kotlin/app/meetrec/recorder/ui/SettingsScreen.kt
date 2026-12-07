package app.meetrec.recorder.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.BatteryChargingFull
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.NetworkCheck
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.SdStorage
import androidx.compose.material.icons.rounded.Computer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import app.meetrec.recorder.BuildConfig
import app.meetrec.recorder.RecorderService
import app.meetrec.recorder.Settings
import app.meetrec.recorder.Store
import app.meetrec.recorder.SyncState

@Composable
fun SettingsScreen(actions: Actions, sync: SyncState, batteryOk: Boolean, onBack: () -> Unit) {
    val ctx = LocalContext.current
    val settings = remember { Settings(ctx) }
    var source by remember { mutableStateOf(settings.audioSource) }
    var keepDays by remember { mutableIntStateOf(settings.keepDays) }
    var pasting by remember { mutableStateOf(false) }
    val unprocessed = remember { RecorderService.unprocessedSupported(ctx) }

    Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 32.dp)) {
        Row(Modifier.padding(start = 4.dp, top = 8.dp, end = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "Back") }
            Text("Settings", style = MaterialTheme.typography.headlineSmall)
        }
        Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Section(Icons.Rounded.Computer, "Desktop") {
                Text(
                    if (settings.paired) settings.desktopUrl else "Not paired",
                    style = MaterialTheme.typography.bodyLarge,
                )
                sync.message?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                }
                Text(
                    "On the desktop, run `meetrec phone pair` and scan the code it shows. The phone's camera app can scan it too.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(4.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilledTonalButton(onClick = actions.scanPairing) {
                        Icon(Icons.Rounded.QrCodeScanner, null, Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("Scan code")
                    }
                    OutlinedButton(onClick = { pasting = true }) {
                        Icon(Icons.Rounded.ContentPaste, null, Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("Paste link")
                    }
                }
                if (settings.paired) {
                    OutlinedButton(onClick = actions.testConnection) {
                        Icon(Icons.Rounded.NetworkCheck, null, Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("Test connection")
                    }
                }
            }

            Section(Icons.Rounded.Mic, "Microphone") {
                SourceOption("Voice recognition", "Recommended. The phone does no level or noise processing.", source == Settings.SOURCE_VOICE, true) {
                    source = Settings.SOURCE_VOICE
                    settings.audioSource = source
                }
                SourceOption(
                    "Unprocessed",
                    if (unprocessed) "The raw microphone. Often quieter; try it if far voices sound processed." else "This phone does not offer it.",
                    source == Settings.SOURCE_UNPROCESSED,
                    unprocessed,
                ) {
                    source = Settings.SOURCE_UNPROCESSED
                    settings.audioSource = source
                }
                SourceOption("Standard", "The phone's normal recording microphone.", source == Settings.SOURCE_MIC, true) {
                    source = Settings.SOURCE_MIC
                    settings.audioSource = source
                }
                Text("Applies to the next recording.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }

            Section(Icons.Rounded.SdStorage, "Storage") {
                val free = Store.freeBytes(ctx) / 1_000_000_000
                Text(
                    "$free GB free. An hour of recording takes about 115 MB.",
                    style = MaterialTheme.typography.bodyMedium,
                )
                Text("Keep audio on the phone after the desktop has it:", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (d in listOf(0, 1, 3, 7, 30)) {
                        FilterChip(
                            selected = keepDays == d,
                            onClick = {
                                keepDays = d
                                settings.keepDays = d
                            },
                            label = { Text(if (d == 0) "No" else "$d d") },
                            shape = RoundedCornerShape(12.dp),
                        )
                    }
                }
            }

            Section(Icons.Rounded.BatteryChargingFull, "Battery") {
                Text(
                    if (batteryOk) {
                        "meetrec may run without battery limits."
                    } else {
                        "Android may limit meetrec in the background. Allow it, and in One UI set Battery to Unrestricted."
                    },
                    style = MaterialTheme.typography.bodyMedium,
                )
                if (!batteryOk) {
                    FilledTonalButton(onClick = actions.fixBattery) { Text("Allow") }
                }
            }

            Text(
                "meetrec ${BuildConfig.VERSION_NAME}. Plain HTTP allowed to: ${BuildConfig.CLEARTEXT_HOSTS.ifEmpty { "no host" }}.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 4.dp, vertical = 8.dp),
            )
        }
    }

    if (pasting) {
        var text by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { pasting = false },
            title = { Text("Paste pairing link") },
            text = {
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it },
                    placeholder = { Text("meetrec://pair?url=…") },
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    pasting = false
                    actions.pairFromText(text)
                }) { Text("Pair") }
            },
            dismissButton = { TextButton(onClick = { pasting = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun Section(icon: ImageVector, title: String, content: @Composable () -> Unit) {
    Surface(shape = RoundedCornerShape(24.dp), color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(icon, null, tint = MaterialTheme.colorScheme.primary)
                Spacer(Modifier.width(10.dp))
                Text(title, style = MaterialTheme.typography.titleMedium)
            }
            Spacer(Modifier.height(4.dp))
            content()
        }
    }
}

@Composable
private fun SourceOption(title: String, body: String, selected: Boolean, enabled: Boolean, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth()
            .selectable(selected = selected, enabled = enabled, role = Role.RadioButton, onClick = onClick)
            .padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioButton(selected = selected, onClick = null, enabled = enabled)
        Spacer(Modifier.width(8.dp))
        Column {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Text(body, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
