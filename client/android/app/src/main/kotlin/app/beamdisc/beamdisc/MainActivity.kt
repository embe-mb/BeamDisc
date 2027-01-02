package app.beamdisc.beamdisc

import android.app.AlertDialog
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.DialogInterface
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.text.InputType
import android.util.Log
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.webkit.MimeTypeMap
import android.widget.EditText
import android.widget.FrameLayout
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var passwordDialog: AlertDialog? = null
    private var channel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The volume buttons change the media volume, playing or not. Android
        // sends that to whatever is connected: speaker, headphones, Bluetooth.
        volumeControlStream = AudioManager.STREAM_MUSIC
        // No frame around the whole app when a remote or keyboard is used:
        // the app marks what's chosen itself.
        findViewById<View>(FLUTTER_VIEW_ID)?.defaultFocusHighlightEnabled = false
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) return
        // Coming back from another app after using the touchscreen, Android
        // focuses nothing, and the first key of a remote or keyboard was lost.
        findViewById<View>(FLUTTER_VIEW_ID)?.let { if (!it.isFocused) it.requestFocus() }
    }

    // Flutter's newer renderer (Impeller) shows no video, or only its shapes in
    // false colours, on NVIDIA's Tegra chips: the SHIELD TV
    // (github.com/flutter/flutter/issues/159503). Its older one works there.
    override fun getFlutterEngineFlags(): List<String> {
        val flags = super.getFlutterEngineFlags()
        // (A file named "older-renderer" in the app's folder on shared storage
        // does the same on any device, to try it there.)
        val older = isTegra() || File(getExternalFilesDir(null), "older-renderer").exists()
        if (older) Log.i("BeamDisc", "using Flutter's older renderer")
        return if (older) flags + "--enable-impeller=false" else flags
    }

    private fun isTegra() =
        Build.MANUFACTURER.equals("NVIDIA", ignoreCase = true) ||
            Build.HARDWARE.contains("tegra", ignoreCase = true) ||
            Build.BOARD.contains("tegra", ignoreCase = true)

    override fun onDestroy() {
        setPlaying(false)
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The app's folder on shared storage, created by the app itself so
        // it owns it (developer builds read test settings there).
        getExternalFilesDir(null)
        val television = packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.beamdisc.beamdisc/android_tv")
        channel = ch
        ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "playing" -> { setPlaying(call.arguments == true); result.success(null) }
                    "isTelevision" -> result.success(television)
                    // Unpacking takes a moment the first time.
                    "discJava" -> thread {
                        val home = try {
                            DiscJava.prepare(applicationContext)
                        } catch (e: Exception) {
                            Log.e("BeamDisc", "the Java for disc menus", e)
                            null // discs play without their Java menus
                        }
                        runOnUiThread { result.success(home) }
                    }
                    "saveDownload" -> thread {
                        val place = try {
                            saveDownload(call.argument<String>("name")!!, call.argument<ByteArray>("data")!!)
                        } catch (e: Exception) {
                            Log.e("BeamDisc", "saving a disc's file", e)
                            null
                        }
                        runOnUiThread { if (place != null) result.success(place) else result.error("save", "couldn't be saved", null) }
                    }
                    "displayModes" -> result.success(displayModes())
                    "setDisplayMode" -> {
                        val id = call.arguments as? Int
                        if (id == null) result.error("bad_args", "expected a mode id (0 for the default)", null)
                        else { setDisplayMode(id); result.success(null) }
                    }
                    "enterPassword" -> if (television) enterPassword(result) else result.notImplemented()
                    else -> result.notImplemented()
                }
            }
    }

    /** Put a file from a disc in the device's Downloads, and say where it went. */
    private fun saveDownload(name: String, data: ByteArray): String {
        val plain = name.substringAfterLast('/').substringAfterLast('\\')
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            // Older ones would need to ask for all of the storage: the app's own folder there.
            val folder = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: throw IOException("no storage")
            File(folder, plain).writeBytes(data)
            return folder.path
        }
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(plain.substringAfterLast('.', "").lowercase())
        val at = contentResolver.insert(
            MediaStore.Downloads.EXTERNAL_CONTENT_URI,
            ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, plain)
                put(MediaStore.Downloads.MIME_TYPE, type ?: "application/octet-stream")
            },
        ) ?: throw IOException("no place for it")
        try {
            (contentResolver.openOutputStream(at) ?: throw IOException("can't write it")).use { it.write(data) }
        } catch (e: Exception) {
            contentResolver.delete(at, null, null)
            throw e
        }
        return "Downloads"
    }

    // ---- sharing the device's audio with other apps ----

    private val audio by lazy { getSystemService(Context.AUDIO_SERVICE) as AudioManager }

    private val focusRequest by lazy {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build(),
            )
            .setOnAudioFocusChangeListener { change ->
                when (change) {
                    AudioManager.AUDIOFOCUS_LOSS -> tellPlayer("stop")
                    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> tellPlayer("pause")
                    AudioManager.AUDIOFOCUS_GAIN -> tellPlayer("resume")
                    // Lowering the sound under a notification is Android's job.
                }
            }
            .build()
    }

    // Headphones unplugged, or a Bluetooth speaker gone: pause rather than
    // carry on out loud.
    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) tellPlayer("stop")
        }
    }
    private var holdingAudio = false

    private fun setPlaying(on: Boolean) {
        if (on == holdingAudio) return
        holdingAudio = on
        if (on) {
            audio.requestAudioFocus(focusRequest)
            registerReceiver(unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        } else {
            audio.abandonAudioFocusRequest(focusRequest)
            unregisterReceiver(unplugged)
        }
    }

    private fun tellPlayer(what: String) {
        channel?.invokeMethod("audio", what)
    }

    // ---- the screen ----

    // The screen's modes at its current size: [id, refresh rate] pairs.
    private fun displayModes(): List<List<Any>> {
        // Activity.getDisplay() came with Android 11.
        @Suppress("DEPRECATION")
        val d = (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display else windowManager.defaultDisplay)
            ?: return emptyList()
        val now = d.mode
        return d.supportedModes
            .filter { it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight }
            .map { listOf(it.modeId, it.refreshRate.toDouble()) }
    }

    // Ask for a display mode while this window shows (0: the system's choice).
    private fun setDisplayMode(id: Int) {
        val w = window ?: return
        val a = w.attributes
        if (a.preferredDisplayModeId == id) return
        a.preferredDisplayModeId = id
        w.attributes = a
    }

    private fun enterPassword(result: MethodChannel.Result) {
        if (passwordDialog != null) {
            result.success(null)
            return
        }

        // A native editor lets the TV IME handle the remote's directional keys.
        val builder = AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert)
        val input = EditText(builder.context).apply {
            hint = "Password"
            isSingleLine = true
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            imeOptions = EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI
        }
        val padding = (24 * resources.displayMetrics.density).toInt()
        val content = FrameLayout(builder.context).apply {
            setPadding(padding, 0, padding, 0)
            addView(input, FrameLayout.LayoutParams(-1, -2))
        }

        var submitted = false
        val dialog = builder.setTitle("Enter your BeamDisc password")
            .setView(content)
            .setNegativeButton(android.R.string.cancel, null)
            .setPositiveButton("Sign in") { _, _ ->
                submitted = true
                result.success(input.text.toString())
            }.create()
        dialog.setOnDismissListener {
            passwordDialog = null
            if (!submitted) result.success(null)
        }
        input.setOnEditorActionListener { _, action, _ ->
            if (action == EditorInfo.IME_ACTION_DONE) {
                dialog.getButton(DialogInterface.BUTTON_POSITIVE).performClick()
                true
            } else {
                false
            }
        }
        dialog.window?.setSoftInputMode(
            WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE or
                WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE,
        )
        passwordDialog = dialog
        input.requestFocus()
        dialog.show()
    }
}
