package it.econnet.drinphone

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.TextureView
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.linphone.core.Account
import org.linphone.core.AccountListenerStub
import org.linphone.core.Call
import org.linphone.core.Content
import org.linphone.core.Core
import org.linphone.core.CoreListenerStub
import org.linphone.core.AudioDevice
import org.linphone.core.Event
import org.linphone.core.Factory
import org.linphone.core.LogLevel
import org.linphone.core.MediaDirection
import org.linphone.core.MediaEncryption
import org.linphone.core.MessageWaitingIndication
import org.linphone.core.PayloadType
import org.linphone.core.Privacy
import org.linphone.core.RegistrationState
import org.linphone.core.SubscriptionState
import org.linphone.core.TransportType
import org.linphone.mediastream.video.capture.CaptureTextureView
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Ponte nativo Android tra [SipEngine] (Dart) e `linphone-sdk-android` (AAR).
 * Non scrive password né file `linphonerc` su disco: il Core viene inizializzato
 * con config null e le credenziali restano nello storage sicuro lato Dart.
 */
class LinphoneSipBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, CallForegroundService.Companion.CallActionListener {

    companion object {
        const val METHOD_CHANNEL = "drinphone/sip"
        const val EVENT_CHANNEL = "drinphone/sip_events"
        private const val REQ_CALL_PERMISSIONS = 4101
    }

    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private val mainHandler = Handler(Looper.getMainLooper())

    private var eventSink: EventChannel.EventSink? = null
    private var core: Core? = null
    private var recordingDir: String = ""

    private val accounts = mutableMapOf<String, Account>()
    private val accountHosts = mutableMapOf<String, String>()
    private val accountAors = mutableMapOf<String, String>()
    private val accountRegisterable = mutableMapOf<String, Boolean>()
    private val calls = mutableMapOf<Long, Call>()
    private val callDirections = mutableMapOf<Long, String>()
    private val subscriptions = mutableMapOf<String, Event>()
    private val regSubscriptions = mutableMapOf<String, Event>()
    private val regUnsupported = mutableSetOf<String>()
    private var peerRole: String = "mobile"
    private var peerId: String = ""
    private var pendingPermissionAction: ((Boolean) -> Unit)? = null
    private var remoteVideoView: TextureView? = null
    private var previewVideoView: CaptureTextureView? = null

    init {
        CallForegroundService.actionListener = this
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                eventSink = events
            }

            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
    }

    private val accountListener = object : AccountListenerStub() {
        override fun onMessageWaitingIndicationChanged(
            account: Account,
            mwi: MessageWaitingIndication,
        ) {
            emit(
                mapOf(
                    "type" to "voicemail",
                    "newMessages" to mwi.nbNew,
                    "oldMessages" to mwi.nbOld,
                )
            )
        }
    }

    private val coreListener = object : CoreListenerStub() {
        override fun onAccountRegistrationStateChanged(
            core: Core,
            account: Account,
            state: RegistrationState?,
            message: String,
        ) {
            val id = accountIdOf(account) ?: return
            val status = when (state) {
                RegistrationState.None -> "none"
                RegistrationState.Progress -> "progress"
                RegistrationState.Ok, RegistrationState.Refreshing -> "ok"
                RegistrationState.Cleared -> "cleared"
                RegistrationState.Failed -> "failed"
                null -> "none"
            }
            emit(
                mapOf(
                    "type" to "registration",
                    "accountId" to id,
                    "status" to status,
                    "message" to message,
                )
            )
            when (status) {
                "ok" -> mainHandler.post { watchOwnReg(id) }
                "cleared", "failed" -> mainHandler.post { dropRegSubscription(id) }
            }
        }

        override fun onCallStateChanged(
            core: Core,
            call: Call,
            state: Call.State?,
            message: String,
        ) {
            val id = call.nativePointer
            if (!calls.containsKey(id)) {
                if (state == Call.State.Released) return
                calls[id] = call
                val dir = if (
                    state == Call.State.IncomingReceived ||
                    state == Call.State.PushIncomingReceived
                ) {
                    "incoming"
                } else {
                    "outgoing"
                }
                callDirections[id] = dir
            }
            if (state == Call.State.Released) {
                calls.remove(id)
                callDirections.remove(id)
                syncForegroundService()
                return
            }
            val phase = when (state) {
                Call.State.IncomingReceived,
                Call.State.PushIncomingReceived,
                Call.State.IncomingEarlyMedia -> "incoming"
                Call.State.OutgoingInit,
                Call.State.OutgoingProgress,
                Call.State.OutgoingRinging,
                Call.State.OutgoingEarlyMedia -> "outgoing"
                Call.State.Paused,
                Call.State.PausedByRemote -> "paused"
                Call.State.Error -> "error"
                Call.State.End -> "ended"
                else -> "active"
            }
            val remote = call.remoteAddress
            val callAccount = call.params?.account
            val accId = callAccount?.let { accountIdOf(it) } ?: ""
            emit(
                mapOf(
                    "type" to "call",
                    "id" to id,
                    "phase" to phase,
                    "direction" to (callDirections[id] ?: "outgoing"),
                    "remoteNumber" to (remote?.username ?: ""),
                    "remoteName" to (remote?.displayName ?: ""),
                    "message" to message,
                    "video" to (call.currentParams?.isVideoEnabled == true),
                    "remoteVideo" to (call.remoteParams?.isVideoEnabled == true),
                    "earlyMedia" to (state == Call.State.IncomingEarlyMedia),
                    "accountId" to accId,
                    "inConference" to (call.conference != null),
                    "quality" to call.currentQuality.toDouble(),
                )
            )
            syncForegroundService()
        }

        override fun onTransferStateChanged(
            core: Core,
            transfered: Call,
            newCallState: Call.State?,
        ) {
            if (newCallState == Call.State.Connected || newCallState == Call.State.StreamsRunning) {
                emit(mapOf("type" to "transfer", "ok" to true))
            } else if (newCallState == Call.State.Error) {
                emit(mapOf("type" to "transfer", "ok" to false))
            }
        }

        override fun onAudioDevicesListUpdated(core: Core) {
            emit(mapOf("type" to "audioDevicesChanged"))
        }

        override fun onNotifyReceived(
            core: Core,
            linphoneEvent: Event,
            notifiedEvent: String,
            body: Content?,
        ) {
            if (notifiedEvent == "message-summary") {
                val text = body?.utf8Text ?: ""
                val match = Regex("""Voice-Message:\s*(\d+)/(\d+)""").find(text)
                if (match != null) {
                    emit(
                        mapOf(
                            "type" to "voicemail",
                            "newMessages" to (match.groupValues[1].toIntOrNull() ?: 0),
                            "oldMessages" to (match.groupValues[2].toIntOrNull() ?: 0),
                        )
                    )
                }
                return
            }
            if (notifiedEvent == "reg") {
                val accountId = regAccountOf(linphoneEvent) ?: return
                emit(
                    mapOf(
                        "type" to "notifyReg",
                        "accountId" to accountId,
                        "xml" to (body?.utf8Text ?: ""),
                    )
                )
                return
            }
            if (notifiedEvent != "dialog") return
            val target = subscriptionTargetOf(linphoneEvent) ?: return
            emit(
                mapOf(
                    "type" to "notifyDialog",
                    "target" to target,
                    "xml" to (body?.utf8Text ?: ""),
                )
            )
        }

        override fun onSubscriptionStateChanged(
            core: Core,
            linphoneEvent: Event,
            state: SubscriptionState?,
        ) {
            val regId = regAccountOf(linphoneEvent)
            if (regId != null) {
                if (state != SubscriptionState.Terminated && state != SubscriptionState.Error) return
                val reason = linphoneEvent.reason.toString().lowercase(Locale.US)
                if (reason.contains("badevent") ||
                    reason.contains("forbidden") ||
                    reason.contains("methodnotallowed") ||
                    reason.contains("notimplemented") ||
                    reason.contains("notfound") ||
                    reason.contains("declined")
                ) {
                    regUnsupported.add(regId)
                }
                regSubscriptions.remove(regId)
                emit(mapOf("type" to "regSubEnded", "accountId" to regId))
                return
            }
            val target = subscriptionTargetOf(linphoneEvent) ?: return
            if (state != SubscriptionState.Terminated && state != SubscriptionState.Error) return
            subscriptions.remove(target)
            emit(
                mapOf(
                    "type" to "subEnded",
                    "target" to target,
                    "reason" to linphoneEvent.reason.toString(),
                )
            )
        }
    }

    private fun emit(event: Map<String, Any?>) {
        mainHandler.post { eventSink?.success(event) }
    }

    private fun accountIdOf(account: Account): String? {
        val ptr = account.nativePointer
        return accounts.entries.firstOrNull { it.value.nativePointer == ptr }?.key
    }

    private fun subscriptionTargetOf(ev: Event): String? {
        val ptr = ev.nativePointer
        return subscriptions.entries.firstOrNull { it.value.nativePointer == ptr }?.key
    }

    private fun regAccountOf(ev: Event): String? {
        val ptr = ev.nativePointer
        return regSubscriptions.entries.firstOrNull { it.value.nativePointer == ptr }?.key
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQ_CALL_PERMISSIONS) return false
        val cb = pendingPermissionAction ?: return true
        pendingPermissionAction = null
        val granted = grantResults.isNotEmpty() &&
            grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        cb(granted)
        return true
    }

    private fun ensureCallPermissions(video: Boolean, onReady: (Boolean) -> Unit) {
        val needed = mutableListOf(Manifest.permission.RECORD_AUDIO)
        if (video) needed.add(Manifest.permission.CAMERA)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            needed.add(Manifest.permission.BLUETOOTH_CONNECT)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            needed.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        val missing = needed.filter {
            ContextCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            onReady(true)
            return
        }
        // Richiedi i permessi essenziali (almeno microfono); Bluetooth/camera
        // non bloccanti se negati solo opzionali, ma gestiti nel prompt unico.
        pendingPermissionAction?.invoke(false)
        pendingPermissionAction = { _ ->
            val hasMic = ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.RECORD_AUDIO,
            ) == PackageManager.PERMISSION_GRANTED
            onReady(hasMic)
        }
        ActivityCompat.requestPermissions(activity, missing.toTypedArray(), REQ_CALL_PERMISSIONS)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "start" -> handleStart(call, result)
                "stop" -> {
                    dispose()
                    result.success(null)
                }
                "setAccounts" -> handleSetAccounts(call, result)
                "setPeerIdentity" -> {
                    peerRole = (call.argument<String>("role") ?: "mobile").ifEmpty { "mobile" }
                    peerId = call.argument<String>("peerId") ?: ""
                    core?.setUserAgent("DrinPhone", "0.1.0-$peerRole")
                    result.success(null)
                }
                "setCallOptions" -> handleSetCallOptions(call, result)
                "dial" -> handleDial(call, result)
                "answer" -> handleAnswer(call, result)
                "acceptEarlyMedia" -> handleAcceptEarlyMedia(call, result)
                "hangup" -> {
                    val id = (call.argument<Number>("id"))?.toLong() ?: 0L
                    calls[id]?.terminate()
                    result.success(null)
                }
                "hold" -> {
                    val id = (call.argument<Number>("id"))?.toLong() ?: 0L
                    calls[id]?.pause()
                    result.success(null)
                }
                "resume" -> {
                    val id = (call.argument<Number>("id"))?.toLong() ?: 0L
                    calls[id]?.resume()
                    result.success(null)
                }
                "setMicMuted" -> {
                    val muted = call.argument<Boolean>("muted") ?: false
                    core?.isMicEnabled = !muted
                    result.success(null)
                }
                "sendDtmf" -> {
                    val id = (call.argument<Number>("id"))?.toLong() ?: 0L
                    val digit = call.argument<String>("digit") ?: ""
                    if (digit.isNotEmpty()) calls[id]?.sendDtmf(digit[0])
                    result.success(null)
                }
                "transfer" -> handleTransfer(call, result)
                "transferAttended" -> {
                    val id = (call.argument<Number>("id"))?.toLong() ?: 0L
                    val toId = (call.argument<Number>("toId"))?.toLong() ?: 0L
                    val c1 = calls[id]
                    val c2 = calls[toId]
                    if (c1 == null || c2 == null || c1.transferToAnother(c2) != 0) {
                        emit(mapOf("type" to "transfer", "ok" to false))
                    }
                    result.success(null)
                }
                "conferenceAll" -> {
                    core?.addAllToConference()
                    result.success(null)
                }
                "setRecordingDir" -> {
                    recordingDir = call.argument<String>("dir") ?: ""
                    result.success(null)
                }
                "startRecording" -> {
                    val id = (call.argument<Number>("id"))?.toLong() ?: 0L
                    calls[id]?.startRecording()
                    result.success(null)
                }
                "stopRecording" -> {
                    val id = (call.argument<Number>("id"))?.toLong() ?: 0L
                    calls[id]?.stopRecording()
                    result.success(null)
                }
                "inboundAudioKbps" -> {
                    val id = (call.argument<Number>("id"))?.toLong() ?: 0L
                    val stats = calls[id]?.audioStats
                    result.success(stats?.downloadBandwidth?.toDouble())
                }
                "callAudioMetrics" -> handleCallAudioMetrics(call, result)
                "getSnapshot" -> result.success(buildSnapshot(reloadAudio = call.argument<Boolean>("reload") ?: false))
                "setAudioDevices" -> handleSetAudioDevices(call, result)
                "setSpeaker" -> result.success(handleSetSpeaker(call.argument<Boolean>("enabled") ?: false))
                "setAudioGains" -> {
                    val micDb = (call.argument<Number>("micDb")?.toFloat() ?: 0f).coerceIn(-10f, 15f)
                    val playDb = (call.argument<Number>("playbackDb")?.toFloat() ?: 0f).coerceIn(-10f, 15f)
                    core?.micGainDb = micDb
                    core?.playbackGainDb = playDb
                    result.success(null)
                }
                "setRingtone" -> {
                    val path = (call.argument<String>("path") ?: "").trim()
                    if (path.isNotEmpty() && File(path).exists()) {
                        core?.ring = path
                    }
                    result.success(null)
                }
                "playLocalSound" -> {
                    val path = (call.argument<String>("path") ?: "").trim()
                    if (path.isNotEmpty() && File(path).exists()) {
                        core?.playLocal(path)
                    }
                    result.success(null)
                }
                "stopRinging" -> {
                    core?.stopRinging()
                    result.success(null)
                }
                "setAudioCodecs" -> handleSetAudioCodecs(call, result)
                "setVideo" -> handleSetVideo(call, result)
                "setCameraPreview" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    if (!on) {
                        core?.isVideoPreviewEnabled = false
                        result.success(null)
                    } else {
                        ensureCameraPermission { granted ->
                            if (granted) {
                                core?.usePreviewWindow(true)
                                previewVideoView?.let { core?.nativePreviewWindowId = it }
                                core?.isVideoPreviewEnabled = true
                            }
                            result.success(null)
                        }
                    }
                }
                "setCallVideo" -> {
                    val id = (call.argument<Number>("id"))?.toLong() ?: 0L
                    val on = call.argument<Boolean>("on") ?: false
                    val apply = { allowed: Boolean ->
                        val c = calls[id]
                        val p = c?.let { core?.createCallParams(it) }
                        if (c != null && p != null) {
                            p.isVideoEnabled = on && allowed
                            c.update(p)
                        }
                    }
                    // Video acceso a chiamata in corso: serve la fotocamera.
                    if (on) ensureCameraPermission { apply(it) } else apply(true)
                    result.success(null)
                }
                "watchDialogs" -> handleWatchDialogs(call, result)
                else -> result.notImplemented()
            }
        } catch (e: Throwable) {
            result.error("linphone_error", e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun handleStart(call: MethodCall, result: MethodChannel.Result) {
        // Anche dopo uno stop/start: dispose() stacca i pulsanti della notifica.
        CallForegroundService.actionListener = this
        if (core != null) {
            result.success(core!!.version)
            return
        }
        val dataDir = call.argument<String>("dataDir") ?: activity.filesDir.absolutePath
        val logDir = call.argument<String>("logDir") ?: activity.cacheDir.absolutePath
        val debug = call.argument<Boolean>("debug") ?: false
        File(dataDir).mkdirs()
        File(logDir).mkdirs()

        val factory = Factory.instance()
        val logging = factory.loggingService
        // Senza debug solo avvisi ed errori: a livello Message belle-sip scrive
        // ogni messaggio SIP intero, compresi gli SDP con le chiavi SRTP
        // (a=crypto … inline:) e gli header Authorization (CLAUDE.md §9).
        logging.setLogLevel(if (debug) LogLevel.Debug else LogLevel.Warning)
        logging.setLogFile(logDir, "linphone.log", 10 * 1024 * 1024)
        factory.setDataDir(dataDir)

        val c = factory.createCore(null, null, activity.applicationContext)
        c.addListener(coreListener)
        c.setUserAgent("DrinPhone", "0.1.0-$peerRole")
        val transports = c.transports
        transports.udpPort = -1
        transports.tcpPort = -1
        transports.tlsPort = -1
        c.transports = transports
        c.isVideoCaptureEnabled = false
        c.isVideoDisplayEnabled = false
        c.usePreviewWindow(true)
        remoteVideoView?.let { c.nativeVideoWindowId = it }
        previewVideoView?.let { c.nativePreviewWindowId = it }
        c.start()
        core = c
        result.success(c.version)
    }

    fun setRemoteVideoView(view: TextureView) {
        remoteVideoView = view
        core?.nativeVideoWindowId = view
    }

    fun clearRemoteVideoView(view: TextureView) {
        if (remoteVideoView === view) remoteVideoView = null
        val c = core ?: return
        if (c.nativeVideoWindowId === view) c.nativeVideoWindowId = null
    }

    fun setPreviewVideoView(view: CaptureTextureView) {
        previewVideoView = view
        core?.usePreviewWindow(true)
        core?.nativePreviewWindowId = view
    }

    fun clearPreviewVideoView(view: CaptureTextureView) {
        if (previewVideoView === view) previewVideoView = null
        val c = core ?: return
        if (c.nativePreviewWindowId === view) c.nativePreviewWindowId = null
    }

    private fun ensureMicPermission(onReady: (Boolean) -> Unit) {
        val granted = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            onReady(true)
            return
        }
        pendingPermissionAction?.invoke(false)
        pendingPermissionAction = { _ ->
            onReady(
                ContextCompat.checkSelfPermission(
                    activity,
                    Manifest.permission.RECORD_AUDIO,
                ) == PackageManager.PERMISSION_GRANTED,
            )
        }
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.RECORD_AUDIO),
            REQ_CALL_PERMISSIONS,
        )
    }

    private fun ensureCameraPermission(onReady: (Boolean) -> Unit) {
        val granted = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.CAMERA,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            onReady(true)
            return
        }
        pendingPermissionAction?.invoke(false)
        pendingPermissionAction = { _ ->
            onReady(
                ContextCompat.checkSelfPermission(
                    activity,
                    Manifest.permission.CAMERA,
                ) == PackageManager.PERMISSION_GRANTED,
            )
        }
        ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.CAMERA), REQ_CALL_PERMISSIONS)
    }

    private fun handleSetSpeaker(enabled: Boolean): Boolean {
        val c = core ?: return false
        val playback = c.extendedAudioDevices.filter {
            (it.capabilities.toInt() and AudioDevice.Capabilities.CapabilityPlay.toInt()) != 0
        }
        val target = if (enabled) {
            playback.firstOrNull { it.type == AudioDevice.Type.Speaker }
        } else {
            playback.firstOrNull {
                it.type == AudioDevice.Type.Bluetooth ||
                    it.type == AudioDevice.Type.BluetoothA2DP ||
                    it.type == AudioDevice.Type.Headset ||
                    it.type == AudioDevice.Type.Headphones
            } ?: playback.firstOrNull { it.type == AudioDevice.Type.Earpiece }
                ?: playback.firstOrNull { it.type != AudioDevice.Type.Speaker }
        } ?: return false
        c.outputAudioDevice = target
        c.currentCall?.outputAudioDevice = target
        return true
    }

    private fun handleSetAccounts(call: MethodCall, result: MethodChannel.Result) {
        val c = core ?: run {
            result.success(null)
            return
        }
        dropSubscriptions()
        for (acc in accounts.values) {
            acc.removeListener(accountListener)
        }
        accounts.clear()
        accountHosts.clear()
        accountAors.clear()
        accountRegisterable.clear()
        regUnsupported.clear()
        c.clearAccounts()
        c.clearAllAuthInfo()

        val list = call.argument<List<Map<String, Any?>>>("accounts").orEmpty()
        val factory = Factory.instance()
        for ((index, raw) in list.withIndex()) {
            val id = raw["id"] as? String ?: "main"
            val username = raw["username"] as? String ?: ""
            val password = raw["password"] as? String ?: ""
            val domain = raw["domain"] as? String ?: ""
            val host = domain.substringBefore(':')
            val transportIdx = (raw["transport"] as? Number)?.toInt() ?: 0
            val displayName = raw["displayName"] as? String ?: ""
            val proxy = raw["proxy"] as? String ?: ""
            val registrar = raw["registrar"] as? String ?: ""
            val authUser = (raw["authUser"] as? String)?.ifEmpty { null }
            val realm = (raw["realm"] as? String)?.ifEmpty { null }
            val expires = (raw["expires"] as? Number)?.toInt() ?: 0
            val registerEnabled = raw["registerEnabled"] as? Boolean ?: true
            val hideCallerId = raw["hideCallerId"] as? Boolean ?: false
            val stunServer = raw["stunServer"] as? String ?: ""
            val ice = raw["ice"] as? Boolean ?: false
            val turn = raw["turn"] as? Boolean ?: false
            val turnUser = raw["turnUser"] as? String ?: ""
            val turnPassword = raw["turnPassword"] as? String ?: ""

            val auth = factory.createAuthInfo(username, authUser, password, null, realm, host)
            c.addAuthInfo(auth)
            if (turn && turnUser.isNotEmpty()) {
                val turnAuth = factory.createAuthInfo(turnUser, null, turnPassword, null, null, null)
                c.addAuthInfo(turnAuth)
            }

            val identity = factory.createAddress("sip:$username@$host")
                ?: throw IllegalArgumentException("Utente o dominio SIP non valido")
            if (displayName.isNotEmpty()) identity.displayName = displayName

            val dest = when {
                registrar.isNotEmpty() -> registrar
                proxy.isNotEmpty() -> proxy
                else -> domain
            }
            val server = factory.createAddress("sip:$dest")
                ?: throw IllegalArgumentException("Server SIP non valido")

            val params = c.createAccountParams()
            params.identityAddress = identity
            params.serverAddress = server
            val transport = when (transportIdx) {
                1 -> TransportType.Tcp
                2 -> TransportType.Tls
                else -> TransportType.Udp
            }
            params.transport = transport
            params.isRegisterEnabled = registerEnabled
            params.addContactUriParameter("x-dp", peerRole)
            if (peerId.isNotEmpty()) params.addContactUriParameter("x-dp-id", peerId)
            if (expires > 0) params.expires = expires
            if (hideCallerId) params.privacy = Privacy.Id.toInt()
            if (proxy.isNotEmpty()) {
                val tSuffix = when (transport) {
                    TransportType.Tcp -> ";transport=tcp"
                    TransportType.Tls -> ";transport=tls"
                    else -> ""
                }
                val route = factory.createAddress("sip:$proxy$tSuffix;lr")
                    ?: throw IllegalArgumentException("Proxy in uscita non valido")
                params.setRoutesAddresses(arrayOf(route))
            }
            if (stunServer.isNotEmpty() || ice || turn) {
                val nat = c.createNatPolicy()
                if (stunServer.isNotEmpty()) {
                    nat.stunServer = stunServer
                    nat.isStunEnabled = true
                }
                if (turn) {
                    nat.isTurnEnabled = true
                    if (turnUser.isNotEmpty()) nat.stunServerUsername = turnUser
                }
                if (ice) nat.isIceEnabled = true
                params.natPolicy = nat
            }
            val acc = c.createAccount(params)
            acc.addListener(accountListener)
            c.addAccount(acc)
            accounts[id] = acc
            accountHosts[id] = host
            accountAors[id] = "sip:${encodeSipUser(username)}@$host"
            accountRegisterable[id] = registerEnabled
            if (index == 0) c.defaultAccount = acc
        }
        result.success(null)
    }

    private fun handleSetCallOptions(call: MethodCall, result: MethodChannel.Result) {
        val c = core ?: run {
            result.success(null)
            return
        }
        val encIdx = (call.argument<Number>("encryption"))?.toInt() ?: 0
        c.mediaEncryption = when (encIdx) {
            1 -> MediaEncryption.SRTP
            2 -> MediaEncryption.ZRTP
            3 -> MediaEncryption.DTLS
            else -> MediaEncryption.None
        }
        c.isMediaEncryptionMandatory = call.argument<Boolean>("encryptionMandatory") ?: false
        c.isKeepAliveEnabled = call.argument<Boolean>("keepAlive") ?: true
        val dtmfInfo = call.argument<Boolean>("dtmfInfo") ?: false
        c.useRfc2833ForDtmf = !dtmfInfo
        c.useInfoForDtmf = dtmfInfo
        result.success(null)
    }

    private fun handleDial(call: MethodCall, result: MethodChannel.Result) {
        val c = core ?: run {
            result.success(null)
            return
        }
        val number = call.argument<String>("number") ?: ""
        val accountId = call.argument<String>("accountId")
        val video = call.argument<Boolean>("video") ?: false

        ensureCallPermissions(video) { hasMic ->
            if (!hasMic) {
                emit(
                    mapOf(
                        "type" to "call",
                        "id" to 0L,
                        "phase" to "error",
                        "direction" to "outgoing",
                        "remoteNumber" to number,
                        "remoteName" to "",
                        "message" to "Permesso microfono negato",
                        "video" to false,
                        "remoteVideo" to false,
                        "earlyMedia" to false,
                        "accountId" to (accountId ?: ""),
                        "inConference" to false,
                        "quality" to -1.0,
                    )
                )
                result.success(null)
                return@ensureCallPermissions
            }
            val factory = Factory.instance()
            val acc = accountId?.let { accounts[it] }
            val to = if (acc == null) {
                val target = if (number.contains('@')) sipAddressFor(number) else encodeSipUser(number.trim())
                c.interpretUrl(target)
            } else {
                val host = accountHosts[accountId] ?: ""
                val uri = sipAddressFor(if (number.contains('@')) number else "$number@$host")
                factory.createAddress(uri)
            }
            if (to == null) {
                emitCallStartError(number, accountId ?: "")
                result.success(null)
                return@ensureCallPermissions
            }
            val params = c.createCallParams(null)
            if (params == null) {
                emitCallStartError(number, accountId ?: "")
                result.success(null)
                return@ensureCallPermissions
            }
            if (acc != null) params.account = acc
            params.isVideoEnabled = video
            applyRecordFile(params, number)
            val launched = c.inviteAddressWithParams(to, params)
            if (launched == null) {
                emitCallStartError(number, accountId ?: "")
                result.success(null)
                return@ensureCallPermissions
            }
            val ptr = launched.nativePointer
            calls.putIfAbsent(ptr, launched)
            callDirections.putIfAbsent(ptr, "outgoing")
            result.success(ptr)
        }
    }

    private fun emitCallStartError(number: String, accountId: String) {
        emit(
            mapOf(
                "type" to "call",
                "id" to 0L,
                "phase" to "error",
                "direction" to "outgoing",
                "remoteNumber" to number,
                "remoteName" to "",
                "message" to "Chiamata non avviata",
                "video" to false,
                "remoteVideo" to false,
                "earlyMedia" to false,
                "accountId" to accountId,
                "inConference" to false,
                "quality" to -1.0,
            )
        )
    }

    private fun handleAnswer(call: MethodCall, result: MethodChannel.Result) {
        val c = core ?: run {
            result.success(null)
            return
        }
        val id = (call.argument<Number>("id"))?.toLong() ?: 0L
        val video = call.argument<Boolean>("video") ?: false
        val targetCall = calls[id] ?: run {
            result.success(null)
            return
        }
        ensureCallPermissions(video) { hasMic ->
            if (!hasMic) {
                result.success(null)
                return@ensureCallPermissions
            }
            val params = c.createCallParams(targetCall)
            if (params == null) {
                targetCall.accept()
                result.success(null)
                return@ensureCallPermissions
            }
            params.isVideoEnabled = video
            params.isCameraEnabled = video
            params.videoDirection = if (video) MediaDirection.SendRecv else MediaDirection.Inactive
            applyRecordFile(params, targetCall.remoteAddress?.username ?: "sconosciuto")
            targetCall.acceptWithParams(params)
            result.success(null)
        }
    }

    private fun handleAcceptEarlyMedia(call: MethodCall, result: MethodChannel.Result) {
        val c = core ?: run {
            result.success(false)
            return
        }
        val id = (call.argument<Number>("id"))?.toLong() ?: 0L
        val video = call.argument<Boolean>("video") ?: true
        val targetCall = calls[id] ?: run {
            result.success(false)
            return
        }
        val params = c.createCallParams(targetCall) ?: run {
            result.success(false)
            return
        }
        params.isVideoEnabled = video
        params.isCameraEnabled = false
        params.videoDirection = if (video) MediaDirection.RecvOnly else MediaDirection.Inactive
        result.success(targetCall.acceptEarlyMediaWithParams(params) == 0)
    }

    private fun handleTransfer(call: MethodCall, result: MethodChannel.Result) {
        val id = (call.argument<Number>("id"))?.toLong() ?: 0L
        val number = call.argument<String>("number") ?: ""
        val targetCall = calls[id]
        if (targetCall == null || number.isEmpty()) {
            result.success(null)
            return
        }
        val acc = targetCall.params.account
        val accId = acc?.let { accountIdOf(it) }
        val host = (accId?.let { accountHosts[it] }) ?: accountHosts.values.firstOrNull() ?: ""
        val to = Factory.instance().createAddress(sipAddressFor(if (number.contains('@')) number else "$number@$host"))
        if (to == null || targetCall.transferTo(to) != 0) {
            emit(mapOf("type" to "transfer", "ok" to false))
        }
        result.success(null)
    }

    private fun handleCallAudioMetrics(call: MethodCall, result: MethodChannel.Result) {
        val id = (call.argument<Number>("id"))?.toLong() ?: 0L
        val targetCall = calls[id]
        if (targetCall == null) {
            result.success(null)
            return
        }
        var codec = ""
        val pt = targetCall.currentParams?.usedAudioPayloadType
        if (pt != null && pt.mimeType.isNotEmpty()) {
            codec = if (pt.clockRate > 0) "${pt.mimeType}/${pt.clockRate / 1000}kHz" else pt.mimeType
        }
        val quality = targetCall.currentQuality.toDouble()
        val stats = targetCall.audioStats
        if (stats == null) {
            if (codec.isEmpty() && quality < 0) {
                result.success(null)
            } else {
                result.success(mapOf("quality" to quality, "codec" to codec))
            }
            return
        }
        fun nonNeg(v: Float): Double? = if (v.isFinite() && v >= 0f) v.toDouble() else null
        val jit = nonNeg(stats.receiverInterarrivalJitter)
        val rtt = nonNeg(stats.roundTripDelay)
        result.success(
            mapOf(
                "quality" to quality,
                "downloadKbps" to nonNeg(stats.downloadBandwidth),
                "uploadKbps" to nonNeg(stats.uploadBandwidth),
                "lossPct" to nonNeg(stats.localLossRate),
                "jitterMs" to jit?.times(1000.0),
                "rttMs" to rtt?.times(1000.0),
                "codec" to codec,
            )
        )
    }

    private fun deviceId(dev: AudioDevice): String =
        "${dev.driverName}: ${dev.deviceName} [${dev.type.name}]"

    private fun buildSnapshot(reloadAudio: Boolean): Map<String, Any?> {
        val c = core ?: return emptyMap()
        if (reloadAudio) c.reloadSoundDevices()
        val soundList = c.extendedAudioDevices.map { dev ->
            val cap = dev.capabilities.toInt()
            mapOf(
                "id" to deviceId(dev),
                "capture" to ((cap and AudioDevice.Capabilities.CapabilityRecord.toInt()) != 0),
                "playback" to ((cap and AudioDevice.Capabilities.CapabilityPlay.toInt()) != 0),
            )
        }
        val capture = c.inputAudioDevice?.let { deviceId(it) } ?: ""
        val playback = c.outputAudioDevice?.let { deviceId(it) } ?: ""
        val ringer = c.ringerDevice ?: ""
        val audioCodecs = c.audioPayloadTypes
            .filter { it.isUsable }
            .map { pt ->
                mapOf(
                    "id" to "${pt.mimeType}/${pt.clockRate}/${pt.channels}",
                    "mime" to pt.mimeType,
                    "clockRate" to pt.clockRate,
                    "channels" to pt.channels,
                    "enabled" to pt.enabled(),
                )
            }
        val videoDevices = c.videoDevicesList.toList()
        val videoCodecs = c.videoPayloadTypes
            .filter { it.isUsable && it.enabled() }
            .map { it.mimeType }
        return mapOf(
            "soundDevices" to soundList,
            "capture" to capture,
            "playback" to playback,
            "ringer" to ringer,
            "audioCodecs" to audioCodecs,
            "videoDevices" to videoDevices,
            "videoCodecs" to videoCodecs,
        )
    }

    private fun handleSetAudioDevices(call: MethodCall, result: MethodChannel.Result) {
        val c = core ?: run {
            result.success(null)
            return
        }
        val capture = call.argument<String>("capture")
        val playback = call.argument<String>("playback")
        val ringer = call.argument<String>("ringer")
        val devices = c.extendedAudioDevices
        if (!capture.isNullOrEmpty()) {
            devices.firstOrNull { deviceId(it) == capture }?.let { c.inputAudioDevice = it }
        }
        if (!playback.isNullOrEmpty()) {
            devices.firstOrNull { deviceId(it) == playback }?.let { c.outputAudioDevice = it }
        }
        if (!ringer.isNullOrEmpty()) {
            c.setRingerDevice(ringer)
        }
        result.success(buildSnapshot(reloadAudio = false))
    }

    private fun handleSetAudioCodecs(call: MethodCall, result: MethodChannel.Result) {
        val c = core ?: run {
            result.success(null)
            return
        }
        val prefs = call.argument<List<Map<String, Any?>>>("codecs").orEmpty()
        if (prefs.isEmpty()) {
            result.success(buildSnapshot(reloadAudio = false))
            return
        }
        val current = c.audioPayloadTypes.toList()
        val byId = current.associateBy { "${it.mimeType}/${it.clockRate}/${it.channels}" }
        val ordered = mutableListOf<PayloadType>()
        val placed = mutableSetOf<Long>()
        for (pref in prefs) {
            val id = pref["id"] as? String ?: continue
            val enabled = pref["enabled"] as? Boolean ?: true
            val pt = byId[id] ?: continue
            pt.enable(enabled)
            if (placed.add(pt.nativePointer)) ordered.add(pt)
        }
        for (pt in current) {
            if (placed.add(pt.nativePointer)) ordered.add(pt)
        }
        c.setAudioPayloadTypes(ordered.toTypedArray())
        result.success(buildSnapshot(reloadAudio = false))
    }

    private fun handleSetVideo(call: MethodCall, result: MethodChannel.Result) {
        val c = core ?: run {
            result.success(null)
            return
        }
        val enabled = call.argument<Boolean>("enabled") ?: true
        val camera = call.argument<String>("camera") ?: ""
        val quality = call.argument<String>("quality") ?: "medium"
        c.isVideoCaptureEnabled = enabled
        c.isVideoDisplayEnabled = enabled
        c.usePreviewWindow(true)
        remoteVideoView?.let { c.nativeVideoWindowId = it }
        previewVideoView?.let { c.nativePreviewWindowId = it }
        val (defName, kbps) = when (quality) {
            "low" -> "vga" to 800
            "high" -> "1080p" to 3500
            else -> "720p" to 1800
        }
        c.setPreferredVideoDefinitionByName(defName)
        c.preferredFramerate = 25f
        c.uploadBandwidth = kbps
        if (camera.isNotEmpty()) c.videoDevice = camera
        result.success(buildSnapshot(reloadAudio = false))
    }

    private fun handleWatchDialogs(call: MethodCall, result: MethodChannel.Result) {
        val c = core ?: run {
            result.success(null)
            return
        }
        val targets = call.argument<List<String>>("targets").orEmpty().toSet()
        for (k in subscriptions.keys.filter { it !in targets }.toList()) {
            subscriptions.remove(k)?.terminate()
        }
        val factory = Factory.instance()
        for (target in targets) {
            if (subscriptions.containsKey(target)) continue
            val addr = factory.createAddress(sipAddressFor(target))
            if (addr == null) {
                emit(mapOf("type" to "subEnded", "target" to target, "reason" to "indirizzo non valido"))
                continue
            }
            val ev = c.createSubscribe(addr, "dialog", 600)
            if (ev == null) {
                emit(mapOf("type" to "subEnded", "target" to target, "reason" to "subscribe fallita"))
                continue
            }
            ev.addCustomHeader("Accept", "application/dialog-info+xml")
            subscriptions[target] = ev
            ev.sendSubscribe(null)
            emit(mapOf("type" to "subStarted", "target" to target))
        }
        result.success(null)
    }

    private fun applyRecordFile(params: org.linphone.core.CallParams, number: String) {
        if (recordingDir.isEmpty()) return
        val dir = File(recordingDir)
        dir.mkdirs()
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val safe = number.replace(Regex("""[^0-9A-Za-z+_-]"""), "_")
        params.recordFile = File(dir, "$stamp-$safe.mkv").absolutePath
    }

    private fun watchOwnReg(accountId: String) {
        val c = core ?: return
        if (regUnsupported.contains(accountId) ||
            regSubscriptions.containsKey(accountId) ||
            accountRegisterable[accountId] != true
        ) {
            return
        }
        val aor = accountAors[accountId] ?: return
        val addr = Factory.instance().createAddress(sipAddressFor(aor)) ?: return
        val ev = c.createSubscribe(addr, "reg", 300) ?: return
        ev.addCustomHeader("Accept", "application/reginfo+xml")
        regSubscriptions[accountId] = ev
        ev.sendSubscribe(null)
    }

    private fun dropRegSubscription(accountId: String) {
        val ev = regSubscriptions.remove(accountId) ?: return
        try {
            ev.terminate()
        } catch (_: Throwable) {}
        emit(mapOf("type" to "regSubEnded", "accountId" to accountId))
    }

    private fun dropSubscriptions() {
        for (ev in subscriptions.values.toList()) {
            ev.terminate()
        }
        subscriptions.clear()
        for (id in regSubscriptions.keys.toList()) {
            dropRegSubscription(id)
        }
    }

    private fun encodeSipUser(user: String): String {
        val safe = Regex("""^[A-Za-z0-9\-_.!~*'()&=+$,;?/]$""")
        val sb = StringBuilder()
        for (ch in user) {
            val s = ch.toString()
            if (safe.matches(s)) {
                sb.append(ch)
            } else {
                for (b in s.toByteArray(Charsets.UTF_8)) {
                    sb.append(String.format(Locale.US, "%%%02X", b))
                }
            }
        }
        return sb.toString()
    }

    private fun sipAddressFor(target: String): String {
        val hasScheme = target.startsWith("sip:") || target.startsWith("sips:")
        val scheme = if (target.startsWith("sips:")) "sips" else "sip"
        val raw = if (hasScheme) target.substringAfter(':') else target
        val at = raw.indexOf('@')
        if (at <= 0) return "$scheme:${encodeSipUser(raw)}"
        val user = raw.substring(0, at)
        val domain = raw.substring(at + 1)
        return "$scheme:${encodeSipUser(user)}@$domain"
    }

    private fun syncForegroundService() {
        val live = calls.values.filter {
            val s = it.state
            s != Call.State.End && s != Call.State.Error && s != Call.State.Released
        }
        if (live.isEmpty()) {
            try {
                CallForegroundService.stop(activity.applicationContext)
            } catch (_: Throwable) {}
            return
        }
        val focus = live.firstOrNull {
            it.state == Call.State.IncomingReceived ||
                it.state == Call.State.PushIncomingReceived ||
                it.state == Call.State.IncomingEarlyMedia
        } ?: live.first()
        val incoming = focus.state == Call.State.IncomingReceived ||
            focus.state == Call.State.PushIncomingReceived ||
            focus.state == Call.State.IncomingEarlyMedia
        val remote = focus.remoteAddress
        val title = listOfNotNull(
            remote?.displayName?.takeIf { it.isNotBlank() },
            remote?.username?.takeIf { it.isNotBlank() },
        ).firstOrNull() ?: "DrinPhone"
        val subtitle = when {
            incoming -> "Chiamata in arrivo"
            focus.state == Call.State.Paused || focus.state == Call.State.PausedByRemote -> "In attesa"
            focus.state == Call.State.OutgoingInit ||
                focus.state == Call.State.OutgoingProgress ||
                focus.state == Call.State.OutgoingRinging ||
                focus.state == Call.State.OutgoingEarlyMedia -> "Chiamata in uscita…"
            else -> "Chiamata in corso"
        }
        try {
            CallForegroundService.startOrUpdate(
                activity.applicationContext,
                focus.nativePointer,
                title,
                subtitle,
                incoming,
            )
        } catch (e: Throwable) {
            // Es. ForegroundServiceStartNotAllowedException con l'app in
            // background (Android 12+): serve il push (F4). Solo il tipo.
            android.util.Log.w("DrinPhone", "servizio chiamata non avviato: ${e.javaClass.simpleName}")
        }
    }

    override fun onNotificationAnswer(callId: Long) {
        mainHandler.post {
            val c = core ?: return@post
            val targetCall = calls[callId] ?: return@post
            // Arriva da MainActivity (la notifica apre l'app: niente
            // trampolino, vietato da Android 12). Per rispondere basta il
            // microfono; Bluetooth e notifiche non devono bloccare lo squillo.
            ensureMicPermission { hasMic ->
                if (!hasMic) return@ensureMicPermission
                val params = c.createCallParams(targetCall)
                if (params == null) {
                    targetCall.accept()
                } else {
                    params.isVideoEnabled = false
                    params.isCameraEnabled = false
                    params.videoDirection = MediaDirection.Inactive
                    applyRecordFile(params, targetCall.remoteAddress?.username ?: "sconosciuto")
                    targetCall.acceptWithParams(params)
                }
                syncForegroundService()
            }
        }
    }

    override fun onNotificationDecline(callId: Long) {
        mainHandler.post { calls[callId]?.terminate() }
    }

    override fun onNotificationHangup(callId: Long) {
        mainHandler.post { calls[callId]?.terminate() }
    }

    fun dispose() {
        CallForegroundService.actionListener = null
        try {
            CallForegroundService.stop(activity.applicationContext)
        } catch (_: Throwable) {}
        dropSubscriptions()
        for (acc in accounts.values) {
            acc.removeListener(accountListener)
        }
        accounts.clear()
        accountHosts.clear()
        accountAors.clear()
        accountRegisterable.clear()
        regUnsupported.clear()
        calls.clear()
        callDirections.clear()
        core?.let {
            it.stop()
            it.removeListener(coreListener)
        }
        core = null
    }
}
