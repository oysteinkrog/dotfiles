package app.meetrec.recorder.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.meetrec.recorder.Pairing
import app.meetrec.recorder.RecorderState
import app.meetrec.recorder.Store
import app.meetrec.recorder.Summary
import app.meetrec.recorder.SyncStatus
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

@Composable
fun App(actions: Actions, pendingPairing: Pairing?, message: String?, batteryOk: Boolean) {
    val ctx = LocalContext.current
    val rec by RecorderState.state.collectAsStateWithLifecycle()
    val sync by SyncStatus.state.collectAsStateWithLifecycle()
    // The list is read from the files, so it shows the truth even after a crash.
    val recordings by produceState(emptyList<Summary>()) {
        while (true) {
            value = withContext(Dispatchers.IO) { Store.all(ctx).map { it.summary() } }
            delay(1000)
        }
    }
    var showSettings by rememberSaveable { mutableStateOf(false) }
    val snackbar = remember { SnackbarHostState() }
    LaunchedEffect(message) {
        if (message != null) {
            snackbar.showSnackbar(message)
            actions.dismissMessage()
        }
    }
    BackHandler(enabled = showSettings) { showSettings = false }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbar) },
        containerColor = MaterialTheme.colorScheme.surface,
    ) { pad ->
        Box(Modifier.fillMaxSize().padding(pad)) {
            AnimatedContent(
                targetState = showSettings,
                transitionSpec = {
                    if (targetState) {
                        (slideInHorizontally { it / 3 } + fadeIn()) togetherWith fadeOut()
                    } else {
                        fadeIn() togetherWith (slideOutHorizontally { it / 3 } + fadeOut())
                    }
                },
                label = "screen",
            ) { settings ->
                if (settings) {
                    SettingsScreen(actions = actions, sync = sync, batteryOk = batteryOk, onBack = { showSettings = false })
                } else {
                    HomeScreen(
                        rec = rec,
                        sync = sync,
                        recordings = recordings,
                        batteryOk = batteryOk,
                        actions = actions,
                        openSettings = { showSettings = true },
                    )
                }
            }
        }
    }

    if (pendingPairing != null) {
        AlertDialog(
            onDismissRequest = actions.cancelPairing,
            title = { Text("Pair with this desktop?") },
            text = {
                Text(
                    "Recordings will be sent to ${pendingPairing.url}. " +
                        "Only pair with a code you just made with `meetrec phone pair`.",
                )
            },
            confirmButton = { TextButton(onClick = actions.confirmPairing) { Text("Pair") } },
            dismissButton = { TextButton(onClick = actions.cancelPairing) { Text("Cancel") } },
        )
    }
}

/** Slides a block in and out vertically. */
@Composable
fun Reveal(visible: Boolean, content: @Composable () -> Unit) {
    AnimatedVisibility(
        visible = visible,
        enter = expandVertically() + fadeIn(),
        exit = shrinkVertically() + fadeOut(),
    ) { content() }
}
