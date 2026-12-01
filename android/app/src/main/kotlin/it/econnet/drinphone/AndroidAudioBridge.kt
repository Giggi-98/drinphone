package it.econnet.drinphone

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaPlayer
import android.media.MediaRecorder
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max

/**
 * Ponte nativo Android per [InAppAudioPlayer] (`MediaPlayer`) e
 * [MicEchoTester] (`AudioRecord` PCM 16-bit 16 kHz mono -> `.wav`), senza
 * dipendenze esterne.
 */
class AndroidAudioBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "drinphone/audio"
        private const val REQ_ECHO_MIC = 4102
        private const val SAMPLE_RATE = 16000
        // Limite di sicurezza (~60 s mono 16 kHz 16-bit) per evitare crescita illimitata.
        private const val MAX_PCM_BYTES = SAMPLE_RATE * 2 * 60
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    private var player: MediaPlayer? = null
    private var completed = false

    private var audioRecord: AudioRecord? = null
    private var recordThread: Thread? = null
    @Volatile
    private var recording = false
    private val pcmLock = Any()
    private var pcmBuffer = ByteArrayOutputStream()
    private var pendingMicAction: ((Boolean) -> Unit)? = null

    init {
        channel.setMethodCallHandler(this)
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQ_ECHO_MIC) return false
        val cb = pendingMicAction ?: return true
        pendingMicAction = null
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        cb(granted)
        return true
    }

    private fun ensureMicPermission(onReady: (Boolean) -> Unit) {
        if (ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.RECORD_AUDIO,
            ) == PackageManager.PERMISSION_GRANTED
        ) {
            onReady(true)
            return
        }
        pendingMicAction?.invoke(false)
        pendingMicAction = onReady
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.RECORD_AUDIO),
            REQ_ECHO_MIC,
        )
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "open" -> {
                    val path = call.argument<String>("path") ?: ""
                    val file = File(path)
                    if (!file.exists()) {
                        result.error("not_found", "File audio non trovato", null)
                        return
                    }
                    closePlayer()
                    completed = false
                    val mp = MediaPlayer().apply {
                        setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_MEDIA)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                .build()
                        )
                        setDataSource(file.absolutePath)
                        setOnCompletionListener { completed = true }
                        prepare()
                    }
                    player = mp
                    result.success(mp.duration)
                }
                "play" -> {
                    val mp = player
                    if (mp != null) {
                        completed = false
                        mp.seekTo(0)
                        mp.start()
                    }
                    result.success(null)
                }
                "pause" -> {
                    val mp = player
                    if (mp != null && mp.isPlaying) mp.pause()
                    result.success(null)
                }
                "resume" -> {
                    val mp = player
                    if (mp != null) {
                        completed = false
                        mp.start()
                    }
                    result.success(null)
                }
                "seek" -> {
                    val ms = (call.argument<Number>("ms"))?.toInt() ?: 0
                    val mp = player
                    if (mp != null) {
                        completed = false
                        mp.seekTo(ms.coerceAtLeast(0))
                    }
                    result.success(null)
                }
                "positionMs" -> {
                    val mp = player
                    val pos = when {
                        mp == null -> 0
                        completed -> mp.duration
                        else -> mp.currentPosition
                    }
                    result.success(pos)
                }
                "mode" -> {
                    val mp = player
                    val m = when {
                        mp == null || completed -> "stopped"
                        mp.isPlaying -> "playing"
                        else -> "paused"
                    }
                    result.success(m)
                }
                "close" -> {
                    closePlayer()
                    result.success(null)
                }
                "echoStart" -> {
                    ensureMicPermission { granted ->
                        if (!granted) {
                            result.error("permission_denied", "Permesso microfono negato", null)
                            return@ensureMicPermission
                        }
                        try {
                            startEchoRecording()
                            result.success(null)
                        } catch (e: Throwable) {
                            stopEchoInternal()
                            result.error("echo_error", e.message ?: e.javaClass.simpleName, null)
                        }
                    }
                }
                "echoStopAndSave" -> {
                    val outputPath = call.argument<String>("outputPath") ?: ""
                    if (outputPath.isEmpty()) {
                        stopEchoInternal()
                        result.error("invalid_path", "Percorso file audio non valido", null)
                        return
                    }
                    stopAndSaveWav(outputPath)
                    result.success(null)
                }
                "echoCancel" -> {
                    stopEchoInternal()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Throwable) {
            result.error("audio_error", e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun closePlayer() {
        val mp = player
        player = null
        completed = false
        if (mp != null) {
            try {
                if (mp.isPlaying) mp.stop()
            } catch (_: Throwable) {}
            try {
                mp.release()
            } catch (_: Throwable) {}
        }
    }

    private fun startEchoRecording() {
        stopEchoInternal()
        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) {
            throw IllegalStateException("AudioRecord non supportato su questo dispositivo")
        }
        val bufSize = max(minBuf * 2, 4096)
        val rec = AudioRecord(
            MediaRecorder.AudioSource.MIC,
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            bufSize,
        )
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            rec.release()
            throw IllegalStateException("Inizializzazione microfono non riuscita")
        }
        synchronized(pcmLock) {
            pcmBuffer = ByteArrayOutputStream()
        }
        audioRecord = rec
        recording = true
        rec.startRecording()
        recordThread = Thread {
            val chunk = ByteArray(bufSize)
            while (recording) {
                val read = rec.read(chunk, 0, chunk.size)
                if (read > 0) {
                    synchronized(pcmLock) {
                        if (pcmBuffer.size() + read <= MAX_PCM_BYTES) {
                            pcmBuffer.write(chunk, 0, read)
                        }
                    }
                }
            }
        }.apply {
            name = "DrinPhone-EchoRecord"
            start()
        }
    }

    private fun stopEchoInternal() {
        recording = false
        try {
            recordThread?.join(1500)
        } catch (_: InterruptedException) {}
        recordThread = null
        val rec = audioRecord
        audioRecord = null
        if (rec != null) {
            try {
                rec.stop()
            } catch (_: Throwable) {}
            try {
                rec.release()
            } catch (_: Throwable) {}
        }
        synchronized(pcmLock) {
            pcmBuffer = ByteArrayOutputStream()
        }
    }

    private fun stopAndSaveWav(outputPath: String) {
        recording = false
        try {
            recordThread?.join(1500)
        } catch (_: InterruptedException) {}
        recordThread = null
        val rec = audioRecord
        audioRecord = null
        if (rec != null) {
            try {
                rec.stop()
            } catch (_: Throwable) {}
            try {
                rec.release()
            } catch (_: Throwable) {}
        }
        val pcm = synchronized(pcmLock) {
            val data = pcmBuffer.toByteArray()
            pcmBuffer = ByteArrayOutputStream()
            data
        }
        val out = File(outputPath)
        out.parentFile?.mkdirs()
        FileOutputStream(out).use { fos ->
            fos.write(wavHeader(pcm.size))
            fos.write(pcm)
        }
    }

    private fun wavHeader(pcmBytes: Int): ByteArray {
        val channels = 1
        val bitsPerSample = 16
        val byteRate = SAMPLE_RATE * channels * bitsPerSample / 8
        val blockAlign = channels * bitsPerSample / 8
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt(36 + pcmBytes)
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(1.toShort()) // PCM
        header.putShort(channels.toShort())
        header.putInt(SAMPLE_RATE)
        header.putInt(byteRate)
        header.putShort(blockAlign.toShort())
        header.putShort(bitsPerSample.toShort())
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(pcmBytes)
        return header.array()
    }

    fun dispose() {
        stopEchoInternal()
        closePlayer()
    }
}
