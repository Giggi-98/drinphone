package it.econnet.drinphone

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var sipBridge: LinphoneSipBridge? = null
    private var audioBridge: AndroidAudioBridge? = null
    private var platformChannel: MethodChannel? = null
    private var instanceChannel: MethodChannel? = null
    private var pendingCallLink: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        pendingCallLink = extractCallLink(intent)
        handleAnswer(intent)
    }

    /** "Rispondi" dalla notifica: l'app è in primo piano, si risponde qui. */
    private fun handleAnswer(intent: Intent?): Boolean {
        if (intent?.action != CallForegroundService.ACTION_ANSWER) return false
        val id = intent.getLongExtra(CallForegroundService.EXTRA_CALL_ID, 0L)
        sipBridge?.onNotificationAnswer(id)
        // Consumata: una rotazione non deve rispondere di nuovo.
        intent.action = null
        return true
    }

    /**
     * Indietro sulla schermata principale: l'app va in background invece di
     * chiudersi. Chiudere l'Activity ferma il Core SIP (dispose), quindi la
     * registrazione e le chiamate in corso.
     */
    override fun finish() {
        if (sipBridge != null && !isChangingConfigurations) {
            moveTaskToBack(true)
            return
        }
        super.finish()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        sipBridge?.dispose()
        audioBridge?.dispose()
        platformChannel?.setMethodCallHandler(null)
        instanceChannel?.setMethodCallHandler(null)
        sipBridge = LinphoneSipBridge(this, messenger)
        audioBridge = AndroidAudioBridge(this, messenger)
        val views = flutterEngine.platformViewsController.registry
        views.registerViewFactory("drinphone/video_remote", AndroidVideoViewFactory(false) { sipBridge })
        views.registerViewFactory("drinphone/video_preview", AndroidVideoViewFactory(true) { sipBridge })
        platformChannel = MethodChannel(messenger, "drinphone/platform").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "openUrl" -> result.success(openExternalUrl(call.argument<String>("url")))
                    else -> result.notImplemented()
                }
            }
        }
        instanceChannel = MethodChannel(messenger, "drinphone/instance").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialLink" -> {
                        val link = pendingCallLink
                        pendingCallLink = null
                        result.success(link)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (handleAnswer(intent)) return
        val link = extractCallLink(intent) ?: return
        val channel = instanceChannel
        if (channel != null) {
            pendingCallLink = null
            channel.invokeMethod("open", link)
        } else {
            pendingCallLink = link
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (sipBridge?.onRequestPermissionsResult(requestCode, grantResults) == true) return
        if (audioBridge?.onRequestPermissionsResult(requestCode, grantResults) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        sipBridge?.dispose()
        audioBridge?.dispose()
        platformChannel?.setMethodCallHandler(null)
        instanceChannel?.setMethodCallHandler(null)
        sipBridge = null
        audioBridge = null
        platformChannel = null
        instanceChannel = null
        super.onDestroy()
    }

    private fun openExternalUrl(rawUrl: String?): Boolean {
        val text = rawUrl?.trim() ?: return false
        if (text.isEmpty() || text.length > 2048) return false
        val uri = try {
            Uri.parse(text)
        } catch (_: Exception) {
            return false
        }
        val scheme = uri.scheme?.lowercase()
        if ((scheme != "http" && scheme != "https") || uri.host.isNullOrBlank()) {
            return false
        }
        val viewIntent = Intent(Intent.ACTION_VIEW, uri).apply {
            addCategory(Intent.CATEGORY_BROWSABLE)
        }
        return try {
            startActivity(viewIntent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

    private fun extractCallLink(intent: Intent?): String? {
        val action = intent?.action ?: return null
        if (action != Intent.ACTION_VIEW && action != Intent.ACTION_DIAL) return null
        val data = intent.data ?: return null
        val scheme = data.scheme?.lowercase() ?: return null
        if (scheme != "tel" && scheme != "callto" && scheme != "sip" && scheme != "sips") {
            return null
        }
        val raw = data.toString()
        if (raw.length > 256) return null
        return raw
    }
}
