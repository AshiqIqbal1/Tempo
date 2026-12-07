package io.github.ashiqiqbal1.tempo

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        CallsChannel(this).register(flutterEngine)
        SecureScreenChannel(this).register(flutterEngine)
        WakeMicChannel(this).register(flutterEngine)
        CallMicChannel(this).register(flutterEngine)
    }
}
