package io.github.ashiqiqbal1.tempo

import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AudioEffect
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * The microphone of the "hey Tempo" wake word. It records 16 kHz mono 16-bit
 * audio and hands it to Dart in 100 ms pieces. Nothing is stored or sent.
 *
 * It records from the video call source (VOICE_COMMUNICATION), with the
 * platform echo canceller and noise suppressor switched on when the phone has
 * them, so that it hears the person from arm's length and over music on the
 * speaker. If that source cannot be opened it falls back to the plain
 * microphone. The detector and the speech recognizer never hold the microphone
 * together: "stop" returns only after the recorder is released.
 *
 * Keep the channel names in step with `wake_word_android.dart`.
 */
class WakeMicChannel(private val context: Context) {
    private var sink: EventChannel.EventSink? = null
    private val main = Handler(Looper.getMainLooper())
    private var record: AudioRecord? = null
    private var worker: Thread? = null
    private var effects: List<AudioEffect> = emptyList()

    @Volatile
    private var running = false

    fun register(engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger
        EventChannel(messenger, "tempo/wake_mic/audio").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    sink = events
                }

                override fun onCancel(arguments: Any?) {
                    sink = null
                }
            },
        )
        MethodChannel(messenger, "tempo/wake_mic").setMethodCallHandler { call, result ->
            when (call.method) {
                "prepare" -> {
                    try {
                        result.success(prepare())
                    } catch (e: Exception) {
                        result.error("prepare", e.message, null)
                    }
                }
                "start" -> {
                    try {
                        result.success(start())
                    } catch (e: Exception) {
                        result.error("start", e.message, null)
                    }
                }
                "stop" -> {
                    stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Copies the model files out of the app's assets, once, and says where. */
    private fun prepare(): String {
        val dir = File(context.filesDir, "wake")
        if (!dir.exists()) dir.mkdirs()
        val loader = FlutterInjector.instance().flutterLoader()
        for (name in FILES) {
            val out = File(dir, name)
            val key = loader.getLookupKeyForAsset("assets/wake/$name")
            context.assets.open(key).use { input ->
                // Copy again only when the size differs (a new model).
                val bytes = input.readBytes()
                if (!out.exists() || out.length() != bytes.size.toLong()) {
                    out.writeBytes(bytes)
                }
            }
        }
        return dir.absolutePath
    }

    @Synchronized
    private fun start(): Map<String, Any> {
        if (running) return info
        val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val size = maxOf(min, CHUNK_BYTES * 4)
        var source = "voice_communication"
        var rec = open(MediaRecorder.AudioSource.VOICE_COMMUNICATION, size)
        if (rec == null) {
            source = "mic"
            rec = open(MediaRecorder.AudioSource.MIC, size)
        }
        if (rec == null) throw IllegalStateException("The microphone could not be opened")
        val fx = mutableListOf<AudioEffect>()
        var echo = false
        var noise = false
        if (AcousticEchoCanceler.isAvailable()) {
            AcousticEchoCanceler.create(rec.audioSessionId)?.let {
                it.enabled = true
                fx.add(it)
                echo = true
            }
        }
        if (NoiseSuppressor.isAvailable()) {
            NoiseSuppressor.create(rec.audioSessionId)?.let {
                it.enabled = true
                fx.add(it)
                noise = true
            }
        }
        effects = fx
        record = rec
        info = mapOf("source" to source, "echoCancel" to echo, "noiseSuppress" to noise)
        rec.startRecording()
        running = true
        val t = Thread {
            val buf = ByteArray(CHUNK_BYTES)
            while (running) {
                var got = 0
                while (running && got < CHUNK_BYTES) {
                    val n = rec.read(buf, got, CHUNK_BYTES - got)
                    if (n <= 0) break
                    got += n
                }
                if (got == CHUNK_BYTES) {
                    val chunk = buf.copyOf()
                    main.post { sink?.success(chunk) }
                } else if (running) {
                    main.post { sink?.error("audio", "The microphone stopped", null) }
                    break
                }
            }
        }
        t.name = "tempo-wake-mic"
        worker = t
        t.start()
        return info
    }

    private var info: Map<String, Any> = emptyMap()

    private fun open(source: Int, size: Int): AudioRecord? = try {
        val rec = AudioRecord(source, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, size)
        if (rec.state == AudioRecord.STATE_INITIALIZED) rec else { rec.release(); null }
    } catch (e: Exception) {
        null
    }

    /** Stops recording and returns once the recorder has been released. */
    @Synchronized
    private fun stop() {
        running = false
        try {
            record?.stop()
        } catch (e: Exception) {
            // Already stopped.
        }
        worker?.join(1000)
        worker = null
        effects.forEach { try { it.release() } catch (e: Exception) { } }
        effects = emptyList()
        record?.release()
        record = null
    }

    private companion object {
        const val RATE = 16000
        const val CHUNK_BYTES = 3200 // 100 ms of 16-bit mono
        val FILES = listOf(
            "encoder.int8.onnx",
            "decoder.int8.onnx",
            "joiner.int8.onnx",
            "tokens.txt",
            "keywords.txt",
        )
    }
}
