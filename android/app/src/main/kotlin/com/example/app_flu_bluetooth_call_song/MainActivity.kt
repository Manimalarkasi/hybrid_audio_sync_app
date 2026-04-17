package com.example.app_flu_bluetooth_call_song

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothProfile
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.Uri
import android.provider.Settings
import android.provider.ContactsContract
import android.app.role.RoleManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.telephony.TelephonyManager
import android.telecom.TelecomManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
	private val channelName = "bluetooth_call_music/channel"
	private val volumeChannelName = "bluetooth_call_music/volume"
	private val callAudioEventsChannelName = "bluetooth_call_music/call_audio_events"
	
	companion object {
		const val NOTIFICATION_CHANNEL_ID = "bluetooth_call_music_channel"
		const val NOTIFICATION_ID = 1001
		const val NOTIFICATION_IN_PROGRESS_ID = 1002
		const val RUNTIME_PERMISSION_REQUEST_CODE = 2001
		const val ACTION_OPEN_APP = "com.example.app_flu_bluetooth_call_song.OPEN_APP"
		const val ACTION_DISMISS = "com.example.app_flu_bluetooth_call_song.DISMISS"
		const val ACTION_OPEN_CALL_SETTINGS = "com.example.app_flu_bluetooth_call_song.OPEN_CALL_SETTINGS"
	}

	private lateinit var audioManager: AudioManager
	private var methodChannel: MethodChannel? = null
	private var callAudioEventsChannel: EventChannel? = null
	private var callAudioEventSink: EventChannel.EventSink? = null

	private var phoneStateReceiver: BroadcastReceiver? = null
	private var audioRouteReceiver: BroadcastReceiver? = null
	private var notificationActionReceiver: BroadcastReceiver? = null
	private var lastIncomingNumber: String? = null
	private var mediaFocusDeniedDuringCallStreak: Int = 0
	private var lastMediaFocusDeniedDuringCallAtMs: Long = 0L
	private var lastMediaFocusGrantedDuringCall: Boolean = true

	private var musicFocusRequest: AudioFocusRequest? = null

	private var isMuted: Boolean = false
	private var isSpeakerOn: Boolean = false
	private var isBluetoothScoActive: Boolean = false
	private var isTelephonyCallActive: Boolean = false
	private var preferredCallRoute: String = "PHONE"
	private var enforcePhoneCallRoute: Boolean = true
	private var blockScoForA2dp: Boolean = true
	private var lastMusicVolumePercent: Int = 80
	private var musicPersistenceEnabled: Boolean = false
	private var lastMediaKeepAliveLogAtMs: Long = 0L
	private var ultraFastKeepAliveUntilMs: Long = 0L
	private var callTransitionRecoveryUntilMs: Long = 0L
	private var lastInCallFocusKickAtMs: Long = 0L
	private var lastInCallRouteNudgeAtMs: Long = 0L
	private var lastInCallVolumeSetAtMs: Long = 0L
	private var lastKnownBluetoothAudioDevice: Map<String, String>? = null
	private val mediaKeepAliveHandler = Handler(Looper.getMainLooper())
	private val splitAudioEnforceHandler = Handler(Looper.getMainLooper())
	private var splitAudioEnforceActive: Boolean = false
	private val mediaKickBurstRunnables = mutableListOf<Runnable>()
	private val splitAudioEnforceRunnable = object : Runnable {
		override fun run() {
			if (!splitAudioEnforceActive) return
			val inCallNow = isTelephonyCallActive || hasActiveBridgeCall()
			if (!inCallNow) {
				splitAudioEnforceActive = false
				return
			}

			try {
				enforcePhoneCallRouteIfNeededForActiveCall()
				val mediaNudged = forceMediaRouteToBluetoothForPlayback()
				maybeLogKeepAlive("split-tick inCall=true route=PHONE mediaNudged=$mediaNudged")
			} catch (_: Exception) {
			}

			splitAudioEnforceHandler.postDelayed(this, 350L)
		}
	}
	private var pendingDisableMusicPersistenceRunnable: Runnable? = null
	private val mediaKeepAliveRunnable = object : Runnable {
		override fun run() {
			if (!musicPersistenceEnabled) return

			try {
				val inCallNow = isTelephonyCallActive || hasActiveBridgeCall()
				val a2dpConnected = isBluetoothA2dpConnectedForMedia()
				if (!inCallNow) {
					musicPersistenceEnabled = false
					maybeLogKeepAlive("stopped (no active call)")
					return
				}

				if (a2dpConnected) {
					val fallbackApplied = applyInCallMediaPersistenceTick("loop", allowRouteNudge = true)
					maybeLogKeepAlive("tick inCall=true a2dp=true fallbackApplied=$fallbackApplied vol=$lastMusicVolumePercent")
				} else {
					applyInCallMediaPersistenceTick("loop-no-a2dp", allowRouteNudge = false)
					maybeLogKeepAlive("tick inCall=true a2dp=false")
				}
			} catch (e: Exception) {
				maybeLogKeepAlive("tick error: ${e.message}")
			}

			mediaKeepAliveHandler.postDelayed(this, mediaKeepAliveIntervalMs())
		}
	}
	private var lastIncomingCallerName: String? = null
	private val scoGuardHandler = Handler(Looper.getMainLooper())

	private val focusChangeListener = AudioManager.OnAudioFocusChangeListener { change ->
		when (change) {
			AudioManager.AUDIOFOCUS_GAIN -> {
				if (musicPersistenceEnabled) {
					mediaKeepAliveHandler.post {
						kickMediaPersistenceNow("focus-gain")
					}
				}
			}

			AudioManager.AUDIOFOCUS_LOSS,
			AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
			AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK,
			-> {
				val inCallNow = isTelephonyCallActive || hasActiveBridgeCall()
				if (!inCallNow || !musicPersistenceEnabled) {
					return@OnAudioFocusChangeListener
				}

				mediaKeepAliveHandler.post {
					// Always re-request music focus on all devices including Samsung
					// so the media player never stays silent after telephony steals focus.
					requestAudioFocusForMusicDuringCall()
					kickMediaPersistenceNow("focus-loss-$change")
				}
			}
		}
	}
	private val callControlListener = object : CallControlBridge.Listener {
		override fun onAudioStateChanged(state: Map<String, Any>) {
			val bridgeHasCall = state["hasActiveCall"] == true
			if (bridgeHasCall) {
				startSplitAudioEnforcement()
				enablePhoneAndBluetoothSplit("bridge-active")
				setMusicPersistenceEnabled(true)
				kickMediaPersistenceNow("bridge-audio-state")
				scheduleMediaReassertBurst("bridge-audio-state")
			} else if (!isTelephonyCallActive) {
				stopSplitAudioEnforcement()
				disablePhoneAndRestoreNormal("bridge-no-call")
				scheduleDisableMusicPersistence("bridge-no-call")
			}
			runOnUiThread {
				methodChannel?.invokeMethod("onCallAudioStateChanged", state)
			}
		}
	}

	override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
		super.configureFlutterEngine(flutterEngine)

		audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager

		methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
		methodChannel?.setMethodCallHandler(::handleMainChannelCall)
		CallControlBridge.addListener(callControlListener)
		requestRuntimePermissionsIfNeeded()

		MethodChannel(flutterEngine.dartExecutor.binaryMessenger, volumeChannelName)
			.setMethodCallHandler(::handleVolumeChannelCall)

		callAudioEventsChannel = EventChannel(
			flutterEngine.dartExecutor.binaryMessenger,
			callAudioEventsChannelName,
		)
		callAudioEventsChannel?.setStreamHandler(
			object : EventChannel.StreamHandler {
				override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
					callAudioEventSink = events
					emitCallAudioStateUpdate()
				}

				override fun onCancel(arguments: Any?) {
					callAudioEventSink = null
				}
			},
		)

		createNotificationChannel()
		registerPhoneStateReceiver()
		registerAudioRouteReceiver()
		registerNotificationActionReceiver()
	}

	private fun requestRuntimePermissionsIfNeeded() {
		if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return

		val needed = mutableListOf<String>()

		if (checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) {
			needed.add(Manifest.permission.READ_PHONE_STATE)
		}

		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
			checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
		) {
			needed.add(Manifest.permission.POST_NOTIFICATIONS)
		}

		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
			checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
		) {
			needed.add(Manifest.permission.BLUETOOTH_CONNECT)
		}

		if (checkSelfPermission(Manifest.permission.CALL_PHONE) != PackageManager.PERMISSION_GRANTED) {
			needed.add(Manifest.permission.CALL_PHONE)
		}

		if (needed.isNotEmpty()) {
			requestPermissions(needed.toTypedArray(), RUNTIME_PERMISSION_REQUEST_CODE)
		}
	}

	override fun onRequestPermissionsResult(
		requestCode: Int,
		permissions: Array<out String>,
		grantResults: IntArray,
	) {
		super.onRequestPermissionsResult(requestCode, permissions, grantResults)
		if (requestCode != RUNTIME_PERMISSION_REQUEST_CODE) return

		if (checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED) {
			unregisterPhoneStateReceiver()
			registerPhoneStateReceiver()
		}
	}

	override fun onDestroy() {
		musicPersistenceEnabled = false
		mediaKeepAliveHandler.removeCallbacks(mediaKeepAliveRunnable)
		splitAudioEnforceActive = false
		splitAudioEnforceHandler.removeCallbacks(splitAudioEnforceRunnable)
		callAudioEventsChannel?.setStreamHandler(null)
		callAudioEventsChannel = null
		callAudioEventSink = null
		CallControlBridge.removeListener(callControlListener)
		unregisterPhoneStateReceiver()
		unregisterAudioRouteReceiver()
		unregisterNotificationActionReceiver()
		abandonAudioFocusInternal()
		super.onDestroy()
	}

	private fun normalizeRoute(route: String): String {
		return when (route.uppercase()) {
			"BLUETOOTH" -> "BLUETOOTH"
			"SPEAKER" -> "SPEAKER"
			else -> "PHONE"
		}
	}

	private fun hasActiveBridgeCall(): Boolean {
		val state = CallControlBridge.getState()
		return state["isInCallServiceConnected"] == true && state["hasActiveCall"] == true
	}

	private fun isBridgeConnected(): Boolean {
		val state = CallControlBridge.getState()
		return state["isInCallServiceConnected"] == true
	}

	private fun shouldBypassTelephonyRoutingControl(): Boolean {
		return false
	}

	private fun applyRouteFromApp(route: String, respectEnforceFlag: Boolean = true): Boolean {
		val normalizedRoute = normalizeRoute(route)

		val effectiveRoute = if (respectEnforceFlag && enforcePhoneCallRoute) "PHONE" else normalizedRoute
		preferredCallRoute = effectiveRoute
		val hasBridgeCall = hasActiveBridgeCall()
		val shouldAvoidLocalFallback = isTelephonyCallActive && !hasBridgeCall
		var bridged = false
		if (hasBridgeCall) {
			bridged = CallControlBridge.setRoute(effectiveRoute)
		}

		val localApplied = if (hasBridgeCall) {
			true
		} else if (shouldAvoidLocalFallback) {
			// Let Telecom/InCallService own call routing in real telephony context.
			true
		} else {
			setCallRouteViaAudioManager(effectiveRoute)
		}

		emitCallAudioStateUpdate()
		Handler(Looper.getMainLooper()).postDelayed({ emitCallAudioStateUpdate() }, 120)
		Handler(Looper.getMainLooper()).postDelayed({ emitCallAudioStateUpdate() }, 320)
		Handler(Looper.getMainLooper()).postDelayed({ emitCallAudioStateUpdate() }, 620)
		logRouteVerification("applyRouteFromApp:$effectiveRoute")

		return bridged || localApplied
	}

	private fun logRouteVerification(source: String) {
		Log.d("AUDIO_ROUTE", audioManager.mode.toString())
		Log.d("BT_STATUS", audioManager.isBluetoothScoOn.toString())
		Log.d("AUDIO_ROUTE", "source=$source route=${detectCurrentCallRoute()} preferred=$preferredCallRoute enforce=$enforcePhoneCallRoute")
	}

	private fun handleMainChannelCall(call: MethodCall, result: MethodChannel.Result) {
		when (call.method) {
			"initializeAudioFocus" -> result.success(true)

			"requestAudioFocusForMusic" -> {
				result.success(requestAudioFocusForMusic())
			}

			"requestAudioFocusForMusicAdaptive" -> {
				result.success(requestAudioFocusForMusicAdaptive())
			}

			"requestAudioFocusForMusicDuringCall" -> {
				result.success(requestAudioFocusForMusicDuringCall())
			}

			"isTelephonyCallActive" -> {
				result.success(isTelephonyCallActive || hasActiveBridgeCall())
			}

			"requestAudioFocusForCall" -> {
				result.success(true)
			}

			"initAudio" -> {
				initAudioRouting()
				result.success(true)
			}

			"callToPhone" -> {
				callToPhoneRouting()
				result.success(true)
			}

			"callToSpeaker" -> {
				callToSpeakerRouting()
				result.success(true)
			}

			"stopAudio" -> {
				stopAudioRouting()
				result.success(true)
			}

			"getRoute" -> {
				result.success(getSimpleRoute())
			}

			"setEnforcePhoneCallRoute" -> {
				enforcePhoneCallRoute = call.argument<Boolean>("enable") ?: true
				result.success(true)
			}

			"setAudioModeNormal" -> {
				audioManager.mode = AudioManager.MODE_NORMAL
				audioManager.isSpeakerphoneOn = false
				result.success(true)
			}

			"setAudioModeInCall" -> {
				// Keep split mode deterministic: call path is pinned separately,
				// while media remains eligible for A2DP routing.
				audioManager.mode = AudioManager.MODE_NORMAL
				result.success(true)
			}

			"setMusicVolume" -> {
				val volumePercent = call.argument<Int>("volume") ?: 80
				lastMusicVolumePercent = volumePercent.coerceIn(0, 100)
				setStreamVolumePercent(AudioManager.STREAM_MUSIC, volumePercent)
				result.success(true)
			}

			"setMusicPersistenceEnabled" -> {
				val enable = call.argument<Boolean>("enable") ?: false
				setMusicPersistenceEnabled(enable)
				result.success(true)
			}

			"requestIgnoreBatteryOptimizations" -> {
				result.success(requestIgnoreBatteryOptimizations())
			}

			"startCallTransitionRecoveryWindow" -> {
				val requested = call.argument<Int>("durationMs")
				startCallTransitionRecoveryWindow("dart", requested?.toLong())
				result.success(true)
			}

			"isCallTransitionRecoveryWindowActive" -> {
				val now = System.currentTimeMillis()
				val remainingMs = (callTransitionRecoveryUntilMs - now).coerceAtLeast(0L)
				result.success(
					mapOf(
						"active" to (remainingMs > 0L),
						"remainingMs" to remainingMs,
					),
				)
			}

			"setCallVolume" -> {
				val volumePercent = call.argument<Int>("volume") ?: 100
				setCallStreamVolumePercent(volumePercent)
				result.success(true)
			}

			"getCurrentVolume" -> {
				result.success(getStreamVolumePercent(AudioManager.STREAM_MUSIC))
			}

			"getMusicVolume" -> {
				result.success(getStreamVolumePercent(AudioManager.STREAM_MUSIC))
			}

			"getCallVolume" -> {
				result.success(getCallStreamVolumePercent())
			}

			"isMusicActive" -> {
				result.success(audioManager.isMusicActive)
			}

			"abandonAudioFocus" -> {
				abandonAudioFocusInternal()
				result.success(true)
			}

			"enableSpeakerphone" -> {
				val enable = call.argument<Boolean>("enable") ?: false
				result.success(applyRouteFromApp(if (enable) "SPEAKER" else "PHONE"))
			}

			"muteCall" -> {
				val mute = call.argument<Boolean>("mute") ?: true
				val bridged = CallControlBridge.setMuted(mute)
				result.success(if (bridged) true else setCallMuted(mute))
			}

			"getCallAudioState" -> {
				result.success(getCallAudioState())
			}

			"endCall" -> {
				result.success(endCall())
			}

			"duckMusicForCall" -> {
				result.success(true)
			}

			"restoreMusicVolume" -> {
				result.success(true)
			}

			"getConnectedBluetoothAudioDevice" -> {
				getConnectedBluetoothAudioDevice(result)
			}

			"getDeviceManufacturer" -> {
				result.success(Build.MANUFACTURER)
			}

			"getDeviceBrand" -> {
				result.success(Build.BRAND)
			}

			"forceMusicToBluetoothA2dp" -> {
				result.success(forceMediaRouteToBluetoothForPlayback())
			}

			"setCallRoute" -> {
				val route = call.argument<String>("route") ?: "PHONE"
				result.success(applyRouteFromApp(route, respectEnforceFlag = true))
			}

			"openExternalMusicApp" -> {
				val app = call.argument<String>("app") ?: "chooser"
				result.success(openExternalMusicApp(app))
			}

			"launchPhoneCall" -> {
				val number = call.argument<String>("number")
				val preferDialer = call.argument<Boolean>("preferDialer") ?: false
				result.success(launchPhoneCall(number, preferDialer))
			}

			"openSystemSettings" -> {
				val target = call.argument<String>("target") ?: "call"
				result.success(openSystemSettings(target))
			}

			"isDefaultDialer" -> {
				result.success(isDefaultDialer())
			}

			"requestDefaultDialerRole" -> {
				result.success(requestDefaultDialerRole())
			}

			"getCallControlStatus" -> {
				result.success(
					mapOf(
						"isDefaultDialer" to isDefaultDialer(),
						"isInCallServiceConnected" to isBridgeConnected(),
						"hasActiveCall" to hasActiveBridgeCall(),
					),
				)
			}

			else -> result.notImplemented()
		}
	}

	private fun handleVolumeChannelCall(call: MethodCall, result: MethodChannel.Result) {
		handleMainChannelCall(call, result)
	}

	private fun requestAudioFocusForMusic(): Boolean {
		val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
			val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
				.setAudioAttributes(
					AudioAttributes.Builder()
						.setUsage(AudioAttributes.USAGE_MEDIA)
						.setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
						.build()
				)
				.setAcceptsDelayedFocusGain(true)
				.setOnAudioFocusChangeListener(focusChangeListener)
				.build()

			musicFocusRequest = request
			audioManager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
		} else {
			@Suppress("DEPRECATION")
			audioManager.requestAudioFocus(
				focusChangeListener,
				AudioManager.STREAM_MUSIC,
				AudioManager.AUDIOFOCUS_GAIN,
			) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
		}

		return granted
	}

	private fun requestAudioFocusForMusicDuringCall(): Boolean {
		val a2dpConnected = isBluetoothA2dpConnectedForMedia()
		var granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
			// During telephony calls, avoid requesting full media focus. On Samsung
			// firmware this can collapse split routing and pull media to phone path.
			val focusGain = AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK
			val request = AudioFocusRequest.Builder(focusGain)
				.setAudioAttributes(
					AudioAttributes.Builder()
						.setUsage(AudioAttributes.USAGE_MEDIA)
						.setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
						.build()
				)
				.setAcceptsDelayedFocusGain(true)
				.setWillPauseWhenDucked(false)
				.setOnAudioFocusChangeListener(focusChangeListener)
				.build()

			musicFocusRequest = request
			audioManager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
		} else {
			val focusGain = AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK
			@Suppress("DEPRECATION")
			audioManager.requestAudioFocus(
				focusChangeListener,
				AudioManager.STREAM_MUSIC,
				focusGain,
			) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
		}

		// If ROM denies transient focus while call is active, try full media focus
		// once as a fallback and immediately keep nudging media toward A2DP.
		if (!granted && a2dpConnected) {
			granted = requestAudioFocusForMusic()
			forceMediaRouteToBluetoothForPlayback()
		}

		if (isTelephonyCallActive || hasActiveBridgeCall()) {
			if (granted) {
				mediaFocusDeniedDuringCallStreak = 0
				lastMediaFocusGrantedDuringCall = true
			} else {
				mediaFocusDeniedDuringCallStreak =
					(mediaFocusDeniedDuringCallStreak + 1).coerceAtMost(999)
				lastMediaFocusDeniedDuringCallAtMs = System.currentTimeMillis()
				lastMediaFocusGrantedDuringCall = false
			}
		}

		maybeLogKeepAlive("focus-during-call granted=$granted a2dp=$a2dpConnected")

		return granted
	}

	private fun requestAudioFocusForMusicAdaptive(): Boolean {
		val inCallNow = isTelephonyCallActive || hasActiveBridgeCall()
		return if (inCallNow) {
			requestAudioFocusForMusicDuringCall()
		} else {
			requestAudioFocusForMusic()
		}
	}

	private fun setMusicPersistenceEnabled(enable: Boolean) {
		if (enable) {
			cancelScheduledDisableMusicPersistence()
		}
		musicPersistenceEnabled = enable
		cancelMediaReassertBurst()
		mediaKeepAliveHandler.removeCallbacks(mediaKeepAliveRunnable)
		if (musicPersistenceEnabled) {
			startSplitAudioEnforcement()
			kickMediaPersistenceNow("enable")
			scheduleMediaReassertBurst("enable")
			mediaKeepAliveHandler.post(mediaKeepAliveRunnable)
		} else {
			stopSplitAudioEnforcement()
			ultraFastKeepAliveUntilMs = 0L
			callTransitionRecoveryUntilMs = 0L
			lastInCallFocusKickAtMs = 0L
			lastInCallRouteNudgeAtMs = 0L
			lastInCallVolumeSetAtMs = 0L
		}
	}

	private fun startSplitAudioEnforcement() {
		if (splitAudioEnforceActive) return
		splitAudioEnforceActive = true
		splitAudioEnforceHandler.removeCallbacks(splitAudioEnforceRunnable)
		splitAudioEnforceHandler.post(splitAudioEnforceRunnable)
	}

	private fun stopSplitAudioEnforcement() {
		splitAudioEnforceActive = false
		splitAudioEnforceHandler.removeCallbacks(splitAudioEnforceRunnable)
	}

	private fun cancelScheduledDisableMusicPersistence() {
		pendingDisableMusicPersistenceRunnable?.let { runnable ->
			mediaKeepAliveHandler.removeCallbacks(runnable)
		}
		pendingDisableMusicPersistenceRunnable = null
	}

	private fun scheduleDisableMusicPersistence(reason: String, delayMs: Long = 2200L) {
		cancelScheduledDisableMusicPersistence()
		val runnable = Runnable {
			pendingDisableMusicPersistenceRunnable = null
			val stillInCall = isTelephonyCallActive || hasActiveBridgeCall()
			if (stillInCall) {
				maybeLogKeepAlive("skip disable reason=$reason stillInCall=true")
				return@Runnable
			}
			setMusicPersistenceEnabled(false)
			maybeLogKeepAlive("disabled persistence reason=$reason")
		}
		pendingDisableMusicPersistenceRunnable = runnable
		mediaKeepAliveHandler.postDelayed(runnable, delayMs)
	}

	private fun startCallTransitionRecoveryWindow(reason: String, requestedDurationMs: Long? = null) {
		val defaultMs = if (isTecnoFamilyDevice()) 3000L else 2000L
		val windowMs = requestedDurationMs?.coerceIn(600L, 5000L) ?: defaultMs
		callTransitionRecoveryUntilMs = System.currentTimeMillis() + windowMs
		maybeLogKeepAlive("call-transition window started reason=$reason windowMs=$windowMs")
	}

	private fun startUltraFastKeepAliveWindow(reason: String) {
		val windowMs = if (isTecnoFamilyDevice()) 3000L else 2000L
		ultraFastKeepAliveUntilMs = System.currentTimeMillis() + windowMs
		startCallTransitionRecoveryWindow(reason, windowMs)
		maybeLogKeepAlive("ultra-fast window started reason=$reason")
	}

	private fun cancelMediaReassertBurst() {
		if (mediaKickBurstRunnables.isEmpty()) return
		mediaKickBurstRunnables.forEach { runnable ->
			mediaKeepAliveHandler.removeCallbacks(runnable)
		}
		mediaKickBurstRunnables.clear()
	}

	private fun scheduleMediaReassertBurst(reason: String) {
		if (!musicPersistenceEnabled) return
		cancelMediaReassertBurst()

		val burstDelaysMs = if (isTecnoFamilyDevice()) {
			longArrayOf(0L, 280L, 780L)
		} else {
			longArrayOf(0L, 90L, 220L, 420L)
		}
		burstDelaysMs.forEachIndexed { index, delayMs ->
			val runnable = Runnable {
				if (!musicPersistenceEnabled) return@Runnable
				val inCallNow = isTelephonyCallActive || hasActiveBridgeCall()
				if (!inCallNow) return@Runnable
				enforcePhoneCallRouteIfNeededForActiveCall()
				kickMediaPersistenceNow("$reason-burst-$index")
			}
			mediaKickBurstRunnables.add(runnable)
			if (delayMs == 0L) {
				mediaKeepAliveHandler.post(runnable)
			} else {
				mediaKeepAliveHandler.postDelayed(runnable, delayMs)
			}
		}
	}

	private fun kickMediaPersistenceNow(reason: String) {
		try {
			val inCallNow = isTelephonyCallActive || hasActiveBridgeCall()
			if (!inCallNow) {
				return
			}

			val a2dpConnected = isBluetoothA2dpConnectedForMedia()
			if (!a2dpConnected) {
				applyInCallMediaPersistenceTick("$reason-no-a2dp", allowRouteNudge = false)
				return
			}

			val fallbackApplied = applyInCallMediaPersistenceTick(reason, allowRouteNudge = true)
			maybeLogKeepAlive("kick reason=$reason a2dp=true fallbackApplied=$fallbackApplied vol=$lastMusicVolumePercent")
		} catch (e: Exception) {
			maybeLogKeepAlive("kick error reason=$reason msg=${e.message}")
		}
	}

	private fun applyInCallMediaPersistenceTick(reason: String, allowRouteNudge: Boolean): Boolean {
		val now = System.currentTimeMillis()
		var fallbackApplied = false
		val tecnoDevice = isTecnoFamilyDevice()

		if (allowRouteNudge && now - lastInCallRouteNudgeAtMs >= routeNudgeCooldownMs(now)) {
			lastInCallRouteNudgeAtMs = now
			fallbackApplied = forceMediaRouteToBluetoothForPlayback()
		}

		// On TECNO-family ROMs, repeated focus kicks during active telephony can
		// trigger focus-loss storms and pause media. Keep focus requests minimal.
		// Samsung is now included so music focus is always re-asserted during calls.
		if (!tecnoDevice && now - lastInCallFocusKickAtMs >= focusKickCooldownMs(now)) {
			lastInCallFocusKickAtMs = now
			requestAudioFocusForMusicAdaptive()
		}

		if (now - lastInCallVolumeSetAtMs >= volumeReassertCooldownMs(now)) {
			lastInCallVolumeSetAtMs = now
			setStreamVolumePercent(AudioManager.STREAM_MUSIC, lastMusicVolumePercent)
		}

		maybeLogKeepAlive("persist reason=$reason routeNudged=$fallbackApplied")
		return fallbackApplied
	}

	private fun maybeLogKeepAlive(message: String) {
		val now = System.currentTimeMillis()
		if (now - lastMediaKeepAliveLogAtMs >= 4000L) {
			lastMediaKeepAliveLogAtMs = now
			Log.d("MEDIA_KEEPALIVE", message)
		}
	}

	private fun mediaKeepAliveIntervalMs(): Long {
		if (System.currentTimeMillis() < ultraFastKeepAliveUntilMs) {
			return if (isTecnoFamilyDevice()) 420L else 140L
		}
		return if (isTecnoFamilyDevice()) 950L else 650L
	}

	private fun focusKickCooldownMs(nowMs: Long): Long {
		val inUltra = nowMs < ultraFastKeepAliveUntilMs
		return if (inUltra) {
			if (isTecnoFamilyDevice()) 1800L else 420L
		} else {
			if (isTecnoFamilyDevice()) 3600L else 980L
		}
	}

	private fun routeNudgeCooldownMs(nowMs: Long): Long {
		val inUltra = nowMs < ultraFastKeepAliveUntilMs
		return if (inUltra) {
			if (isTecnoFamilyDevice()) 700L else 320L
		} else {
			if (isTecnoFamilyDevice()) 1650L else 850L
		}
	}

	private fun volumeReassertCooldownMs(nowMs: Long): Long {
		val inUltra = nowMs < ultraFastKeepAliveUntilMs
		return if (inUltra) {
			if (isTecnoFamilyDevice()) 1800L else 1200L
		} else {
			if (isTecnoFamilyDevice()) 5200L else 3200L
		}
	}

	private fun isTecnoFamilyDevice(): Boolean {
		val maker = Build.MANUFACTURER.lowercase()
		val brand = Build.BRAND.lowercase()
		return maker.contains("tecno") ||
			maker.contains("infinix") ||
			maker.contains("itel") ||
			maker.contains("transsion") ||
			brand.contains("tecno") ||
			brand.contains("infinix") ||
			brand.contains("itel")
	}

	private fun isSamsungFamilyDevice(): Boolean {
		val maker = Build.MANUFACTURER.lowercase()
		val brand = Build.BRAND.lowercase()
		return maker.contains("samsung") || brand.contains("samsung")
	}

	private fun abandonAudioFocusInternal() {
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
			musicFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
		} else {
			@Suppress("DEPRECATION")
			audioManager.abandonAudioFocus(focusChangeListener)
		}

		musicFocusRequest = null
	}

	private fun setStreamVolumePercent(stream: Int, percent: Int) {
		val maxVolume = audioManager.getStreamMaxVolume(stream)
		val clampedPercent = percent.coerceIn(0, 100)
		val streamVolume = ((clampedPercent / 100.0) * maxVolume).roundToInt()
		audioManager.setStreamVolume(stream, streamVolume.coerceIn(0, maxVolume), 0)
	}

	private fun getStreamVolumePercent(stream: Int): Int {
		val maxVolume = audioManager.getStreamMaxVolume(stream)
		if (maxVolume == 0) return 0

		val currentVolume = audioManager.getStreamVolume(stream)
		return ((currentVolume.toDouble() / maxVolume.toDouble()) * 100.0).roundToInt().coerceIn(0, 100)
	}

	private fun setCallStreamVolumePercent(percent: Int) {
		// Keep call stream variants in sync; some devices still expose a SCO stream id.
		setStreamVolumePercent(AudioManager.STREAM_VOICE_CALL, percent)
		val scoStream = getBluetoothScoStreamIdOrNull()
		if (scoStream != null) {
			setStreamVolumePercent(scoStream, percent)
		}
	}

	private fun getCallStreamVolumePercent(): Int {
		val route = detectCurrentCallRoute()
		return if (route == "BLUETOOTH") {
			val scoPercent = getBluetoothScoStreamIdOrNull()?.let { streamId ->
				getStreamVolumePercent(streamId)
			}
			if (scoPercent != null && scoPercent > 0) {
				scoPercent
			} else {
				getStreamVolumePercent(AudioManager.STREAM_VOICE_CALL)
			}
		} else {
			getStreamVolumePercent(AudioManager.STREAM_VOICE_CALL)
		}
	}

	private fun getBluetoothScoStreamIdOrNull(): Int? {
		return try {
			val field = AudioManager::class.java.getField("STREAM_BLUETOOTH_SCO")
			field.getInt(null)
		} catch (_: Exception) {
			null
		}
	}

	private fun registerPhoneStateReceiver() {
		if (phoneStateReceiver != null) return

		phoneStateReceiver = object : BroadcastReceiver() {
			override fun onReceive(context: Context?, intent: Intent?) {
				if (intent == null) return

				when (intent.action) {
					TelephonyManager.ACTION_PHONE_STATE_CHANGED -> {
						val state = intent.getStringExtra(TelephonyManager.EXTRA_STATE)
						val number = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER)

						when (state) {
							TelephonyManager.EXTRA_STATE_RINGING -> {
								isTelephonyCallActive = true
								startSplitAudioEnforcement()
								preferredCallRoute = "PHONE"
								// Do not force MODE_IN_COMMUNICATION here; early route forcing can
								// collapse A2DP media back to phone on some OEM ROMs.
								// OFFHOOK path reasserts PHONE call route while nudging media to A2DP.
								startUltraFastKeepAliveWindow("ringing")
								cancelScheduledDisableMusicPersistence()
								setMusicPersistenceEnabled(true)
								kickMediaPersistenceNow("ringing")
								scheduleMediaReassertBurst("ringing")
								lastIncomingNumber = number
								lastIncomingCallerName = lookupContactName(number)
								notifyCallState("RINGING", number, lastIncomingCallerName)
								
								// Show notification if Bluetooth is connected
								checkAndShowCallNotification(number, lastIncomingCallerName)
							}

							TelephonyManager.EXTRA_STATE_OFFHOOK -> {
								isTelephonyCallActive = true
								startSplitAudioEnforcement()
								preferredCallRoute = "PHONE"
								enablePhoneAndBluetoothSplit("telephony-offhook")
								setMusicPersistenceEnabled(true)
								kickMediaPersistenceNow("offhook")
								scheduleMediaReassertBurst("offhook")
								notifyCallState("OFFHOOK", lastIncomingNumber, lastIncomingCallerName)
								showCallInProgressNotification(lastIncomingNumber, lastIncomingCallerName)
								// Dismiss notification when call is answered
								dismissCallNotification()
							}

							TelephonyManager.EXTRA_STATE_IDLE -> {
								isTelephonyCallActive = false
								stopSplitAudioEnforcement()
								disablePhoneAndRestoreNormal("telephony-idle")
								scheduleDisableMusicPersistence("telephony-idle")
								restorePostCallAudioState()
								notifyCallState("IDLE", lastIncomingNumber, lastIncomingCallerName)
								dismissCallNotification()
								dismissCallInProgressNotification()
								lastIncomingNumber = null
								lastIncomingCallerName = null
							}
						}
					}

					Intent.ACTION_NEW_OUTGOING_CALL -> {
						isTelephonyCallActive = true
						startSplitAudioEnforcement()
						preferredCallRoute = "PHONE"
						enablePhoneAndBluetoothSplit("outgoing-dialing")
						// Keep call target route as PHONE, but defer explicit route application
						// until OFFHOOK to avoid dropping Bluetooth media during dialing phase.
						startUltraFastKeepAliveWindow("outgoing")
						cancelScheduledDisableMusicPersistence()
						setMusicPersistenceEnabled(true)
						kickMediaPersistenceNow("outgoing")
						scheduleMediaReassertBurst("outgoing")
						val number = intent.getStringExtra(Intent.EXTRA_PHONE_NUMBER)
						lastIncomingNumber = number
						lastIncomingCallerName = lookupContactName(number)
						notifyCallState("OUTGOING", number, lastIncomingCallerName)
					}
				}
			}
		}

		val filter = IntentFilter().apply {
			addAction(TelephonyManager.ACTION_PHONE_STATE_CHANGED)
			addAction(Intent.ACTION_NEW_OUTGOING_CALL)
		}

		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
			registerReceiver(phoneStateReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
		} else {
			@Suppress("DEPRECATION")
			registerReceiver(phoneStateReceiver, filter)
		}
	}

	private fun unregisterPhoneStateReceiver() {
		val receiver = phoneStateReceiver ?: return
		try {
			unregisterReceiver(receiver)
		} catch (_: IllegalArgumentException) {
		}
		phoneStateReceiver = null
	}

	private fun registerAudioRouteReceiver() {
		if (audioRouteReceiver != null) return

		audioRouteReceiver = object : BroadcastReceiver() {
			override fun onReceive(context: Context?, intent: Intent?) {
				if (intent?.action != AudioManager.ACTION_SCO_AUDIO_STATE_UPDATED) return

				val scoState = intent.getIntExtra(
					AudioManager.EXTRA_SCO_AUDIO_STATE,
					AudioManager.SCO_AUDIO_STATE_ERROR,
				)

				when (scoState) {
					AudioManager.SCO_AUDIO_STATE_CONNECTING -> {
						if (shouldBlockSco()) {
							forceStopScoForA2dp()
							isBluetoothScoActive = false
							emitCallAudioStateUpdate()
							return
						}
					}
					AudioManager.SCO_AUDIO_STATE_CONNECTED -> {
						if (shouldBlockSco()) {
							forceStopScoForA2dp()
							isBluetoothScoActive = false
							emitCallAudioStateUpdate()
							return
						}
						isBluetoothScoActive = true
						isSpeakerOn = false
						emitCallAudioStateUpdate()
					}
					AudioManager.SCO_AUDIO_STATE_DISCONNECTED -> {
						isBluetoothScoActive = false
						emitCallAudioStateUpdate()
					}
				}
			}
		}

		val filter = IntentFilter().apply {
			addAction(AudioManager.ACTION_SCO_AUDIO_STATE_UPDATED)
		}

		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
			registerReceiver(audioRouteReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
		} else {
			@Suppress("DEPRECATION")
			registerReceiver(audioRouteReceiver, filter)
		}
	}

	private fun unregisterAudioRouteReceiver() {
		val receiver = audioRouteReceiver ?: return
		try {
			unregisterReceiver(receiver)
		} catch (_: IllegalArgumentException) {
		}
		audioRouteReceiver = null
	}

	private fun notifyCallState(state: String, number: String?, callerName: String?) {
		runOnUiThread {
			methodChannel?.invokeMethod(
				"onCallStateChanged",
				mapOf(
					"state" to state,
					"number" to number,
					"callerName" to callerName,
				),
			)
		}
	}

	private fun emitCallAudioStateUpdate() {
		val state = getCallAudioState()
		runOnUiThread {
			methodChannel?.invokeMethod("onCallAudioStateChanged", state)
			callAudioEventSink?.success(state)
		}
	}

	private fun restorePostCallAudioState() {
		try {
			scoGuardHandler.removeCallbacksAndMessages(null)
			audioManager.mode = AudioManager.MODE_NORMAL
			audioManager.isSpeakerphoneOn = false
			audioManager.isMicrophoneMute = false
			@Suppress("DEPRECATION")
			audioManager.stopBluetoothSco()
			@Suppress("DEPRECATION")
			audioManager.isBluetoothScoOn = false
			isBluetoothScoActive = false
			isSpeakerOn = false
			isMuted = false
			mediaFocusDeniedDuringCallStreak = 0
			lastMediaFocusDeniedDuringCallAtMs = 0L
			lastMediaFocusGrantedDuringCall = true
			// Release the player-level A2DP pin so normal system routing resumes.
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
				clearMediaPlayerPreferredDevice()
			}
		} catch (_: Exception) {
		}
	}

	private fun releaseAppRoutingForSystemTelephony() {
		try {
			scoGuardHandler.removeCallbacksAndMessages(null)
			preferredCallRoute = "PHONE"
			isBluetoothScoActive = false
			isSpeakerOn = false
			emitCallAudioStateUpdate()
		} catch (_: Exception) {
		}
	}

	private fun getConnectedBluetoothAudioDevice(result: MethodChannel.Result) {
		val adapter = BluetoothAdapter.getDefaultAdapter()
		if (adapter == null) {
			result.success(null)
			return
		}

		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
			checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
		) {
			result.success(null)
			return
		}

		result.success(getConnectedBluetoothAudioDeviceFast())
	}

	private fun getConnectedBluetoothAudioDeviceFast(): Map<String, String>? {
		return try {
			val adapter = BluetoothAdapter.getDefaultAdapter() ?: return null
			if (!adapter.isEnabled) {
				lastKnownBluetoothAudioDevice = null
				return null
			}

			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
				checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
			) {
				return lastKnownBluetoothAudioDevice
			}

			val a2dpConnected =
				adapter.getProfileConnectionState(BluetoothProfile.A2DP) == BluetoothProfile.STATE_CONNECTED
			val headsetConnected =
				adapter.getProfileConnectionState(BluetoothProfile.HEADSET) == BluetoothProfile.STATE_CONNECTED
			if (!a2dpConnected && !headsetConnected) {
				lastKnownBluetoothAudioDevice = null
				return null
			}

			val outputBtName = try {
				audioManager
					.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
					.firstOrNull { device ->
						device.type == android.media.AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
						device.type == android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
						device.type == android.media.AudioDeviceInfo.TYPE_BLE_SPEAKER ||
						device.type == android.media.AudioDeviceInfo.TYPE_BLE_HEADSET
					}
					?.productName
					?.toString()
					?.trim()
			} catch (_: Exception) {
				null
			}

			val bondedName = try {
				adapter.bondedDevices.firstOrNull()?.name?.trim()
			} catch (_: Exception) {
				null
			}

			val name = when {
				!outputBtName.isNullOrEmpty() && !isLikelyLocalPhoneLabel(outputBtName) -> outputBtName
				!bondedName.isNullOrEmpty() && !isLikelyLocalPhoneLabel(bondedName) -> bondedName
				lastKnownBluetoothAudioDevice?.get("name")?.isNotEmpty() == true ->
					lastKnownBluetoothAudioDevice?.get("name")!!
				else -> "Bluetooth Device"
			}

			val address = try {
				adapter.bondedDevices.firstOrNull { bonded ->
					val bondedDeviceName = bonded.name?.trim()
					!bondedDeviceName.isNullOrEmpty() && bondedDeviceName == name
				}?.address ?: ""
			} catch (_: Exception) {
				""
			}

			val resolved = mapOf(
				"name" to name,
				"address" to address,
			)
			lastKnownBluetoothAudioDevice = resolved
			resolved
		} catch (_: Exception) {
			lastKnownBluetoothAudioDevice
		}
	}

	private fun isLikelyLocalPhoneLabel(name: String?): Boolean {
		if (name == null) return false
		val value = name.trim().lowercase()
		if (value.isEmpty()) return false

		val manufacturer = Build.MANUFACTURER.lowercase()
		val model = Build.MODEL.lowercase()
		val device = Build.DEVICE.lowercase()
		if (value.contains(manufacturer) || value.contains(model) || value.contains(device)) {
			return true
		}

		val hints = listOf(
			"android",
			"phone",
			"tecno",
			"infinix",
			"itel",
			"transsion",
		)
		return hints.any { hint -> value.contains(hint) }
	}

	private fun setCallRoute(route: String): Boolean {
		return try {
			// Use the bridge-aware routing path so telephony/InCallService can own
			// call routing without local AudioManager fallback that may pull media
			// away from A2DP during call transitions.
			applyRouteFromApp(route)
		} catch (e: Exception) {
			android.util.Log.e("MainActivity", "Error setting call route: ${e.message}")
			false
		}
	}

	private fun setCallRouteViaAudioManager(route: String): Boolean {
		return try {
			val requestedRoute = when (route.uppercase()) {
				"BLUETOOTH" -> "BLUETOOTH"
				"SPEAKER" -> "SPEAKER"
				"PHONE" -> "PHONE"
				else -> "PHONE"
			}
			val targetRoute = requestedRoute

			// Avoid forcing global communication mode here; on some devices it
			// reroutes or suppresses media (A2DP) during calls.
			preferredCallRoute = targetRoute

			when (targetRoute) {
				"BLUETOOTH" -> {
					blockScoForA2dp = false
					scoGuardHandler.removeCallbacksAndMessages(null)
					isSpeakerOn = false
					audioManager.isSpeakerphoneOn = false

					if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
						try {
							audioManager.clearCommunicationDevice()
							val devices = audioManager.availableCommunicationDevices
							val bluetoothDevice = devices.find {
								it.type == android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
								it.type == android.media.AudioDeviceInfo.TYPE_BLE_HEADSET
							}
							if (bluetoothDevice != null) {
								isBluetoothScoActive = audioManager.setCommunicationDevice(bluetoothDevice)
							} else {
								@Suppress("DEPRECATION")
								audioManager.startBluetoothSco()
								@Suppress("DEPRECATION")
								audioManager.isBluetoothScoOn = true
								isBluetoothScoActive = true
							}
						} catch (_: Exception) {
							@Suppress("DEPRECATION")
							audioManager.startBluetoothSco()
							@Suppress("DEPRECATION")
							audioManager.isBluetoothScoOn = true
							isBluetoothScoActive = true
						}
					} else {
						@Suppress("DEPRECATION")
						audioManager.startBluetoothSco()
						@Suppress("DEPRECATION")
						audioManager.isBluetoothScoOn = true
						isBluetoothScoActive = true
					}
				}

				"SPEAKER" -> {
					blockScoForA2dp = true
					isSpeakerOn = true
					isBluetoothScoActive = false
					@Suppress("DEPRECATION")
					audioManager.stopBluetoothSco()
					@Suppress("DEPRECATION")
					audioManager.isBluetoothScoOn = false

					if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
						try {
							audioManager.clearCommunicationDevice()
							val devices = audioManager.availableCommunicationDevices
							val speakerDevice = devices.find {
								it.type == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
							}
							if (speakerDevice != null) {
								audioManager.setCommunicationDevice(speakerDevice)
							}
						} catch (_: Exception) {
						}
					}
					audioManager.isSpeakerphoneOn = true
					scheduleScoGuard()
				}

				"PHONE" -> {
					blockScoForA2dp = true
					isSpeakerOn = false
					isBluetoothScoActive = false
					audioManager.mode = AudioManager.MODE_NORMAL
					audioManager.isSpeakerphoneOn = false
					@Suppress("DEPRECATION")
					audioManager.stopBluetoothSco()
					@Suppress("DEPRECATION")
					audioManager.isBluetoothScoOn = false
					
					if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
						try {
							val devices = audioManager.availableCommunicationDevices
							val phoneDevice = devices.firstOrNull {
								it.type == android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE ||
								it.type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET ||
								it.type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES
							}
							if (phoneDevice != null) {
								audioManager.setCommunicationDevice(phoneDevice)
							} else {
								audioManager.clearCommunicationDevice()
							}
						} catch (_: Exception) {
							@Suppress("DEPRECATION")
							audioManager.stopBluetoothSco()
							@Suppress("DEPRECATION")
							audioManager.isBluetoothScoOn = false
						}
					}
					scheduleScoGuard()
				}

				else -> {
					// Default to phone
					return setCallRouteViaAudioManager("PHONE")
				}
			}

			if (targetRoute == "PHONE" && (isTelephonyCallActive || hasActiveBridgeCall())) {
				// Reassert media path quickly so split-audio remains stable after call
				// route application on OEM ROMs that temporarily move media to phone.
				kickMediaPersistenceNow("set-route-phone")
			}

			true
		} catch (e: Exception) {
			android.util.Log.e("MainActivity", "Error setting call route: ${e.message}")
			false
		}
	}

	private fun enablePhoneAndBluetoothSplit(source: String) {
		try {
			// Strict split policy: call audio on phone path, media on Bluetooth A2DP.
			preferredCallRoute = "PHONE"
			enforcePhoneCallRoute = true
			blockScoForA2dp = true
			audioManager.mode = AudioManager.MODE_NORMAL
			pinCommunicationToPhoneDeviceBestEffort(source)
			
			@Suppress("DEPRECATION")
			audioManager.stopBluetoothSco()
			@Suppress("DEPRECATION")
			audioManager.isBluetoothScoOn = false
			
			forceMediaRouteToBluetoothForPlayback()
			// Also apply a direct MediaPlayer pin immediately so the split takes
			// effect even before the next splitAudioEnforceRunnable tick.
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
				pinAudioPlayersToBluetoothDevice()
				scheduleBluetoothMediaPinBurst()
			}
			logRouteVerification(source)
		} catch (_: Exception) {
		}
	}

	private fun scheduleBluetoothMediaPinBurst() {
		if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
		val delaysMs = longArrayOf(80L, 240L, 520L, 980L)
		delaysMs.forEach { delayMs ->
			splitAudioEnforceHandler.postDelayed({
				try {
					pinAudioPlayersToBluetoothDevice()
				} catch (_: Exception) {
				}
			}, delayMs)
		}
	}

	private fun disablePhoneAndRestoreNormal(source: String) {
		try {
			audioManager.isSpeakerphoneOn = false
			isSpeakerOn = false
			
			@Suppress("DEPRECATION")
			audioManager.stopBluetoothSco()
			@Suppress("DEPRECATION")
			audioManager.isBluetoothScoOn = false
			
			logRouteVerification(source)
		} catch (_: Exception) {
		}
	}

	private fun pinCommunicationToPhoneDeviceBestEffort(source: String) {
		try {
			// Keep communication stream on handset path without forcing global
			// MODE_IN_COMMUNICATION, which can drag media away from A2DP on some ROMs.
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
				val devices = audioManager.availableCommunicationDevices
				val phoneDevice = devices.firstOrNull {
					it.type == android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE ||
					it.type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET ||
					it.type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES
				}

				if (phoneDevice != null) {
					audioManager.setCommunicationDevice(phoneDevice)
				}
			}

			audioManager.isSpeakerphoneOn = false
			@Suppress("DEPRECATION")
			audioManager.stopBluetoothSco()
			@Suppress("DEPRECATION")
			audioManager.isBluetoothScoOn = false
			logRouteVerification(source)
		} catch (_: Exception) {
		}
	}

	private fun toggleSpeakerphone(enable: Boolean): Boolean {
		return setCallRouteViaAudioManager(if (enable) "SPEAKER" else "PHONE")
	}

	private fun enforcePhoneCallRouteIfNeededForActiveCall() {
		try {
			val currentRoute = detectCurrentCallRoute()
			if (currentRoute == "PHONE") {
				// Route is already correct for call audio; avoid repeatedly re-pinning
				// communication device, which can collapse media to phone on some ROMs.
				logRouteVerification("enforce-route-phone-current")
				return
			}

			if (isBridgeConnected() && hasActiveBridgeCall()) {
				try {
					CallControlBridge.updateCallAudioRoute("PHONE")
					emitCallAudioStateUpdate()
					kickMediaPersistenceNow("bridge-route-phone")
					return
				} catch (_: Exception) {
				}
			}

			enablePhoneAndBluetoothSplit("enforce-route-phone-fallback")
		} catch (_: Exception) {
		}
	}

	private fun setCallMuted(mute: Boolean): Boolean {
		return try {
			audioManager.isMicrophoneMute = mute
			isMuted = mute
			true
		} catch (e: Exception) {
			android.util.Log.e("MainActivity", "Error setting mute: ${e.message}")
			false
		}
	}

	private fun getCallAudioState(): Map<String, Any> {
		val bridgedState = CallControlBridge.getState()
		val bluetoothConnectedForCall = isBluetoothHeadsetConnectedForCall()
		val detectedRoute = detectCurrentCallRoute()
		val inCallNow = isTelephonyCallActive || hasActiveBridgeCall()
		val focusDeniedStreak = if (inCallNow) mediaFocusDeniedDuringCallStreak else 0
		val lastDeniedAtMs = if (inCallNow) lastMediaFocusDeniedDuringCallAtMs else 0L
		if (bridgedState["isInCallServiceConnected"] == true && bridgedState["hasActiveCall"] == true) {
			val bridgedRouteRaw = (bridgedState["route"] ?: "PHONE") as String
			val bridgedRoute = normalizeRoute(bridgedRouteRaw)
			preferredCallRoute = bridgedRoute
			return mapOf(
				"route" to bridgedRoute,
				"isMuted" to (bridgedState["isMuted"] ?: false),
				"isSpeakerOn" to (bridgedRoute == "SPEAKER" || bridgedState["isSpeakerOn"] == true),
				"isBluetoothConnectedForCall" to bluetoothConnectedForCall,
				"mediaFocusDeniedDuringCallStreak" to focusDeniedStreak,
				"lastMediaFocusDeniedDuringCallAtMs" to lastDeniedAtMs,
				"lastMediaFocusGrantedDuringCall" to lastMediaFocusGrantedDuringCall,
			)
		}

		val route = detectedRoute

		return mapOf(
			"route" to route,
			"isMuted" to audioManager.isMicrophoneMute,
			"isSpeakerOn" to audioManager.isSpeakerphoneOn,
			"isBluetoothConnectedForCall" to bluetoothConnectedForCall,
			"mediaFocusDeniedDuringCallStreak" to focusDeniedStreak,
			"lastMediaFocusDeniedDuringCallAtMs" to lastDeniedAtMs,
			"lastMediaFocusGrantedDuringCall" to lastMediaFocusGrantedDuringCall,
		)
	}

	private fun detectCurrentCallRoute(): String {
		return try {
			if (audioManager.isSpeakerphoneOn) {
				"SPEAKER"
			} else if (isBluetoothScoActive) {
				"BLUETOOTH"
			} else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
				val device = audioManager.communicationDevice
				when (device?.type) {
					android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
					android.media.AudioDeviceInfo.TYPE_BLE_HEADSET,
					android.media.AudioDeviceInfo.TYPE_BLE_SPEAKER,
					android.media.AudioDeviceInfo.TYPE_BLE_BROADCAST,
					-> "BLUETOOTH"
					android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "SPEAKER"
					android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE,
					android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
					android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET,
					-> "PHONE"
					null -> "PHONE"
					else -> "PHONE"
				}
			} else {
				@Suppress("DEPRECATION")
				if (audioManager.isBluetoothScoOn) "BLUETOOTH" else "PHONE"
			}
		} catch (_: Exception) {
			"PHONE"
		}
	}

	private fun shouldBlockSco(): Boolean {
		if (!blockScoForA2dp) return false
		if (!enforcePhoneCallRoute) return false
		return preferredCallRoute != "BLUETOOTH"
	}

	private fun forceStopScoForA2dp() {
		try {
			audioManager.isBluetoothScoOn = false
			@Suppress("DEPRECATION")
			audioManager.stopBluetoothSco()
			@Suppress("DEPRECATION")
			audioManager.stopBluetoothSco()
			logRouteVerification("forceStopScoForA2dp")
		} catch (_: Exception) {
		}
	}

	private fun scheduleScoGuard() {
		scoGuardHandler.removeCallbacksAndMessages(null)
		listOf(300L, 600L, 1000L, 2000L).forEach { delayMs ->
			scoGuardHandler.postDelayed({
				if (shouldBlockSco()) {
					forceStopScoForA2dp()
				}
			}, delayMs)
		}
	}

	private fun initAudioRouting() {
		blockScoForA2dp = true
		preferredCallRoute = "PHONE"
		audioManager.mode = AudioManager.MODE_NORMAL
		audioManager.isSpeakerphoneOn = false
		forceStopScoForA2dp()
		scheduleScoGuard()
		emitCallAudioStateUpdate()
		logRouteVerification("initAudioRouting")
	}

	private fun callToPhoneRouting() {
		setCallRouteViaAudioManager("PHONE")
		emitCallAudioStateUpdate()
		logRouteVerification("callToPhoneRouting")
	}

	private fun callToSpeakerRouting() {
		setCallRouteViaAudioManager("SPEAKER")
		emitCallAudioStateUpdate()
		logRouteVerification("callToSpeakerRouting")
	}

	private fun stopAudioRouting() {
		scoGuardHandler.removeCallbacksAndMessages(null)
		blockScoForA2dp = false
		try {
			audioManager.isBluetoothScoOn = false
			@Suppress("DEPRECATION")
			audioManager.stopBluetoothSco()
			audioManager.isSpeakerphoneOn = false
			audioManager.mode = AudioManager.MODE_NORMAL
		} catch (_: Exception) {
		}
		emitCallAudioStateUpdate()
		logRouteVerification("stopAudioRouting")
	}

	private fun getSimpleRoute(): String {
		return if (audioManager.isSpeakerphoneOn) "speaker" else "phone"
	}

	private fun isBluetoothHeadsetConnectedForCall(): Boolean {
		return try {
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
				checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
			) {
				return false
			}

			val adapter = BluetoothAdapter.getDefaultAdapter() ?: return false
			adapter.getProfileConnectionState(BluetoothProfile.HEADSET) == BluetoothProfile.STATE_CONNECTED
		} catch (_: Exception) {
			false
		}
	}

	private fun isBluetoothA2dpConnectedForMedia(): Boolean {
		return try {
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
				checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
			) {
				return false
			}

			val adapter = BluetoothAdapter.getDefaultAdapter() ?: return false
			adapter.getProfileConnectionState(BluetoothProfile.A2DP) == BluetoothProfile.STATE_CONNECTED
		} catch (_: Exception) {
			false
		}
	}

	/**
	 * Find the first connected Bluetooth A2DP (or BLE audio) output device.
	 * Returns null if no BT output device is currently enumerated by the system.
	 */
	private fun findBluetoothA2dpOutputDevice(): android.media.AudioDeviceInfo? {
		val outputs = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
		return outputs.firstOrNull { device ->
			device.type == android.media.AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
			device.type == android.media.AudioDeviceInfo.TYPE_BLE_HEADSET ||
			device.type == android.media.AudioDeviceInfo.TYPE_BLE_SPEAKER ||
			device.type == android.media.AudioDeviceInfo.TYPE_BLE_BROADCAST
		}
	}

	/**
	 * Use reflection to reach the MediaPlayer instances inside the audioplayers
	 * plugin and call setPreferredDevice() to pin them to the A2DP device.
	 *
	 * This is the only API-level mechanism that bypasses audio policy (MODE_IN_CALL
	 * suspends A2DP globally; setPreferredDevice is a player-level hard override).
	 * Requires API 28+.
	 */
	@androidx.annotation.RequiresApi(Build.VERSION_CODES.P)
	private fun pinAudioPlayersToBluetoothDevice() {
		val a2dpDevice = findBluetoothA2dpOutputDevice() ?: return
		try {
			val fe = flutterEngine ?: return
			val pluginClass = try {
				Class.forName("xyz.luan.audioplayers.AudioplayersPlugin")
			} catch (_: ClassNotFoundException) {
				return
			}
			@Suppress("UNCHECKED_CAST")
			val flutterPluginClass = pluginClass as? Class<out FlutterPlugin> ?: return
			val plugin = fe.plugins.get(flutterPluginClass) ?: return

			val playersField = pluginClass.getDeclaredField("players")
			playersField.isAccessible = true
			@Suppress("UNCHECKED_CAST")
			val players = playersField.get(plugin)
				as? java.util.concurrent.ConcurrentHashMap<*, *> ?: return

			for (wrappedPlayer in players.values) {
				try {
					val playerField = wrappedPlayer.javaClass.getDeclaredField("player")
					playerField.isAccessible = true
					val playerWrapper = playerField.get(wrappedPlayer) ?: continue

					if (!playerWrapper.javaClass.name.endsWith("MediaPlayerWrapper")) continue

					val mpField = playerWrapper.javaClass.getDeclaredField("mediaPlayer")
					mpField.isAccessible = true
					val mp = mpField.get(playerWrapper) as? MediaPlayer ?: continue

					mp.setPreferredDevice(a2dpDevice)
					Log.d("BT_SPLIT", "Pinned MediaPlayer → A2DP: ${a2dpDevice.productName}")
				} catch (e: Exception) {
					Log.w("BT_SPLIT", "pin single player error: ${e.message}")
				}
			}
		} catch (e: Exception) {
			Log.w("BT_SPLIT", "pinAudioPlayersToBluetoothDevice error: ${e.message}")
		}
	}

	/**
	 * Clear the preferred device pin so normal routing resumes after call ends.
	 * API 28+.
	 */
	@androidx.annotation.RequiresApi(Build.VERSION_CODES.P)
	private fun clearMediaPlayerPreferredDevice() {
		try {
			val fe = flutterEngine ?: return
			val pluginClass = try {
				Class.forName("xyz.luan.audioplayers.AudioplayersPlugin")
			} catch (_: ClassNotFoundException) {
				return
			}
			@Suppress("UNCHECKED_CAST")
			val flutterPluginClass = pluginClass as? Class<out FlutterPlugin> ?: return
			val plugin = fe.plugins.get(flutterPluginClass) ?: return

			val playersField = pluginClass.getDeclaredField("players")
			playersField.isAccessible = true
			@Suppress("UNCHECKED_CAST")
			val players = playersField.get(plugin)
				as? java.util.concurrent.ConcurrentHashMap<*, *> ?: return

			for (wrappedPlayer in players.values) {
				try {
					val playerField = wrappedPlayer.javaClass.getDeclaredField("player")
					playerField.isAccessible = true
					val playerWrapper = playerField.get(wrappedPlayer) ?: continue

					if (!playerWrapper.javaClass.name.endsWith("MediaPlayerWrapper")) continue

					val mpField = playerWrapper.javaClass.getDeclaredField("mediaPlayer")
					mpField.isAccessible = true
					val mp = mpField.get(playerWrapper) as? MediaPlayer ?: continue

					mp.setPreferredDevice(null)
					Log.d("BT_SPLIT", "Cleared MediaPlayer preferred device pin")
				} catch (_: Exception) {}
			}
		} catch (_: Exception) {}
	}

	private fun forceMediaRouteToBluetoothForPlayback(): Boolean {
		var applied = false
		val inCallNow = isTelephonyCallActive || hasActiveBridgeCall()
		val samsungDevice = isSamsungFamilyDevice()
		val tecnoFamilyDevice = isTecnoFamilyDevice()
		if (!inCallNow || samsungDevice || tecnoFamilyDevice) {
			// Keep music context in normal mode outside telephony calls so A2DP
			// media route can be selected by the platform. Samsung devices often
			// require MODE_NORMAL even while telephony is active to keep media on BT.
			// TECNO/Transsion-family ROMs may also collapse media to phone path
			// unless media nudges run in MODE_NORMAL during calls.
			try {
				audioManager.mode = AudioManager.MODE_NORMAL
			} catch (_: Exception) {
			}
		}

		// Primary: pin the audioplayers MediaPlayer to the A2DP output device.
		// MediaPlayer.setPreferredDevice() is a player-level hard override —
		// it bypasses MODE_IN_CALL audio policy that normally suspends A2DP.
		// This is the only reliable mechanism for split audio during SIM calls.
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
			val a2dpDevice = findBluetoothA2dpOutputDevice()
			if (a2dpDevice != null) {
				pinAudioPlayersToBluetoothDevice()
				applied = true
				Log.d("BT_MEDIA_FALLBACK", "api28+ setPreferredDevice pin applied")
			}
		}

		// API 31+: prefer checking output devices and nudging BT media route.
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
			try {
				val outputs = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
				val hasBtOutput = outputs.any { device ->
					device.type == android.media.AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
					device.type == android.media.AudioDeviceInfo.TYPE_BLE_HEADSET ||
					device.type == android.media.AudioDeviceInfo.TYPE_BLE_SPEAKER ||
					device.type == android.media.AudioDeviceInfo.TYPE_BLE_BROADCAST
				}
				val hasA2dpProfile = isBluetoothA2dpConnectedForMedia()
				if (!hasBtOutput && !hasA2dpProfile) {
					Log.d("BT_MEDIA_FALLBACK", "api31+ no BT output device found")
					return applied
				}
				Log.d("BT_MEDIA_FALLBACK", "api31+ BT output/profile detected, applying A2DP route nudge")

				try {
					@Suppress("DEPRECATION")
					audioManager.isBluetoothA2dpOn = true
					applied = true
					Log.d("BT_MEDIA_FALLBACK", "api31+ set isBluetoothA2dpOn=true")
				} catch (_: Exception) {
					Log.d("BT_MEDIA_FALLBACK", "api31+ isBluetoothA2dpOn setter failed")
				}

				try {
					val setter = audioManager.javaClass.getMethod("setBluetoothA2dpOn", Boolean::class.javaPrimitiveType)
					setter.invoke(audioManager, true)
					applied = true
					Log.d("BT_MEDIA_FALLBACK", "api31+ reflection setBluetoothA2dpOn(true) ok")
				} catch (_: Exception) {
					Log.d("BT_MEDIA_FALLBACK", "api31+ reflection setBluetoothA2dpOn(true) failed")
				}
			} catch (e: Exception) {
				Log.e("BT_MEDIA_FALLBACK", "api31+ fallback error: ${e.message}")
			}
			Log.d("BT_MEDIA_FALLBACK", "api31+ applied=$applied")
			return applied
		}

		// Legacy fallback (Android 10 and similar): force deprecated A2DP route flag.
		try {
			@Suppress("DEPRECATION")
			audioManager.isBluetoothA2dpOn = true
			applied = true
			Log.d("BT_MEDIA_FALLBACK", "legacy set isBluetoothA2dpOn=true")
		} catch (_: Exception) {
			Log.d("BT_MEDIA_FALLBACK", "legacy isBluetoothA2dpOn setter failed")
		}

		try {
			val setter = audioManager.javaClass.getMethod("setBluetoothA2dpOn", Boolean::class.javaPrimitiveType)
			setter.invoke(audioManager, true)
			applied = true
			Log.d("BT_MEDIA_FALLBACK", "legacy reflection setBluetoothA2dpOn(true) ok")
		} catch (_: Exception) {
			Log.d("BT_MEDIA_FALLBACK", "legacy reflection setBluetoothA2dpOn(true) failed")
		}

		Log.d("BT_MEDIA_FALLBACK", "legacy applied=$applied")
		return applied
	}

	private fun endCall(): Boolean {
		return try {
			val hadBridgeCall = hasActiveBridgeCall()
			val hadTelephonyCall = isTelephonyCallActive

			if (isBridgeConnected()) {
				val endedViaInCallService = CallControlBridge.endCall()
				if (endedViaInCallService) {
					Thread.sleep(200)
					return !hasActiveBridgeCall()
				}
			}

			val endedRealCall = tryEndTelephonyCall()

			// Clean up audio routing
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
				audioManager.clearCommunicationDevice()
			} else {
				@Suppress("DEPRECATION")
				audioManager.stopBluetoothSco()
				@Suppress("DEPRECATION")
				audioManager.isBluetoothScoOn = false
			}
			
			// Reset audio mode
			audioManager.mode = AudioManager.MODE_NORMAL
			audioManager.isSpeakerphoneOn = false
			audioManager.isMicrophoneMute = false
			
			// Reset state
			isMuted = false
			isSpeakerOn = false
			isBluetoothScoActive = false

			if (endedRealCall) {
				Thread.sleep(200)
			}

			if (hadBridgeCall) {
				!hasActiveBridgeCall()
			} else if (hadTelephonyCall) {
				endedRealCall && !isTelephonyCallActive
			} else {
				endedRealCall
			}
		} catch (e: Exception) {
			android.util.Log.e("MainActivity", "Error ending call: ${e.message}")
			false
		}
	}

	private fun tryEndTelephonyCall(): Boolean {
		return try {
			val telecomManager = getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
			if (telecomManager == null) return false

			// Best effort: some devices/OS versions may allow this for default dialer only.
			val method = telecomManager.javaClass.methods.firstOrNull { it.name == "endCall" }
			val result = method?.invoke(telecomManager)
			result == true
		} catch (_: Exception) {
			false
		}
	}

	private fun openExternalMusicApp(app: String): Boolean {
		return try {
			val launched = when (app.lowercase()) {
				"spotify" -> launchPackage("com.spotify.music")
				"youtube" -> launchPackage("com.google.android.youtube")
				"local" -> launchMusicChooser()
				else -> launchMusicChooser()
			}
			launched
		} catch (_: Exception) {
			false
		}
	}

	private fun launchPackage(packageName: String): Boolean {
		val launchIntent = packageManager.getLaunchIntentForPackage(packageName) ?: return false
		launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
		startActivity(launchIntent)
		return true
	}

	private fun launchMusicChooser(): Boolean {
		val intent = Intent(Intent.ACTION_MAIN).apply {
			addCategory(Intent.CATEGORY_APP_MUSIC)
			addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
		}

		return if (intent.resolveActivity(packageManager) != null) {
			startActivity(Intent.createChooser(intent, "Open Music App").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
			true
		} else {
			false
		}
	}

	private fun openSystemSettings(target: String): Boolean {
		return try {
			when (target.lowercase()) {
				"call" -> launchSettingsIntent(
					Intent("android.settings.CALL_SETTINGS"),
					Intent(Settings.ACTION_SETTINGS),
				)
				"sound" -> launchSettingsIntent(
					Intent(Settings.ACTION_SOUND_SETTINGS),
					Intent(Settings.ACTION_SETTINGS),
				)
				"bluetooth" -> launchSettingsIntent(
					Intent(Settings.ACTION_BLUETOOTH_SETTINGS),
					Intent(Settings.ACTION_SETTINGS),
				)
				"default_apps" -> launchSettingsIntent(
					Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS),
					Intent("android.settings.MANAGE_DEFAULT_APPS_SETTINGS"),
					Intent(Settings.ACTION_APPLICATION_SETTINGS),
					buildAppDetailsIntent(),
					Intent(Settings.ACTION_SETTINGS),
				)
				"battery", "power", "background" -> openBatteryAndBackgroundSettings()
				else -> launchSettingsIntent(Intent(Settings.ACTION_SETTINGS))
			}
		} catch (_: Exception) {
			false
		}
	}

	private fun openBatteryAndBackgroundSettings(): Boolean {
		val packageUri = Uri.parse("package:$packageName")

		val tecnoCandidates = listOf(
			Intent("com.transsion.phonemaster.action.OPEN_BG_MANAGER").setPackage("com.transsion.phonemaster"),
			Intent().setClassName(
				"com.transsion.phonemaster",
				"com.itel.autobootmanager.activity.AutoBootMgrActivity",
			),
			Intent().setClassName(
				"com.transsion.phonemaster",
				"com.infinix.xmanager.activity.autostart.AutoStartActivity",
			),
			Intent().setClassName(
				"com.transsion.phonemaster",
				"com.cyin.himgr.autostart.AutoStartActivity",
			),
		)

		val androidCandidates = listOf(
			Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).setData(packageUri),
			Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
			Intent("android.settings.APP_BATTERY_SETTINGS").setData(packageUri),
			Intent("android.settings.BATTERY_SAVER_SETTINGS"),
			Intent(Settings.ACTION_APPLICATION_SETTINGS),
			buildAppDetailsIntent(),
			Intent(Settings.ACTION_SETTINGS),
		)

		return launchSettingsIntent(*(tecnoCandidates + androidCandidates).toTypedArray())
	}

	private fun buildAppDetailsIntent(): Intent {
		return Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
			data = Uri.parse("package:$packageName")
		}
	}

	private fun launchSettingsIntent(vararg intents: Intent): Boolean {
		for (intent in intents) {
			val candidate = intent.apply {
				addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
			}
			if (candidate.resolveActivity(packageManager) != null) {
				startActivity(candidate)
				return true
			}
		}
		return false
	}

	private fun requestIgnoreBatteryOptimizations(): Boolean {
		if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
			return false
		}

		return try {
			val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
			if (pm?.isIgnoringBatteryOptimizations(packageName) == true) {
				true
			} else {
				val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
					data = Uri.parse("package:$packageName")
				}
				if (intent.resolveActivity(packageManager) != null) {
					startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
					true
				} else {
					openBatteryAndBackgroundSettings()
				}
			}
		} catch (_: Exception) {
			openBatteryAndBackgroundSettings()
		}
	}

	private fun isDefaultDialer(): Boolean {
		return try {
			val selfPackages = setOfNotNull(
				packageName,
				applicationContext.packageName,
				applicationInfo?.packageName,
			).map { it.trim().lowercase() }.toSet()

			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
				val roleManager = getSystemService(Context.ROLE_SERVICE) as? RoleManager
				if (roleManager?.isRoleAvailable(RoleManager.ROLE_DIALER) == true &&
					roleManager.isRoleHeld(RoleManager.ROLE_DIALER)
				) {
					return true
				}
			}

			val telecomManager = getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
			val dialerPackage = telecomManager?.defaultDialerPackage?.trim()?.lowercase()
			dialerPackage != null && selfPackages.contains(dialerPackage)
		} catch (_: Exception) {
			false
		}
	}

	private fun requestDefaultDialerRole(): Boolean {
		return try {
			if (isDefaultDialer()) {
				return true
			}

			val candidateIntents = mutableListOf<Intent>()

			candidateIntents.add(
				Intent(TelecomManager.ACTION_CHANGE_DEFAULT_DIALER).apply {
					putExtra(TelecomManager.EXTRA_CHANGE_DEFAULT_DIALER_PACKAGE_NAME, packageName)
					addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
				},
			)

			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
				val roleManager = getSystemService(Context.ROLE_SERVICE) as? RoleManager
				if (roleManager != null && roleManager.isRoleAvailable(RoleManager.ROLE_DIALER)) {
					if (!roleManager.isRoleHeld(RoleManager.ROLE_DIALER)) {
						candidateIntents.add(
							roleManager.createRequestRoleIntent(RoleManager.ROLE_DIALER).apply {
								addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
							},
						)
					}
				}
			}

			candidateIntents.add(
				Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS).apply {
					addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
				},
			)

			candidateIntents.add(
				Intent("android.settings.MANAGE_DEFAULT_APPS_SETTINGS").apply {
					addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
				},
			)

			candidateIntents.add(
				Intent(Settings.ACTION_APPLICATION_SETTINGS).apply {
					addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
				},
			)

			if (Build.MANUFACTURER.equals("TECNO", ignoreCase = true) ||
				Build.BRAND.equals("TECNO", ignoreCase = true) ||
				Build.MANUFACTURER.equals("INFINIX", ignoreCase = true) ||
				Build.MANUFACTURER.equals("ITEL", ignoreCase = true) ||
				Build.MANUFACTURER.equals("TRANSSION", ignoreCase = true)
			) {
				candidateIntents.add(
					Intent().setClassName(
						"com.android.settings",
						"com.android.settings.Settings\$DefaultAppSettingsActivity",
					).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
				)
			}

			val launched = candidateIntents.firstOrNull { intent ->
				intent.resolveActivity(packageManager) != null
			}?.let { intent ->
				startActivity(intent)
				true
			} == true

			if (launched) {
				return true
			}

			openSystemSettings("default_apps")
		} catch (_: Exception) {
			false
		}
	}

	@Suppress("MissingPermission")
	private fun fetchFirstConnectedDeviceFromProfile(
		adapter: BluetoothAdapter,
		profileType: Int,
		onDone: (Map<String, String>?) -> Unit,
	) {
		adapter.getProfileProxy(
			this,
			object : BluetoothProfile.ServiceListener {
				override fun onServiceConnected(profile: Int, proxy: BluetoothProfile) {
					val device = proxy.connectedDevices.firstOrNull()
					val data = if (device != null) {
						mapOf(
							"name" to (device.name ?: "Bluetooth Device"),
							"address" to device.address,
						)
					} else {
						null
					}
					adapter.closeProfileProxy(profileType, proxy)
					onDone(data)
				}

				override fun onServiceDisconnected(profile: Int) {
					onDone(null)
				}
			},
			profileType,
		)
	}

	// ==================== NOTIFICATION METHODS ====================

	private fun createNotificationChannel() {
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
			val channel = NotificationChannel(
				NOTIFICATION_CHANNEL_ID,
				"Bluetooth Call Music",
				NotificationManager.IMPORTANCE_HIGH
			).apply {
				description = "Notifications for incoming calls with Bluetooth connected"
				setShowBadge(true)
			}

			val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
			notificationManager.createNotificationChannel(channel)
		}
	}

	private fun checkAndShowCallNotification(phoneNumber: String?, callerName: String?) {
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
			checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
		) {
			return
		}

		val adapter = BluetoothAdapter.getDefaultAdapter() ?: run {
			showCallNotification(phoneNumber, callerName)
			return
		}
		
		if (!adapter.isEnabled) {
			return
		}

		// If we cannot verify Bluetooth connection due permission restrictions,
		// still surface the call prompt to avoid missing critical call messaging.
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
			checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
		) {
			showCallNotification(phoneNumber, callerName)
			return
		}

		// Check if any Bluetooth audio device is connected
		isBluetoothAudioConnected { isConnected ->
			if (isConnected) {
				showCallNotification(phoneNumber, callerName)
			}
		}
	}

	@Suppress("MissingPermission")
	private fun isBluetoothAudioConnected(callback: (Boolean) -> Unit) {
		callback(getConnectedBluetoothAudioDeviceFast() != null)
	}

	private fun showCallNotification(phoneNumber: String?, callerName: String?) {
		// Check if notification permission is granted (Android 13+)
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
			checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
		) {
			return
		}

		val displayNumber = buildCallerDisplayName(phoneNumber, callerName)
		
		// Intent to open app (Yes action)
		val openAppIntent = Intent(ACTION_OPEN_APP).apply {
			setPackage(packageName)
		}
		val openAppPendingIntent = PendingIntent.getBroadcast(
			this,
			0,
			openAppIntent,
			PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
		)

		// Intent to dismiss (No action)
		val dismissIntent = Intent(ACTION_DISMISS).apply {
			setPackage(packageName)
		}
		val dismissPendingIntent = PendingIntent.getBroadcast(
			this,
			1,
			dismissIntent,
			PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
		)

		// Intent for notification tap
		val contentIntent = Intent(this, MainActivity::class.java).apply {
			flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
		}
		val contentPendingIntent = PendingIntent.getActivity(
			this,
			2,
			contentIntent,
			PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
		)

		val notification = NotificationCompat.Builder(this, NOTIFICATION_CHANNEL_ID)
			.setSmallIcon(android.R.drawable.ic_menu_call)
			.setContentTitle("Incoming call: $displayNumber")
			.setContentText("Use the bluetooth_music app")
			.setPriority(NotificationCompat.PRIORITY_HIGH)
			.setCategory(NotificationCompat.CATEGORY_CALL)
			.setAutoCancel(true)
			.setContentIntent(contentPendingIntent)
			.addAction(
				android.R.drawable.ic_menu_call,
				"Yes",
				openAppPendingIntent
			)
			.addAction(
				android.R.drawable.ic_menu_close_clear_cancel,
				"No",
				dismissPendingIntent
			)
			.build()

		try {
			NotificationManagerCompat.from(this).notify(NOTIFICATION_ID, notification)
		} catch (e: SecurityException) {
			// Permission not granted
		}
	}

	private fun showCallInProgressNotification(phoneNumber: String?, callerName: String?) {
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
			checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
		) {
			return
		}

		val displayNumber = buildCallerDisplayName(phoneNumber, callerName)

		val openAppIntent = Intent(ACTION_OPEN_APP).apply {
			setPackage(packageName)
		}
		val openAppPendingIntent = PendingIntent.getBroadcast(
			this,
			20,
			openAppIntent,
			PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
		)

		val callSettingsIntent = Intent(ACTION_OPEN_CALL_SETTINGS).apply {
			setPackage(packageName)
		}
		val callSettingsPendingIntent = PendingIntent.getBroadcast(
			this,
			21,
			callSettingsIntent,
			PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
		)

		val contentIntent = Intent(this, MainActivity::class.java).apply {
			flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
		}
		val contentPendingIntent = PendingIntent.getActivity(
			this,
			22,
			contentIntent,
			PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
		)

		val notification = NotificationCompat.Builder(this, NOTIFICATION_CHANNEL_ID)
			.setSmallIcon(android.R.drawable.ic_menu_call)
			.setContentTitle("Call in Progress: $displayNumber")
			.setContentText("Call routed to phone. Music continues on Bluetooth/media.")
			.setPriority(NotificationCompat.PRIORITY_HIGH)
			.setCategory(NotificationCompat.CATEGORY_CALL)
			.setOngoing(true)
			.setOnlyAlertOnce(true)
			.setContentIntent(contentPendingIntent)
			.addAction(
				android.R.drawable.ic_menu_manage,
				"Call Settings",
				callSettingsPendingIntent,
			)
			.addAction(
				android.R.drawable.ic_menu_view,
				"Open App",
				openAppPendingIntent,
			)
			.build()

		try {
			NotificationManagerCompat.from(this).notify(NOTIFICATION_IN_PROGRESS_ID, notification)
		} catch (_: SecurityException) {
		}
	}

	private fun buildCallerDisplayName(phoneNumber: String?, callerName: String?): String {
		if (!callerName.isNullOrBlank()) {
			return callerName
		}
		if (!phoneNumber.isNullOrBlank()) {
			return phoneNumber
		}
		return "Unknown Number"
	}

	private fun lookupContactName(phoneNumber: String?): String? {
		if (phoneNumber.isNullOrBlank()) return null

		if (checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
			return null
		}

		return try {
			val uri = Uri.withAppendedPath(
				ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
				Uri.encode(phoneNumber),
			)
			contentResolver.query(
				uri,
				arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
				null,
				null,
				null,
			)?.use { cursor ->
				if (cursor.moveToFirst()) {
					cursor.getString(0)
				} else {
					null
				}
			}
		} catch (_: Exception) {
			null
		}
	}

	private fun launchPhoneCall(number: String?, preferDialer: Boolean = false): Boolean {
		if (number.isNullOrBlank()) return false

		return try {
			// Pre-apply split routing before telecom call state callbacks arrive.
			preferredCallRoute = "PHONE"
			enforcePhoneCallRoute = true
			enablePhoneAndBluetoothSplit("launch-call")
			// Avoid forcing call route before telephony is OFFHOOK; this can pull
			// app media to the phone earpiece during the outgoing transition.
			cancelScheduledDisableMusicPersistence()
			setMusicPersistenceEnabled(true)
			startCallTransitionRecoveryWindow("launch-call", 3500L)
			kickMediaPersistenceNow("launch-call")
			scheduleMediaReassertBurst("launch-call")

			val telUri = Uri.parse("tel:${Uri.encode(number)}")

			val dialIntent = Intent(Intent.ACTION_DIAL).apply {
				data = telUri
				addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
			}

			if (preferDialer) {
				return launchExternalIntentAvoidingSelf(dialIntent)
			}

			if (checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED) {
				val directCallIntent = Intent(Intent.ACTION_CALL).apply {
					data = telUri
					addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
				}
				try {
					if (launchExternalIntentAvoidingSelf(directCallIntent)) {
						return true
					}
				} catch (_: Exception) {
					// Fall back to ACTION_DIAL below.
				}
			}

			launchExternalIntentAvoidingSelf(dialIntent)
		} catch (_: Exception) {
			false
		}
	}

	private fun launchExternalIntentAvoidingSelf(baseIntent: Intent): Boolean {
		val telecomManager = getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
		val defaultDialerPackage = telecomManager?.defaultDialerPackage

		if (!defaultDialerPackage.isNullOrBlank() && !isOwnPackage(defaultDialerPackage)) {
			try {
				startActivity(Intent(baseIntent).setPackage(defaultDialerPackage))
				return true
			} catch (_: Exception) {
			}
		}

		return try {
			@Suppress("DEPRECATION")
			val handlers = packageManager.queryIntentActivities(baseIntent, PackageManager.MATCH_DEFAULT_ONLY)
			for (resolveInfo in handlers) {
				val candidatePackage = resolveInfo.activityInfo?.packageName ?: continue
				if (isOwnPackage(candidatePackage)) continue

				try {
					startActivity(Intent(baseIntent).setPackage(candidatePackage))
					return true
				} catch (_: Exception) {
				}
			}

			startActivity(baseIntent)
			true
		} catch (_: Exception) {
			false
		}
	}

	private fun isOwnPackage(candidatePackage: String): Boolean {
		val normalized = candidatePackage.trim().lowercase()
		val ownPackages = sequenceOf(
			packageName,
			applicationInfo?.packageName,
		).filterNotNull().map { it.trim().lowercase() }.toSet()
		return normalized in ownPackages
	}

	private fun dismissCallNotification() {
		try {
			NotificationManagerCompat.from(this).cancel(NOTIFICATION_ID)
		} catch (e: Exception) {
			// Ignore
		}
	}

	private fun dismissCallInProgressNotification() {
		try {
			NotificationManagerCompat.from(this).cancel(NOTIFICATION_IN_PROGRESS_ID)
		} catch (_: Exception) {
		}
	}

	private fun registerNotificationActionReceiver() {
		if (notificationActionReceiver != null) return

		notificationActionReceiver = object : BroadcastReceiver() {
			override fun onReceive(context: Context?, intent: Intent?) {
				when (intent?.action) {
					ACTION_OPEN_APP -> {
						// Open the app
						val openIntent = Intent(context, MainActivity::class.java).apply {
							flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
						}
						startActivity(openIntent)
						dismissCallNotification()
					}
					ACTION_DISMISS -> {
						// Just dismiss the notification
						dismissCallNotification()
					}
						ACTION_OPEN_CALL_SETTINGS -> {
							openSystemSettings("call")
						}
				}
			}
		}

		val filter = IntentFilter().apply {
			addAction(ACTION_OPEN_APP)
			addAction(ACTION_DISMISS)
			addAction(ACTION_OPEN_CALL_SETTINGS)
		}

		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
			registerReceiver(notificationActionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
		} else {
			@Suppress("DEPRECATION")
			registerReceiver(notificationActionReceiver, filter)
		}
	}

	private fun unregisterNotificationActionReceiver() {
		val receiver = notificationActionReceiver ?: return
		try {
			unregisterReceiver(receiver)
		} catch (_: IllegalArgumentException) {
		}
		notificationActionReceiver = null
	}
}
