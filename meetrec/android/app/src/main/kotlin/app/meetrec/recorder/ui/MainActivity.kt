package app.meetrec.recorder.ui

import android.Manifest
import android.annotation.SuppressLint
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings as AndroidSettings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.mutableStateOf
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import app.meetrec.recorder.DesktopClient
import app.meetrec.recorder.Pairing
import app.meetrec.recorder.RecorderService
import app.meetrec.recorder.Settings
import app.meetrec.recorder.SyncStatus
import app.meetrec.recorder.Uploads
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    companion object {
        /** Set by the "stopped by the phone" notification: continue that recording. */
        const val EXTRA_CONTINUE = "continue"
    }

    /** A pairing link waiting for the person to confirm it. */
    private val pendingPairing = mutableStateOf<Pairing?>(null)
    private val message = mutableStateOf<String?>(null)
    private val battery = mutableStateOf(true)
    private var startAfterPermission: (() -> Unit)? = null

    private val askPermissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { _ ->
        // Check the permission itself: the result lists only what was asked this time.
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            startAfterPermission?.invoke()
        } else {
            message.value = "meetrec needs the microphone to record. Allow it in Android settings."
        }
        startAfterPermission = null
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        handleIntent(intent)
        setContent {
            MeetrecTheme {
                App(
                    actions = Actions(
                        start = { title, speakers -> startRecording(title, speakers) },
                        stop = { RecorderService.stop(this) },
                        syncNow = { Uploads.syncNow(this) },
                        scanPairing = ::scanPairing,
                        pairFromText = { text ->
                            Pairing.parse(text)?.let { pendingPairing.value = it }
                                ?: run { message.value = "That is not a meetrec pairing link." }
                        },
                        confirmPairing = ::confirmPairing,
                        cancelPairing = { pendingPairing.value = null },
                        testConnection = ::testConnection,
                        fixBattery = ::askBatteryExemption,
                        dismissMessage = { message.value = null },
                    ),
                    pendingPairing = pendingPairing.value,
                    message = message.value,
                    batteryOk = battery.value,
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        // Read again here: the person may come back from the battery settings screen.
        battery.value = batteryOk()
        Uploads.kick(this)
    }

    private fun handleIntent(intent: Intent?) {
        intent?.getStringExtra(EXTRA_CONTINUE)?.let { lostId ->
            intent.removeExtra(EXTRA_CONTINUE)
            val m = app.meetrec.recorder.Store.get(this, lostId)?.meta()
            val title = RecorderService.continuedTitle(m?.optString("title").orEmpty())
            startRecording(title, m?.optInt("speakers") ?: 0, lostId)
            return
        }
        val data = intent?.data ?: return
        Pairing.parse(data.toString())?.let { pendingPairing.value = it }
    }

    private fun startRecording(title: String, speakers: Int, continues: String? = null) {
        val needed = listOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS)
            .filter { ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED }
        val go = {
            Settings(this).lastSpeakers = speakers
            RecorderService.start(this, title, speakers, continues)
        }
        if (needed.isEmpty()) {
            go()
        } else {
            startAfterPermission = go
            askPermissions.launch(needed.toTypedArray())
        }
    }

    private fun scanPairing() {
        val options = GmsBarcodeScannerOptions.Builder()
            .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
            .enableAutoZoom()
            .build()
        GmsBarcodeScanning.getClient(this, options).startScan()
            .addOnSuccessListener { code ->
                val p = code.rawValue?.let { Pairing.parse(it) }
                if (p != null) pendingPairing.value = p else message.value = "That QR code is not a meetrec pairing link."
            }
            .addOnFailureListener { message.value = "The scanner did not start: ${it.message}" }
    }

    private fun confirmPairing() {
        val p = pendingPairing.value ?: return
        pendingPairing.value = null
        val s = Settings(this)
        s.desktopUrl = p.url
        s.token = p.token
        testConnection()
    }

    private fun testConnection() {
        val s = Settings(this)
        if (!s.paired) return
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { DesktopClient(s.desktopUrl, s.token).ping() }
            }
            result.onSuccess {
                val gb = it.optLong("free_bytes") / 1_000_000_000
                SyncStatus.update { st -> st.copy(reachable = true, message = null, lastOkMs = System.currentTimeMillis()) }
                message.value = "Connected to the desktop ($gb GB free)."
                Uploads.syncNow(this@MainActivity)
            }.onFailure {
                SyncStatus.update { st -> st.copy(reachable = false, message = DesktopClient.explain(it)) }
                message.value = DesktopClient.explain(it)
            }
        }
    }

    private fun batteryOk(): Boolean =
        getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)

    @SuppressLint("BatteryLife")
    private fun askBatteryExemption() {
        // Sideloaded on one phone, so asking directly is fine. One UI also needs the app
        // set to "Unrestricted" under Battery, which this screen leads to.
        runCatching {
            startActivity(
                Intent(AndroidSettings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                    .setData(Uri.parse("package:$packageName")),
            )
        }.onFailure {
            startActivity(Intent(AndroidSettings.ACTION_APPLICATION_DETAILS_SETTINGS).setData(Uri.parse("package:$packageName")))
        }
    }
}

/** Everything the screens can ask the activity to do. */
data class Actions(
    val start: (title: String, speakers: Int) -> Unit,
    val stop: () -> Unit,
    val syncNow: () -> Unit,
    val scanPairing: () -> Unit,
    val pairFromText: (String) -> Unit,
    val confirmPairing: () -> Unit,
    val cancelPairing: () -> Unit,
    val testConnection: () -> Unit,
    val fixBattery: () -> Unit,
    val dismissMessage: () -> Unit,
)
