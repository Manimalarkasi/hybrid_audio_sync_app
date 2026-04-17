package com.example.app_flu_bluetooth_call_song

import java.util.concurrent.CopyOnWriteArraySet

object CallControlBridge {
    interface Listener {
        fun onAudioStateChanged(state: Map<String, Any>)
    }

    private val listeners = CopyOnWriteArraySet<Listener>()

    @Volatile
    private var service: AppInCallService? = null

    @Volatile
    private var route: String = "PHONE"

    @Volatile
    private var muted: Boolean = false

    @Volatile
    private var speakerOn: Boolean = false

    @Volatile
    private var activeCall: Boolean = false

    fun attachService(inCallService: AppInCallService) {
        service = inCallService
    }

    fun detachService(inCallService: AppInCallService) {
        if (service === inCallService) {
            service = null
            activeCall = false
            route = "PHONE"
            muted = false
            speakerOn = false
            notifyListeners()
        }
    }

    fun addListener(listener: Listener) {
        listeners.add(listener)
    }

    fun removeListener(listener: Listener) {
        listeners.remove(listener)
    }

    fun updateAudioState(newRoute: String, isMuted: Boolean, isSpeakerOn: Boolean, hasActiveCall: Boolean) {
        route = when (newRoute.uppercase()) {
            "BLUETOOTH", "SPEAKER", "PHONE" -> newRoute.uppercase()
            else -> "PHONE"
        }
        muted = isMuted
        speakerOn = isSpeakerOn
        activeCall = hasActiveCall
        notifyListeners()
    }

    fun updateCallAudioRoute(newRoute: String) {
        val normalizedRoute = when (newRoute.uppercase()) {
            "BLUETOOTH", "SPEAKER", "PHONE" -> newRoute.uppercase()
            else -> "PHONE"
        }

        service?.setRoute(normalizedRoute)

        // route = normalizedRoute
        // speakerOn = route == "SPEAKER"
        // notifyListeners()
    }

    

    fun setRoute(route: String): Boolean {
        val svc = service ?: return false
        return svc.setRoute(route)
    }

    fun setMuted(mute: Boolean): Boolean {
        val svc = service ?: return false
        return svc.setMutedForCall(mute)
    }

    fun endCall(): Boolean {
        val svc = service ?: return false
        return svc.endActiveCall()
    }

    

        fun hasActiveCall(): Boolean = activeCall

    fun getState(): Map<String, Any> {
        return mapOf(
            "route" to route,
            "isMuted" to muted,
            "isSpeakerOn" to speakerOn,
            "hasActiveCall" to activeCall,
            "isInCallServiceConnected" to (service != null),
        )
    }
    private fun notifyListeners() {
        val snapshot = getState()
        listeners.forEach { listener ->
            listener.onAudioStateChanged(snapshot)
        }
    }

}
