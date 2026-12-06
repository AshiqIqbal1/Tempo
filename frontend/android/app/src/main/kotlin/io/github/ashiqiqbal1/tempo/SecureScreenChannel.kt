package io.github.ashiqiqbal1.tempo

import android.app.Activity
import android.view.WindowManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps the window out of screenshots, screen recordings and the recent apps
 * list while a two-step verification key or backup codes are on it. It only
 * sets or clears FLAG_SECURE; it keeps nothing, sends nothing and logs nothing.
 *
 * Keep the channel name in step with `mfa_ports.dart`.
 */
class SecureScreenChannel(private val activity: Activity) {
    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "set" -> {
                    if (call.argument<Boolean>("on") == true) {
                        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private companion object {
        const val NAME = "tempo/secure_screen"
    }
}
