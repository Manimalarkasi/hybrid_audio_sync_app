package com.example.app_flu_bluetooth_call_song

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothProfile
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.OutcomeReceiver
import android.telecom.Call
import android.telecom.CallEndpoint
import android.telecom.CallEndpointException
import android.telecom.CallAudioState
import android.telecom.InCallService
import android.media.AudioManager
import android.util.Log
// import java.util.concurrent.CountDownLatch
// import java.util.concurrent.TimeUnit

class AppInCallService : InCallService() {

    companion object {
        private const val TAG = "AppInCallService"
    }

    private val trackedCalls = linkedSetOf<Call>()
    private var availableEndpoints: List<CallEndpoint> = emptyList()
    private var currentEndpointType: Int? = null
    private var pendingRequestedRoute: String? = null
    private var preferredRoute: String = "PHONE"
    private val mainHandler = Handler(Looper.getMainLooper())
    private var routeRetryCount: Int = 0

    private val routeRetryRunnable = object : Runnable {
        override fun run() {
            val targetRoute = pendingRequestedRoute ?: return
            if (getControllableCall() == null) {
                pendingRequestedRoute = null
                routeRetryCount = 0
                return
            }

            if (isRouteMatched(targetRoute, callAudioState)) {
                pendingRequestedRoute = null
                routeRetryCount = 0
                pushCurrentState()
                return
            }

            applyRouteOnce(targetRoute)
            routeRetryCount += 1

            if (routeRetryCount < 12 && pendingRequestedRoute != null) {
                mainHandler.postDelayed(this, 140)
            } else {
                pendingRequestedRoute = null
                routeRetryCount = 0
                pushCurrentState()
            }
        }
    }

    private val callCallback = object : Call.Callback() {
        override fun onStateChanged(call: Call, state: Int) {
            if (state == Call.STATE_DISCONNECTED || state == Call.STATE_DISCONNECTING) {
                trackedCalls.remove(call)
            }
            pushCurrentState()
        }
    }

    override fun onCreate() {
        super.onCreate()
        CallControlBridge.attachService(this)
        pushCurrentState()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(routeRetryRunnable)
        trackedCalls.toList().forEach {
            try {
                it.unregisterCallback(callCallback)
            } catch (_: Exception) {
            }
        }
        trackedCalls.clear()
        CallControlBridge.detachService(this)
        super.onDestroy()
    }

    override fun onCallAdded(call: Call) {
        super.onCallAdded(call)
        trackedCalls.add(call)
        try {
            call.registerCallback(callCallback)
        } catch (_: Exception) {
        }
        preferredRoute = "PHONE"
        enforcePhoneAudioManagerPolicy("onCallAdded")
        enforceInitialRoute("PHONE")
        logRouteVerification("onCallAdded")
        val pending = pendingRequestedRoute
        routeRetryCount = 0
        mainHandler.removeCallbacks(routeRetryRunnable)
        if (pending != null) {
            applyRouteOnce(pending)
            mainHandler.postDelayed(routeRetryRunnable, 120)
        }
        pushCurrentState()
    }

    override fun onCallRemoved(call: Call) {
        try {
            call.unregisterCallback(callCallback)
        } catch (_: Exception) {
        }
        trackedCalls.remove(call)
        if (getControllableCall() == null) {
            preferredRoute = "PHONE"
            pendingRequestedRoute = null
            routeRetryCount = 0
            mainHandler.removeCallbacks(routeRetryRunnable)
            restorePostCallAudioMode()
        }
        pushCurrentState()
        super.onCallRemoved(call)
    }

    override fun onCallAudioStateChanged(audioState: CallAudioState?) {
        super.onCallAudioStateChanged(audioState)
        currentEndpointType = when {
            audioState == null -> null
            audioState.route and CallAudioState.ROUTE_SPEAKER == CallAudioState.ROUTE_SPEAKER -> CallEndpoint.TYPE_SPEAKER
            audioState.route and CallAudioState.ROUTE_BLUETOOTH == CallAudioState.ROUTE_BLUETOOTH -> CallEndpoint.TYPE_BLUETOOTH
            audioState.route and CallAudioState.ROUTE_WIRED_HEADSET == CallAudioState.ROUTE_WIRED_HEADSET -> CallEndpoint.TYPE_WIRED_HEADSET
            audioState.route and CallAudioState.ROUTE_EARPIECE == CallAudioState.ROUTE_EARPIECE -> CallEndpoint.TYPE_EARPIECE
            audioState.route and CallAudioState.ROUTE_WIRED_OR_EARPIECE == CallAudioState.ROUTE_WIRED_OR_EARPIECE -> CallEndpoint.TYPE_EARPIECE
            else -> currentEndpointType
        }

        reconcilePendingRequestedRoute(audioState)
        enforcePreferredRoute(audioState)
        if (preferredRoute == "PHONE") {
            enforcePhoneAudioManagerPolicy("onCallAudioStateChanged")
            val routeFlags = audioState?.route ?: 0
            if (routeFlags and CallAudioState.ROUTE_BLUETOOTH == CallAudioState.ROUTE_BLUETOOTH) {
                forceRouteToPhone()
            }
        }
        logRouteVerification("onCallAudioStateChanged")

        pushCurrentState(audioState)
    }

    override fun onAvailableCallEndpointsChanged(endpoints: List<CallEndpoint>) {
        super.onAvailableCallEndpointsChanged(endpoints)
        availableEndpoints = endpoints
        reconcilePendingRequestedRoute(callAudioState)
        pushCurrentState()
    }

    override fun onCallEndpointChanged(endpoint: CallEndpoint) {
        super.onCallEndpointChanged(endpoint)
        currentEndpointType = endpoint.endpointType
        reconcilePendingRequestedRoute(callAudioState)
        pushCurrentState()
    }

    fun setRoute(route: String): Boolean {
        val wantedRoute = when (route.uppercase()) {
            "BLUETOOTH" -> "BLUETOOTH"
            "SPEAKER" -> "SPEAKER"
            else -> "PHONE"
        }

        preferredRoute = wantedRoute
        pendingRequestedRoute = wantedRoute
        routeRetryCount = 0
        mainHandler.removeCallbacks(routeRetryRunnable)

        if (getControllableCall() == null) {
            pushCurrentState()
            return true
        }

        val applied = applyRouteOnce(wantedRoute)

        if (isRouteMatched(wantedRoute, callAudioState)) {
            pendingRequestedRoute = null
            pushCurrentState()
            return true
        }

        if (!applied) {
            pushCurrentState()
            return false
        }

        mainHandler.postDelayed(routeRetryRunnable, 120)
        return true
    }

    private fun applyRouteOnce(wantedRoute: String): Boolean {
        if (wantedRoute == "PHONE") {
            return forceRouteToPhone()
        }

        val routeValue = when (wantedRoute) {
            "BLUETOOTH" -> CallAudioState.ROUTE_BLUETOOTH
            "SPEAKER" -> CallAudioState.ROUTE_SPEAKER
            else -> CallAudioState.ROUTE_WIRED_OR_EARPIECE
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            requestEndpointRouteChange(wantedRoute)
        }

        return try {
            setAudioRoute(routeValue)
            isRouteMatched(wantedRoute, callAudioState)
        } catch (error: Exception) {
            Log.e(TAG, "setAudioRoute failed for $wantedRoute: ${error.message}")
            false
        }
    }

    private fun reconcilePendingRequestedRoute(audioState: CallAudioState?) {
        val targetRoute = pendingRequestedRoute ?: return
        if (isRouteMatched(targetRoute, audioState)) {
            pendingRequestedRoute = null
            routeRetryCount = 0
            mainHandler.removeCallbacks(routeRetryRunnable)
            return
        }
        if (getControllableCall() == null) {
            return
        }

        mainHandler.removeCallbacks(routeRetryRunnable)
        mainHandler.post(routeRetryRunnable)
    }

    private fun enforceInitialRoute(targetRoute: String) {
        preferredRoute = targetRoute
        pendingRequestedRoute = targetRoute
        routeRetryCount = 0
        mainHandler.removeCallbacks(routeRetryRunnable)
        applyRouteOnce(targetRoute)
        mainHandler.postDelayed(routeRetryRunnable, 120)
    }

    private fun enforcePreferredRoute(audioState: CallAudioState?) {
        if (getControllableCall() == null) return
        if (pendingRequestedRoute != null) return

        val actualRoute = resolveRouteOrNull(audioState) ?: return
        val targetRoute = preferredRoute

        if (actualRoute == targetRoute) return

        pendingRequestedRoute = targetRoute
        routeRetryCount = 0
        mainHandler.removeCallbacks(routeRetryRunnable)
        applyRouteOnce(targetRoute)
        mainHandler.postDelayed(routeRetryRunnable, 120)
    }

    private fun forceRouteToPhone(): Boolean {
        enforcePhoneAudioManagerPolicy("forceRouteToPhone-before")
        if (isRouteMatched("PHONE", callAudioState)) {
            return true
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            requestEndpointRouteChange("PHONE")
        }

        return try {
            setAudioRoute(CallAudioState.ROUTE_EARPIECE)
            if (isRouteMatched("PHONE", callAudioState)) {
                enforcePhoneAudioManagerPolicy("forceRouteToPhone-earpiece")
                true
            } else {
                setAudioRoute(CallAudioState.ROUTE_WIRED_OR_EARPIECE)
                val matched = isRouteMatched("PHONE", callAudioState)
                if (matched) {
                    enforcePhoneAudioManagerPolicy("forceRouteToPhone-wired-or-earpiece")
                }
                matched
            }
        } catch (_: Exception) {
            try {
                setAudioRoute(CallAudioState.ROUTE_WIRED_OR_EARPIECE)
                val matched = isRouteMatched("PHONE", callAudioState)
                if (matched) {
                    enforcePhoneAudioManagerPolicy("forceRouteToPhone-fallback")
                }
                matched
            } catch (error: Exception) {
                Log.e(TAG, "setAudioRoute failed for PHONE: ${error.message}")
                false
            }
        }
    }

    fun setMutedForCall(mute: Boolean): Boolean {
        return try {
            setMuted(mute)
            pushCurrentState()
            true
        } catch (_: Exception) {
            false
        }
    }

    fun endActiveCall(): Boolean {
        val call = getControllableCall() ?: return false
        return try {
            call.disconnect()
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun getControllableCall(): Call? {
        return trackedCalls.firstOrNull {
            it.state != Call.STATE_DISCONNECTED && it.state != Call.STATE_DISCONNECTING
        }
    }

    private fun pushCurrentState(audioStateArg: CallAudioState? = callAudioState) {
        val audioState = audioStateArg
        val route = normalizeRoute(audioState)

        CallControlBridge.updateAudioState(
            newRoute = route,
            isMuted = audioState?.isMuted == true,
            isSpeakerOn = route == "SPEAKER",
            hasActiveCall = getControllableCall() != null,
        )
    }

    private fun isRouteMatched(targetRoute: String, audioState: CallAudioState?): Boolean {
        val actual = resolveRouteOrNull(audioState)
        return actual != null && actual == targetRoute
    }

    private fun resolveRouteOrNull(audioState: CallAudioState?): String? {
        val endpointType = currentEndpointType
        when (endpointType) {
            CallEndpoint.TYPE_BLUETOOTH -> return "BLUETOOTH"
            CallEndpoint.TYPE_SPEAKER -> return "SPEAKER"
            CallEndpoint.TYPE_EARPIECE,
            CallEndpoint.TYPE_WIRED_HEADSET,
            CallEndpoint.TYPE_STREAMING,
            -> return "PHONE"
        }

        val routeFlags = audioState?.route ?: 0

        if (routeFlags != 0) {
            return when {
                routeFlags and CallAudioState.ROUTE_SPEAKER == CallAudioState.ROUTE_SPEAKER -> "SPEAKER"
                routeFlags and CallAudioState.ROUTE_BLUETOOTH == CallAudioState.ROUTE_BLUETOOTH -> "BLUETOOTH"
                routeFlags and CallAudioState.ROUTE_WIRED_OR_EARPIECE == CallAudioState.ROUTE_WIRED_OR_EARPIECE -> "PHONE"
                routeFlags and CallAudioState.ROUTE_EARPIECE == CallAudioState.ROUTE_EARPIECE -> "PHONE"
                routeFlags and CallAudioState.ROUTE_WIRED_HEADSET == CallAudioState.ROUTE_WIRED_HEADSET -> "PHONE"
                else -> null
            }
        }

        return null
    }

    private fun normalizeRoute(audioState: CallAudioState?): String {
        return resolveRouteOrNull(audioState) ?: "PHONE"
    }

    private fun requestEndpointRouteChange(targetRoute: String): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return false

        val endpoints = availableEndpoints
        val targetEndpoint = when (targetRoute) {
            "BLUETOOTH" -> endpoints.firstOrNull { it.endpointType == CallEndpoint.TYPE_BLUETOOTH }
            "SPEAKER" -> endpoints.firstOrNull { it.endpointType == CallEndpoint.TYPE_SPEAKER }
            else -> {
                endpoints.firstOrNull { it.endpointType == CallEndpoint.TYPE_EARPIECE }
                    ?: endpoints.firstOrNull { it.endpointType == CallEndpoint.TYPE_WIRED_HEADSET }
                    ?: endpoints.firstOrNull {
                        it.endpointType != CallEndpoint.TYPE_BLUETOOTH &&
                            it.endpointType != CallEndpoint.TYPE_SPEAKER
                    }
            }
        } ?: return false

        requestCallEndpointChange(
            targetEndpoint,
            mainExecutor,
            object : OutcomeReceiver<Void, CallEndpointException> {
                override fun onResult(result: Void?) {
                    currentEndpointType = targetEndpoint.endpointType
                    reconcilePendingRequestedRoute(callAudioState)
                    pushCurrentState()
                }

                override fun onError(error: CallEndpointException) {
                    Log.e(TAG, "requestCallEndpointChange failed: ${error.message}")
                    pushCurrentState()
                }
            },
        )

        return true
    }

    private fun restorePostCallAudioMode() {
        val audioManager = getSystemService(AUDIO_SERVICE) as? AudioManager ?: return
        try {
            @Suppress("DEPRECATION")
            audioManager.stopBluetoothSco()
            @Suppress("DEPRECATION")
            audioManager.isBluetoothScoOn = false
            audioManager.mode = AudioManager.MODE_NORMAL
        } catch (_: Exception) {
        }
    }

    private fun enforcePhoneAudioManagerPolicy(source: String) {
        val audioManager = getSystemService(AUDIO_SERVICE) as? AudioManager ?: return
        try {
            // Keep communication in normal mode and pin route explicitly so
            // media has the best chance to remain on Bluetooth A2DP.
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
                }
            }
            Log.d(TAG, "phone-policy source=$source mode=${audioManager.mode} btSco=${audioManager.isBluetoothScoOn}")
        } catch (_: Exception) {
        }
    }

    private fun isSamsungFamilyDevice(): Boolean {
        val manufacturer = Build.MANUFACTURER.lowercase()
        val brand = Build.BRAND.lowercase()
        return manufacturer.contains("samsung") || brand.contains("samsung")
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
            brand.contains("itel") ||
            brand.contains("transsion")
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

    private fun logRouteVerification(source: String) {
        val audioManager = getSystemService(AUDIO_SERVICE) as? AudioManager ?: return
        val currentRoute = normalizeRoute(callAudioState)
        val separationOk = currentRoute == "PHONE" && !audioManager.isBluetoothScoOn
        Log.d("AUDIO_ROUTE", audioManager.mode.toString())
        Log.d("BT_STATUS", audioManager.isBluetoothScoOn.toString())
        Log.d("AUDIO_ROUTE", "source=$source current=${normalizeRoute(callAudioState)} preferred=$preferredRoute pending=$pendingRequestedRoute")
        Log.d("SEPARATION_OK", separationOk.toString())
    }
}
