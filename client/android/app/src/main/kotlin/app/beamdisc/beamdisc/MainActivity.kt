package app.beamdisc.beamdisc

import android.app.AlertDialog
import android.content.DialogInterface
import android.content.pm.PackageManager
import android.text.InputType
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var passwordDialog: AlertDialog? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val television = packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.beamdisc.beamdisc/android_tv")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isTelevision" -> result.success(television)
                    "enterPassword" -> if (television) enterPassword(result) else result.notImplemented()
                    else -> result.notImplemented()
                }
            }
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
