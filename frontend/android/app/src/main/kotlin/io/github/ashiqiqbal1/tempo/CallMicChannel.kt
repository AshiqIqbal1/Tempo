package io.github.ashiqiqbal1.tempo

import android.Manifest
import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AudioEffect
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

/**
 * The video call microphone: the app captures the audio itself with the video
 * call source (VOICE_COMMUNICATION, with the phone's echo canceller, noise
 * suppressor and gain control attached where it has them) and feeds it to the
 * phone's own SpeechRecognizer through RecognizerIntent.EXTRA_AUDIO_SOURCE,
 * which Android 13 added. The recognizer is the one the app already uses; the
 * audio is only handed to it through a pipe, never stored and never sent
 * anywhere else. Below Android 13, or when anything here cannot start, the
 * answer says so and Dart listens the old way (`device_voice.dart`).
 *
 * The microphone is open only between a successful `start` and the end of that
 * listen: it is let go on stop, cancel, an error, a result, and when the app
 * is paused. It never stays open while idle. The log lines (tag TempoCallMic)
 * say which source and effects were used and how a listen ended, never words.
 *
 * All the logic that can be tested without Android is in [CallMicLogic]. Keep
 * the channel name and the messages in step with `call_mic.dart`.
 */
class CallMicChannel(private val activity: Activity) {
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var session: Session? = null

    fun register(engine: FlutterEngine) {
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, NAME)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> result.success(
                    start(
                        pauseMs = call.argument<Int>("pauseForMs") ?: 2000,
                        listenMs = call.argument<Int>("listenForMs") ?: 30000,
                    ),
                )
                "stop" -> {
                    session?.stop()
                    result.success(null)
                }
                "cancel" -> {
                    releaseSession("cancel")
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // A paused app never keeps the microphone, whatever Dart is doing.
        activity.application.registerActivityLifecycleCallbacks(lifecycle)
    }

    private val lifecycle = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityPaused(a: Activity) {
            if (a === activity) session?.pausedByApp()
        }

        override fun onActivityDestroyed(a: Activity) {
            if (a !== activity) return
            releaseSession("destroyed")
            activity.application.unregisterActivityLifecycleCallbacks(this)
        }

        override fun onActivityCreated(a: Activity, b: Bundle?) {}
        override fun onActivityStarted(a: Activity) {}
        override fun onActivityResumed(a: Activity) {}
        override fun onActivityStopped(a: Activity) {}
        override fun onActivitySaveInstanceState(a: Activity, b: Bundle) {}
    }

    private fun start(pauseMs: Int, listenMs: Int): String {
        // One listen at a time: an earlier one is let go first.
        releaseSession("restart")
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            Log.i(TAG, "not used: below_api_33")
            return "below_api_33"
        }
        val refusal = CallMicLogic.refusal(
            sdk = Build.VERSION.SDK_INT,
            micAllowed = ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.RECORD_AUDIO,
            ) == PackageManager.PERMISSION_GRANTED,
            recognitionAvailable = SpeechRecognizer.isRecognitionAvailable(activity),
        )
        if (refusal != null) {
            Log.i(TAG, "not used: $refusal")
            return refusal
        }
        val s = Session(pauseMs, listenMs)
        session = s
        val answer = try {
            s.open()
        } catch (e: Exception) {
            Log.i(TAG, "not used: ${e.javaClass.simpleName}")
            "failed"
        }
        if (answer != STARTED) {
            s.release("not started")
            if (session === s) session = null
        }
        return answer
    }

    private fun releaseSession(why: String) {
        val s = session ?: return
        session = null
        s.release(why)
    }

    private fun send(method: String, args: Any?) {
        channel?.invokeMethod(method, args)
    }

    /** One listen: the open microphone, its pipe and the recognizer on it. */
    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private inner class Session(private val pauseMs: Int, private val listenMs: Int) :
        RecognitionListener {
        private var record: AudioRecord? = null
        private val effects = mutableListOf<AudioEffect>()
        private var pipeRead: ParcelFileDescriptor? = null
        private var recognizer: SpeechRecognizer? = null

        @Volatile private var closed = false
        private var recording = false
        private var resultSent = false
        private var ready = false
        private var peakLevel = CallMicLogic.LEVEL_FLOOR

        private val readyGuard = Runnable {
            if (!ready) fail("error_client", "recognizer never became ready")
        }
        private val listenGuard = Runnable { stop() }
        private val endGuard = Runnable { finishQuiet("no result after end of speech") }

        fun open(): String {
            val format = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(CallMicLogic.SAMPLE_RATE)
                .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                .build()
            val min = AudioRecord.getMinBufferSize(
                CallMicLogic.SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            if (min <= 0) return "mic_unavailable"
            val rec = try {
                AudioRecord.Builder()
                    .setAudioSource(MediaRecorder.AudioSource.VOICE_COMMUNICATION)
                    .setAudioFormat(format)
                    .setBufferSizeInBytes(maxOf(min * 2, CHUNK * 4))
                    .build()
            } catch (e: Exception) {
                return "mic_unavailable"
            }
            record = rec
            if (rec.state != AudioRecord.STATE_INITIALIZED) return "mic_unavailable"

            val aec = attach(AcousticEchoCanceler.isAvailable()) { AcousticEchoCanceler.create(rec.audioSessionId) }
            val ns = attach(NoiseSuppressor.isAvailable()) { NoiseSuppressor.create(rec.audioSessionId) }
            val agc = attach(AutomaticGainControl.isAvailable()) { AutomaticGainControl.create(rec.audioSessionId) }

            val pipe = try {
                ParcelFileDescriptor.createPipe()
            } catch (e: IOException) {
                return "mic_unavailable"
            }
            pipeRead = pipe[0]
            val writeEnd = pipe[1]

            val rc = SpeechRecognizer.createSpeechRecognizer(activity)
            recognizer = rc
            rc.setRecognitionListener(this)

            rec.startRecording()
            if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                writeEnd.close()
                return "mic_unavailable"
            }
            recording = true
            Thread({ pump(rec, writeEnd) }, "tempo-call-mic").apply {
                isDaemon = true
                start()
            }

            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, activity.packageName)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 5)
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, pauseMs.toLong())
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, pipe[0])
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, CallMicLogic.SAMPLE_RATE)
            }
            rc.startListening(intent)
            main.postDelayed(readyGuard, READY_WAIT_MS)
            main.postDelayed(listenGuard, listenMs.toLong())
            Log.i(TAG, "mode=video_call source=VOICE_COMMUNICATION rate=${CallMicLogic.SAMPLE_RATE} aec=$aec ns=$ns agc=$agc")
            return STARTED
        }

        private fun attach(available: Boolean, create: () -> AudioEffect?): Boolean {
            if (!available) return false
            return try {
                val e = create() ?: return false
                e.enabled = true
                effects.add(e)
                true
            } catch (e: Exception) {
                false
            }
        }

        /** Carries the captured audio to the recognizer until the microphone is let go. */
        private fun pump(rec: AudioRecord, writeEnd: ParcelFileDescriptor) {
            val buf = ByteArray(CHUNK)
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(writeEnd).use { out ->
                    while (!closed) {
                        val n = rec.read(buf, 0, buf.size)
                        if (n <= 0) break
                        val level = CallMicLogic.level(buf, n)
                        main.post { onLevel(level) }
                        out.write(buf, 0, n)
                    }
                }
            } catch (e: Exception) {
                // The recognizer closed its end, or the microphone was let go.
            }
        }

        private fun onLevel(level: Float) {
            if (closed) return
            if (level > peakLevel) peakLevel = level
            send("level", level.toDouble())
        }

        /** Ends the audio: the recognizer sees the end and sends what it heard. */
        fun stop() {
            if (closed) return
            main.removeCallbacks(listenGuard)
            stopCapture()
            recognizer?.stopListening()
            main.removeCallbacks(endGuard)
            main.postDelayed(endGuard, STOP_WAIT_MS)
        }

        fun pausedByApp() {
            if (closed) return
            finishQuiet("app paused")
        }

        private fun stopCapture() {
            if (recording) {
                recording = false
                try {
                    record?.stop()
                } catch (e: IllegalStateException) {
                    // Not recording.
                }
            }
            effects.forEach { it.release() }
            effects.clear()
            record?.release()
            record = null
        }

        /** Tells Dart the listen is over, with a result or without, then lets go. */
        private fun finishQuiet(why: String) {
            if (closed) return
            send("status", "notListening")
            send("status", if (resultSent) "done" else "doneNoResult")
            release(why)
            if (session === this) session = null
        }

        private fun fail(error: String, why: String) {
            if (closed) return
            send("error", error)
            release(why)
            if (session === this) session = null
        }

        fun release(why: String) {
            if (closed) return
            closed = true
            main.removeCallbacks(readyGuard)
            main.removeCallbacks(listenGuard)
            main.removeCallbacks(endGuard)
            stopCapture()
            try {
                recognizer?.cancel()
                recognizer?.destroy()
            } catch (e: Exception) {
                // Already gone.
            }
            recognizer = null
            try {
                pipeRead?.close()
            } catch (e: IOException) {
                // Already closed.
            }
            pipeRead = null
            Log.i(TAG, "released: $why")
        }

        override fun onReadyForSpeech(params: Bundle?) {
            ready = true
            main.removeCallbacks(readyGuard)
        }

        override fun onBeginningOfSpeech() {
            main.removeCallbacks(endGuard)
        }

        override fun onEndOfSpeech() {
            // The recognizer owes a result; if none comes, the listen is ended.
            main.removeCallbacks(endGuard)
            main.postDelayed(endGuard, END_WAIT_MS)
        }

        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEvent(eventType: Int, params: Bundle?) {}

        override fun onPartialResults(partialResults: Bundle?) = results(partialResults, false)

        override fun onResults(results: Bundle?) {
            results(results, true)
            finishQuiet("result")
        }

        private fun results(bundle: Bundle?, final: Boolean) {
            if (closed) return
            val b = bundle ?: return
            val words = b.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
            if (words.isNullOrEmpty()) return
            val scores = b.getFloatArray(SpeechRecognizer.CONFIDENCE_SCORES)
            resultSent = true
            send(
                "result",
                mapOf(
                    "words" to words,
                    "confidence" to (scores?.firstOrNull()?.toDouble() ?: -1.0),
                    "final" to final,
                    "segmentDone" to (!final && b.getBoolean("final_result", false)),
                ),
            )
        }

        override fun onError(error: Int) {
            val name = CallMicLogic.errorName(error, peakLevel)
            Log.i(TAG, "recognizer error: $name")
            fail(name, "error")
        }
    }

    companion object {
        const val NAME = "tempo/call_mic"
        private const val TAG = "TempoCallMic"
        private const val STARTED = "started"

        /** 100 ms of 16 kHz mono 16-bit audio. */
        private const val CHUNK = 3200

        /** A recognizer that has not said it is ready by now is not taking the audio. */
        private const val READY_WAIT_MS = 4000L

        /** How long a recognizer is given to answer after the audio ended. */
        private const val STOP_WAIT_MS = 4000L
        private const val END_WAIT_MS = 4000L
    }
}
