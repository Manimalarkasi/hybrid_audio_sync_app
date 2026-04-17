import 'dart:async';
import 'package:flutter/services.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

class HybridAudioService with ChangeNotifier {
  static const platform = MethodChannel('bluetooth_call_music/channel');
  static const _callAudioEvents =
      EventChannel('bluetooth_call_music/call_audio_events');
  late AudioSession _audioSession;
  bool _isInitialized = false;
  bool _isMusicActive = false;
  bool _isCallActive = false;
  // Strict split mode keeps call audio off Bluetooth so A2DP media can persist.
  final bool _strictSplitAudioMode = true;
  bool _allowCallMusicPersistence = false;
  // bool isMusicActive = false;
  int _currentMusicVolume = 80;
  String? _lastKnownBluetoothMediaDeviceName;
  StreamSubscription<dynamic>? _callAudioEventsSubscription;
  String _lastKnownRoute = 'PHONE';
  Timer? _callMusicKeepAliveTimer;
  DateTime? _lastAudioSessionReassertAt;
  DateTime? _lastFocusReassertAt;
  DateTime? _lastVolumeReassertAt;
  DateTime? _lastEndCallRequestAt;
  bool? _isLikelySplitRestrictedRom;
  // Remove unused field: int _currentCallVolume = 100;

  // Singleton pattern
  static final HybridAudioService _instance = HybridAudioService._internal();
  factory HybridAudioService() => _instance;
  HybridAudioService._internal();

  final StreamController<bool> _callStateController =
      StreamController<bool>.broadcast();
  Stream<bool> get callStateStream => _callStateController.stream;

  final StreamController<Map<String, dynamic>> _callAudioStateController =
      StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get callAudioStateStream =>
      _callAudioStateController.stream;

  Future<void> initialize() async {
    if (_isInitialized) return;

    try {
      // Initialize Flutter audio session
      _audioSession = await AudioSession.instance;
      await _audioSession.configure(
        AudioSessionConfiguration(
          avAudioSessionCategory: AVAudioSessionCategory.playback,
          avAudioSessionCategoryOptions:
              AVAudioSessionCategoryOptions.mixWithOthers |
                  AVAudioSessionCategoryOptions.allowBluetooth,
          avAudioSessionMode: AVAudioSessionMode.defaultMode,
          avAudioSessionRouteSharingPolicy:
              AVAudioSessionRouteSharingPolicy.defaultPolicy,
          androidAudioAttributes: const AndroidAudioAttributes(
            contentType: AndroidAudioContentType.music,
            usage: AndroidAudioUsage.media,
            flags: AndroidAudioFlags.none,
          ),
          androidAudioFocusGainType:
              AndroidAudioFocusGainType.gainTransientMayDuck,
          androidWillPauseWhenDucked:
              false, // CRITICAL: Don't pause when ducked
        ),
      );

      // Initialize native Android audio focus
      await platform.invokeMethod('initializeAudioFocus');
      await _setEnforcePhoneCallRouteBestEffort(_strictSplitAudioMode);
      await _setNativeMusicPersistenceEnabled(true);

      // Listen to audio interruptions
      _audioSession.interruptionEventStream.listen((event) {
        _handleAudioInterruption(event);
      });

      _callAudioEventsSubscription?.cancel();
      _callAudioEventsSubscription =
          _callAudioEvents.receiveBroadcastStream().listen(
        (event) {
          if (event != null) {
            handleNativeCallAudioState(event);
          }
        },
        onError: (error) {
          _logError('Call audio event stream error: $error');
        },
      );

      _isInitialized = true;
      _prepareCallRoutingCapability();
      _log('HybridAudioService initialized successfully');
    } catch (e) {
      _logError('Error initializing HybridAudioService: $e');
    }
  }

  Future<void> _prepareCallRoutingCapability() async {
    try {
      await getCallControlStatus();
    } catch (e) {
      _logError('Error preparing call routing capability: $e');
    }
  }

  void _handleAudioInterruption(AudioInterruptionEvent event) {
    _log('Audio interruption: ${event.type}, begin: ${event.begin}');

    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.duck:
          // Volume will be ducked automatically
          _log('Audio ducking started');
          break;
        case AudioInterruptionType.pause:
          if (_isMusicActive && !_isCallActive) {
            _log('Music paused due to interruption');
          }
          break;
        case AudioInterruptionType.unknown:
          _log('Unknown audio interruption started');
          break;
      }
    } else {
      switch (event.type) {
        case AudioInterruptionType.duck:
          _log('Audio ducking ended');
          break;
        case AudioInterruptionType.pause:
          if (_isCallActive) {
            _log('Music can resume now');
          }
          break;
        case AudioInterruptionType.unknown:
          _log('Unknown audio interruption ended');
          break;
      }
    }
  }

  Future<void> startMusicPlayback() async {
    //  isMusicActive = true;
    try {
      await _ensureAudioServiceReady();

      // Music screen is independent of call state: always activate the session
      // and request focus so Bluetooth playback is never blocked by call events.
      await _setAudioSessionActiveBestEffort(true);
      await _requestMusicFocusAdaptiveBestEffort();

      // Set initial volume
      await setMusicVolume(_currentMusicVolume);
      await _setNativeMusicPersistenceEnabled(true);

      if (_isCallActive) {
        // Re-evaluate bluetooth availability when user starts music during call.
        _allowCallMusicPersistence = await _hasBluetoothMediaDevice();
      }

      _isMusicActive = true;
      if (_isCallActive) {
        _startCallMusicKeepAliveLoop();
      } else {
        _stopCallMusicKeepAliveLoop();
      }
      _log('Music playback started');
    } catch (e) {
      _logError('Error starting music playback: $e');
      // Fallback: Use only Flutter audio session
      if (!_isCallActive) {
        await _setAudioSessionActiveBestEffort(true);
      }
      _isMusicActive = true;
    }
  }

  // Future<void> handleIncomingCall() async {
  //   debugPrint('📞 Handling incoming call...');
  //   try {
  //     // Request audio focus for call with ducking
  //     await platform.invokeMethod('requestAudioFocusForCall', {
  //       'duckMusic': true,
  //     });

  //     // Set audio mode to in-call
  //     await platform.invokeMethod('setAudioModeInCall');

  //     _isCallActive = true;
  //     _callStateController.add(true);

  //     _log('Incoming call handled - music should be ducking');

  //   } catch (e) {
  //     _logError('Error handling incoming call: $e');
  //     // Fallback: Use audio session
  //     await _audioSession.setActive(false);
  //     _isCallActive = true;
  //     _callStateController.add(true);
  //   }
  // }

  // Future<void> handleCallEnded() async {
  //   try {
  //     // If music was active, request focus again
  //     if (_isMusicActive) {
  //       await platform.invokeMethod('requestAudioFocusForMusic');
  //     } else {
  //       await platform.invokeMethod('abandonAudioFocus');
  //     }

  //     // Set audio mode back to normal
  //     await platform.invokeMethod('setAudioModeNormal');

  //     _isCallActive = false;
  //     _callStateController.add(false);

  //     _log('Call ended - audio focus restored');

  //   } catch (e) {
  //     _logError('Error handling call end: $e');
  //     _isCallActive = false;
  //     _callStateController.add(false);
  //     await _audioSession.setActive(true);
  //   }
  // }

  Future<void> handleIncomingCall() async {
    await _ensureAudioServiceReady();
    _isCallActive = true;
    _emitCallState(true);
    // Avoid route-enforcement churn at detection moment; it can interrupt
    // media on some vendor ROMs. Native layer still keeps call/media separated.
    await _startNativeCallTransitionRecoveryWindowBestEffort();
    await _setNativeMusicPersistenceEnabled(true);
    // Always re-request music focus so the player never stays silenced after
    // telephony steals audio focus.
    await _requestMusicFocusAdaptiveBestEffort();
    if (_isMusicActive) {
      _startCallMusicKeepAliveLoop();
    }
    _log('Call state active (music persistence active)');
  }

  Future<void> handleCallEnded() async {
    _isCallActive = false;
    _emitCallState(false);
    if (_isMusicActive) {
      await _setNativeMusicPersistenceEnabled(true);
      _stopCallMusicKeepAliveLoop();
      // Reclaim full music focus after call ends.
      await _requestMusicFocusAdaptiveBestEffort();
    } else {
      await _setNativeMusicPersistenceEnabled(false);
      _stopCallMusicKeepAliveLoop();
    }
    _log('Call state ended (music persistence reconciled)');
  }

  Future<void> setCallActiveStateOnly(bool active) async {
    _isCallActive = active;
    _emitCallState(active);
    // Keep native persistence synchronized with externally detected call state.
    if (active) {
      await _setNativeMusicPersistenceEnabled(true);
      if (_isMusicActive) {
        _startCallMusicKeepAliveLoop();
      }
    } else {
      _stopCallMusicKeepAliveLoop();
    }
  }

  Future<void> setMusicVolume(int volumePercent) async {
    try {
      await platform.invokeMethod('setMusicVolume', {
        'volume': volumePercent,
      });
      _currentMusicVolume = volumePercent;
      _log('Music volume set to $volumePercent%');
    } catch (e) {
      _logError('Error setting music volume: $e');
    }
  }

  Future<void> setCallVolume(int volumePercent) async {
    try {
      await platform.invokeMethod('setCallVolume', {
        'volume': volumePercent,
      });
      _log('Call volume set to $volumePercent%');
    } catch (e) {
      _logError('Error setting call volume: $e');
    }
  }

  Future<int> getCurrentVolume() async {
    try {
      final volume = await platform.invokeMethod('getCurrentVolume');
      return volume as int;
    } catch (e) {
      _logError('Error getting current volume: $e');
      return _currentMusicVolume;
    }
  }

  Future<int> getMusicVolume() async {
    try {
      final volume = await platform.invokeMethod('getMusicVolume');
      return volume as int;
    } catch (e) {
      _logError('Error getting music volume: $e');
      return _currentMusicVolume;
    }
  }

  Future<int> getCallVolume() async {
    try {
      final volume = await platform.invokeMethod('getCallVolume');
      return volume as int;
    } catch (e) {
      _logError('Error getting call volume: $e');
      return 100;
    }
  }

  Future<String?> getConnectedBluetoothMediaDevice() async {
    try {
      final device =
          await platform.invokeMethod('getConnectedBluetoothAudioDevice');
      if (device == null) {
        if (_isCallActive) {
          final cached = _lastKnownBluetoothMediaDeviceName?.trim();
          return (cached == null || cached.isEmpty) ? null : cached;
        }
        return null;
      }

      if (device is Map) {
        final mapped = device.map((key, value) => MapEntry('$key', value));
        final name = (mapped['name']?.toString().trim() ?? '');
        if (name.isNotEmpty) {
          _lastKnownBluetoothMediaDeviceName = name;
          return name;
        }

        if (_isCallActive) {
          final cached = _lastKnownBluetoothMediaDeviceName?.trim();
          return (cached == null || cached.isEmpty) ? null : cached;
        }
        return null;
      }

      final name = device.toString().trim();
      if (name.isNotEmpty) {
        _lastKnownBluetoothMediaDeviceName = name;
        return name;
      }

      if (_isCallActive) {
        final cached = _lastKnownBluetoothMediaDeviceName?.trim();
        return (cached == null || cached.isEmpty) ? null : cached;
      }
      return null;
    } catch (e) {
      _logError('Error getting connected bluetooth media device: $e');
      if (_isCallActive) {
        final cached = _lastKnownBluetoothMediaDeviceName?.trim();
        if (cached != null && cached.isNotEmpty) {
          return cached;
        }
      }
      return null;
    }
  }

  Future<bool> isBluetoothMediaConnected() async {
    final name = await getConnectedBluetoothMediaDevice();
    return name != null && name.trim().isNotEmpty;
  }

  Future<bool> isMusicActive() async {
    try {
      final isActive = await platform.invokeMethod('isMusicActive');
      return isActive as bool;
    } catch (e) {
      _logError('Error checking if music is active: $e');
      return _isMusicActive;
    }
  }

  Future<void> stopMusicPlayback() async {
    try {
      _isMusicActive = false;
      await _setNativeMusicPersistenceEnabled(false);
      _stopCallMusicKeepAliveLoop();
      _log('Music playback stopped');
    } catch (e) {
      _logError('Error stopping music playback: $e');
      _isMusicActive = false;
      await _setAudioSessionActiveBestEffort(false);
    }
  }

  Future<void> enableSpeakerphone(bool enable) async {
    try {
      await platform.invokeMethod('enableSpeakerphone', {
        'enable': enable,
      });
      _log('Speakerphone ${enable ? 'enabled' : 'disabled'}');
    } catch (e) {
      _logError('Error toggling speakerphone: $e');
    }
  }

  Future<bool> routeCallToBluetooth() async {
    return _setCallRoute('BLUETOOTH');
  }

  Future<bool> routeCallToSpeaker() async {
    return _setCallRoute('SPEAKER');
  }

  Future<bool> routeCallToPhone() async {
    return _setCallRoute('PHONE');
  }

  Future<bool> _setCallRoute(String targetRoute) async {
    final requestedTarget = targetRoute.toUpperCase();
    final normalizedTarget = (requestedTarget == 'PHONE' ||
            requestedTarget == 'SPEAKER' ||
            requestedTarget == 'BLUETOOTH')
        ? requestedTarget
        : 'PHONE';
    try {
      await _prepareCallRoutingCapability();

      final ok = await platform.invokeMethod('setCallRoute', {
        'route': normalizedTarget,
      });
      if (ok == true) {
        _lastKnownRoute = normalizedTarget;
        Future<void>(() async {
          try {
            await Future.delayed(const Duration(milliseconds: 120));
            final state = await getCallAudioState();
            handleNativeCallAudioState(state);
          } catch (_) {}
        });
      }
      return ok == true;
    } catch (e) {
      _logError('Error setting route $normalizedTarget: $e');
      return false;
    }
  }

  Future<bool> muteCall(bool mute) async {
    try {
      final ok = await platform.invokeMethod('muteCall', {
        'mute': mute,
      });
      _log('Call ${mute ? "muted" : "unmuted"}');
      return ok == true;
    } catch (e) {
      _logError('Error ${mute ? "muting" : "unmuting"} call: $e');
      return false;
    }
  }

  Future<bool> toggleSpeaker(bool enable) async {
    return _setCallRoute(enable ? 'SPEAKER' : 'PHONE');
  }

  Future<Map<String, dynamic>> getCallAudioState() async {
    try {
      final data = await platform.invokeMethod('getCallAudioState');
      if (data is Map) {
        return data.map((key, value) => MapEntry('$key', value));
      }
      return const {
        'route': 'PHONE',
        'isMuted': false,
        'isSpeakerOn': false,
      };
    } catch (e) {
      _logError('Error getting call audio state: $e');
      return const {
        'route': 'PHONE',
        'isMuted': false,
        'isSpeakerOn': false,
      };
    }
  }

  void handleNativeCallAudioState(dynamic rawData) {
    try {
      if (rawData is! Map) return;
      final mapped = rawData.map((key, value) => MapEntry('$key', value));
      _lastKnownRoute =
          (mapped['route']?.toString().toUpperCase() ?? _lastKnownRoute);
      if (!_callAudioStateController.isClosed) {
        _callAudioStateController.add(mapped);
      }
    } catch (e) {
      _logError('Error handling native call audio state event: $e');
    }
  }

  void _emitCallState(bool active) {
    if (!_callStateController.isClosed) {
      _callStateController.add(active);
    }
  }

  Future<bool> endCall() async {
    final now = DateTime.now();
    if (_lastEndCallRequestAt != null &&
        now.difference(_lastEndCallRequestAt!) <
            const Duration(milliseconds: 900)) {
      return false;
    }
    _lastEndCallRequestAt = now;

    try {
      final ok = await platform.invokeMethod('endCall');
      try {
        await platform.invokeMethod('stopAudio');
      } catch (_) {}
      _log('Call ended');
      return ok == true;
    } catch (e) {
      _logError('Error ending call: $e');
      return false;
    }
  }

  Future<bool> openExternalMusicApp(String app) async {
    try {
      final ok = await platform.invokeMethod('openExternalMusicApp', {
        'app': app,
      });
      return ok == true;
    } catch (e) {
      _logError('Error opening external music app ($app): $e');
      return false;
    }
  }

  Future<bool> launchPhoneCall(String phoneNumber,
      {bool preferDialer = false}) async {
    try {
      final ok = await platform.invokeMethod('launchPhoneCall', {
        'number': phoneNumber,
        'preferDialer': preferDialer,
      });
      return ok == true;
    } catch (e) {
      _logError('Error launching phone call ($phoneNumber): $e');
      return false;
    }
  }

  Future<void> prepareForOutgoingPhoneCall() async {
    await _ensureAudioServiceReady();

    // Keep strict split mode in effect, but do not force PHONE route yet.
    // Early route forcing can move app media off Bluetooth before OFFHOOK.
    await _setEnforcePhoneCallRouteBestEffort(_strictSplitAudioMode);

    // Start recovery/persistence window early so media is less likely to drop
    // during the dialer-to-offhook transition.
    await _setNativeMusicPersistenceEnabled(true);
    await _startNativeCallTransitionRecoveryWindowBestEffort();
    // Always request music focus so BT playback is not blocked by call events.
    await _requestMusicFocusAdaptiveBestEffort();

    if (_isMusicActive) {
      _startCallMusicKeepAliveLoop();
    }
  }

  Future<void> prepareForCallScreen() async {
    await _ensureAudioServiceReady();

    // Keep split mode policy active while user is on call UI.
    await _setEnforcePhoneCallRouteBestEffort(_strictSplitAudioMode);

    // Do not reconfigure session to voice profile here because this app also
    // owns music playback; native telecom stack will own real call routing.
    await _setNativeMusicPersistenceEnabled(true);
    await _requestMusicFocusAdaptiveBestEffort();
  }

  Future<bool> openSystemSettings(String target) async {
    try {
      final ok = await platform.invokeMethod('openSystemSettings', {
        'target': target,
      });
      return ok == true;
    } catch (e) {
      _logError('Error opening system settings ($target): $e');
      return false;
    }
  }

  Future<bool> requestIgnoreBatteryOptimizations() async {
    try {
      final ok =
          await platform.invokeMethod('requestIgnoreBatteryOptimizations');
      return ok == true;
    } catch (e) {
      _logError('Error requesting ignore battery optimizations: $e');
      return false;
    }
  }

  Future<bool> isDefaultDialer() async {
    try {
      final ok = await platform.invokeMethod('isDefaultDialer');
      return ok == true;
    } catch (e) {
      _logError('Error checking default dialer status: $e');
      return false;
    }
  }

  Future<bool> requestDefaultDialerRole() async {
    try {
      final ok = await platform.invokeMethod('requestDefaultDialerRole');
      return ok == true;
    } catch (e) {
      _logError('Error requesting default dialer role: $e');
      return false;
    }
  }

  Future<Map<String, dynamic>> getCallControlStatus() async {
    try {
      final data = await platform.invokeMethod('getCallControlStatus');
      if (data is Map) {
        return data.map((key, value) => MapEntry('$key', value));
      }
      return const {
        'isDefaultDialer': false,
        'isInCallServiceConnected': false,
        'hasActiveCall': false,
      };
    } catch (e) {
      _logError('Error getting call control status: $e');
      return const {
        'isDefaultDialer': false,
        'isInCallServiceConnected': false,
        'hasActiveCall': false,
      };
    }
  }

  void _startCallMusicKeepAliveLoop() {
    if (_callMusicKeepAliveTimer != null) return;

    _callMusicKeepAliveTimer =
        Timer.periodic(const Duration(milliseconds: 1200), (_) async {
      if (!_isMusicActive || !_isCallActive) {
        _stopCallMusicKeepAliveLoop();
        return;
      }

      // Track bluetooth availability, but do not block recovery loop on
      // transient detection failures during active calls.
      if (!_allowCallMusicPersistence) {
        _allowCallMusicPersistence = await _hasBluetoothMediaDevice();
      }

      final now = DateTime.now();
      final shouldReassertSession = _lastAudioSessionReassertAt == null ||
          now.difference(_lastAudioSessionReassertAt!) >
              const Duration(milliseconds: 1100);
      // During active calls, avoid setActive(true) churn; focus requests are
      // enough and safer for Bluetooth media continuity.
      if (shouldReassertSession && !_isCallActive) {
        _lastAudioSessionReassertAt = now;
        await _setAudioSessionActiveBestEffort(true);
      }

      final shouldReassertFocus = _lastFocusReassertAt == null ||
          now.difference(_lastFocusReassertAt!) >
              const Duration(milliseconds: 1800);
      if (shouldReassertFocus) {
        _lastFocusReassertAt = now;
        // Always re-request focus during call - music must keep playing on BT.
        await _requestMusicFocusAdaptiveBestEffort();
      }

      final shouldReassertVolume = _lastVolumeReassertAt == null ||
          now.difference(_lastVolumeReassertAt!) >
              const Duration(milliseconds: 2500);
      if (shouldReassertVolume) {
        _lastVolumeReassertAt = now;
        try {
          await platform.invokeMethod('setMusicVolume', {
            'volume': _currentMusicVolume,
          });
        } catch (_) {}
      }
    });
  }

  Future<void> _requestMusicFocusDuringCallBestEffort() async {
    try {
      await platform.invokeMethod('requestAudioFocusForMusicDuringCall');
    } catch (_) {
      // Device/ROM-specific fallback path: keep app alive even if unsupported.
    }
  }

  Future<void> _requestMusicFocusAdaptiveBestEffort() async {
    try {
      await platform.invokeMethod('requestAudioFocusForMusicAdaptive');
      await platform.invokeMethod('forceMusicToBluetoothA2dp');
    } catch (_) {
      // Fallback for older native layers.
      await _requestMusicFocusDuringCallBestEffort();
      try {
        await platform.invokeMethod('forceMusicToBluetoothA2dp');
      } catch (_) {}
    }
  }

  Future<bool> isLikelySplitRestrictedRom() async {
    if (_isLikelySplitRestrictedRom != null) {
      return _isLikelySplitRestrictedRom!;
    }

    try {
      final manufacturer =
          await platform.invokeMethod<dynamic>('getDeviceManufacturer');
      final brand = await platform.invokeMethod<dynamic>('getDeviceBrand');
      final makerText = (manufacturer?.toString().toLowerCase() ?? '');
      final brandText = (brand?.toString().toLowerCase() ?? '');
      final isRestricted = makerText.contains('tecno') ||
          makerText.contains('infinix') ||
          makerText.contains('itel') ||
          makerText.contains('transsion') ||
          brandText.contains('tecno') ||
          brandText.contains('infinix') ||
          brandText.contains('itel') ||
          brandText.contains('transsion');
      _isLikelySplitRestrictedRom = isRestricted;
    } catch (_) {
      _isLikelySplitRestrictedRom = false;
    }

    return _isLikelySplitRestrictedRom ?? false;
  }

  Future<void> _setNativeMusicPersistenceEnabled(bool enable) async {
    try {
      await platform.invokeMethod('setMusicPersistenceEnabled', {
        'enable': enable,
      });
    } catch (_) {}
  }

  Future<void> _startNativeCallTransitionRecoveryWindowBestEffort() async {
    try {
      await platform.invokeMethod('startCallTransitionRecoveryWindow');
    } catch (_) {}
  }

  Future<void> _setEnforcePhoneCallRouteBestEffort(bool enable) async {
    try {
      await platform.invokeMethod('setEnforcePhoneCallRoute', {
        'enable': enable,
      });
    } catch (_) {}
  }

  Future<bool> isNativeCallActive() async {
    return _isNativeCallActiveBestEffort();
  }

  Future<bool> _isNativeCallActiveBestEffort() async {
    try {
      final active = await platform.invokeMethod('isTelephonyCallActive');
      return active == true;
    } catch (_) {
      return _isCallActive;
    }
  }

  Future<void> _ensureAudioServiceReady() async {
    if (_isInitialized) return;
    try {
      await initialize();
    } catch (_) {}
  }

  Future<void> _setAudioSessionActiveBestEffort(bool active) async {
    await _ensureAudioServiceReady();
    if (!_isInitialized) return;

    try {
      await _audioSession.setActive(active);
    } catch (_) {}
  }

  Future<void> setPlayerScreenForceActive(bool active) async {
    if (!active) {
      return;
    }

    await _ensureAudioServiceReady();
    await _setNativeMusicPersistenceEnabled(true);

    final callActive = await _isNativeCallActiveBestEffort();
    if (!callActive) {
      if (_isMusicActive) {
        _startCallMusicKeepAliveLoop();
      }
      return;
    }

    await _startNativeCallTransitionRecoveryWindowBestEffort();
    await _requestMusicFocusAdaptiveBestEffort();
    _startCallMusicKeepAliveLoop();
  }

  void _stopCallMusicKeepAliveLoop() {
    _callMusicKeepAliveTimer?.cancel();
    _callMusicKeepAliveTimer = null;
    _lastAudioSessionReassertAt = null;
    _lastFocusReassertAt = null;
    _lastVolumeReassertAt = null;
  }

  Future<bool> _hasBluetoothMediaDevice() async {
    try {
      final deviceName = await getConnectedBluetoothMediaDevice();
      return deviceName != null && deviceName.trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  // Intentionally no repeated media focus requests during active calls.
  // Some vendor firmware treats these requests as conflicts and pauses media.

  // Helper methods for logging (you can replace with a proper logging framework)
  void _log(String message) {
    // In production, use a logging framework like logger
    // For now, keep print for debugging
    print('HybridAudioService: $message');
  }

  void _logError(String message) {
    // In production, use error logging
    print('HybridAudioService ERROR: $message');
  }

  @override
  void dispose() {
    unawaited(platform.invokeMethod('stopAudio'));
    stopMusicPlayback();
    _stopCallMusicKeepAliveLoop();
    _callAudioEventsSubscription?.cancel();
    _callAudioEventsSubscription = null;
    _isInitialized = false;
    // Singleton service: keep stream controllers alive for MethodChannel callbacks.
    super.dispose();
  }
}
