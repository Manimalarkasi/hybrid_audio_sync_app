import 'dart:async';
// import 'package:flutter/foundation.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'dart:io' show Platform;
import '../models/audio_track.dart';

class AudioPlayerService {
  void setUserInteracting() {
    _userInteractingManually = true;
    _userInteractTimer?.cancel();
    _userInteractTimer = Timer(const Duration(seconds: 2), () {
      _userInteractingManually = false;
    });
  }
    bool _userInteractingManually = false;
    Timer? _userInteractTimer;
  static const MethodChannel _platform =
      MethodChannel('bluetooth_call_music/channel');
  final AudioPlayer _audioPlayer = AudioPlayer();
  bool _mediaContextConfigured = false;
  AudioTrack? currentTrack;
  PlayerState _playerState = PlayerState.stopped;
  Timer? _keepPlayingTimer;
  bool _keepPlayingDuringCall = false;
  bool _userPausedManually = false;
  bool _isResuming = false;
  DateTime? _lastHardRestartAt;
  DateTime? _lastSoftReassertAt;
  DateTime? _aggressiveRecoverUntil;
  DateTime? _lastNativeRecoveryCheckAt;
  bool _lastKnownNativeRecoveryActive = false;
  DateTime? _lastNativeCallActiveCheckAt;
  bool _lastKnownNativeCallActive = false;
  Duration _lastKnownPosition = Duration.zero;
  bool? _isTecnoFamilyDevice;

  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durationController =
      StreamController<Duration>.broadcast();
  final StreamController<PlayerState> _playerStateController =
      StreamController<PlayerState>.broadcast();

  Stream<Duration> get positionStream => _positionController.stream;
  Stream<Duration> get durationStream => _durationController.stream;
  Stream<PlayerState> get playerStateStream => _playerStateController.stream;

  // Duration get currentPosition => _audioPlayer.position;
  // Duration get totalDuration => _audioPlayer.duration;
  PlayerState get playerState => _playerState;

  AudioPlayerService() {
    _audioPlayer.setPlayerMode(PlayerMode.mediaPlayer);
    _setupListeners();
    // Keep auto-recovery available so telephony focus glitches don't kill music.
    setKeepPlayingDuringCall(true);
  }

  void _setupListeners() {
    _audioPlayer.onPositionChanged.listen((position) {
      _lastKnownPosition = position;
      _positionController.add(position);
    });

    _audioPlayer.onDurationChanged.listen((duration) {
      _durationController.add(duration);
    });

    _audioPlayer.onPlayerStateChanged.listen((state) {
      _playerState = state;
      _playerStateController.add(state);

      // Music screen is independent of call state: always recover unexpected
      // pauses so Bluetooth playback is never interrupted by call events.
      if (_keepPlayingDuringCall &&
          (state == PlayerState.paused ||
              state == PlayerState.stopped ||
              state == PlayerState.completed) &&
          !_userPausedManually &&
          !_isResuming &&
          !_userInteractingManually) {
        Future<void>(() async {
          await _recoverPlaybackDuringCall();
        });
      }
    });

    _audioPlayer.onPlayerComplete.listen((_) {
      _playerState = PlayerState.completed;
      _playerStateController.add(PlayerState.completed);
    });
  }

  Future<void> play(AudioTrack track) async {
    try {
      if (!_mediaContextConfigured) {
        await _audioPlayer.setAudioContext(
          AudioContextConfig(
            route: AudioContextConfigRoute.system,
            focus: AudioContextConfigFocus.mixWithOthers,
            respectSilence: false,
          ).build(),
        );
        _mediaContextConfigured = true;
      }

      currentTrack = track;
      _userPausedManually = false;

      if (track.isAsset) {
        await _audioPlayer.play(AssetSource(track.filePath));
      } else {
        await _audioPlayer.play(DeviceFileSource(track.filePath));
      }

      // Pin the now-created MediaPlayer to the A2DP device.
      // Must be called AFTER play() so the internal MediaPlayer instance exists.
      try {
        await _platform.invokeMethod('forceMusicToBluetoothA2dp');
      } catch (_) {}

      _log('Playing: ${track.title}');
    } catch (e) {
      _log('Error playing audio: $e');
      rethrow;
    }
  }

  Future<void> pause() async {
    _userPausedManually = true;
    setUserInteracting();
    await _audioPlayer.pause();
    _log('Audio paused');
  }

  Future<void> resume() async {
    _userPausedManually = false;
    setUserInteracting();
    await _audioPlayer.resume();
    _log('Audio resumed');
    setUserInteracting();
  }

  void setKeepPlayingDuringCall(bool enable) {
    _keepPlayingDuringCall = enable;

    if (!enable) {
      _keepPlayingTimer?.cancel();
      _keepPlayingTimer = null;
      return;
    }

    _keepPlayingTimer ??=
        Timer.periodic(const Duration(milliseconds: 500), (_) async {
      if (!_keepPlayingDuringCall) return;
      if (currentTrack == null) return;
      if (_userPausedManually) return;

      // Music screen is independent of call state: always keep playing on BT
      // regardless of whether a call is active or being detected.
      if (_playerState == PlayerState.playing) {
        await _softReassertPlaybackDuringCall();
        return;
      }
      await _recoverPlaybackDuringCall();
    });
  }

  Future<void> _softReassertPlaybackDuringCall() async {
    if (_userPausedManually || _userInteractingManually) return;
    final now = DateTime.now();
    final inAggressiveWindow = _aggressiveRecoverUntil != null &&
        now.isBefore(_aggressiveRecoverUntil!);
    final minGap = inAggressiveWindow
        ? const Duration(milliseconds: 260)
        : const Duration(milliseconds: 1200);
    final canReassert = _lastSoftReassertAt == null ||
        now.difference(_lastSoftReassertAt!) > minGap;
    if (!canReassert) return;
    _lastSoftReassertAt = now;
    try {
      try {
        await _platform.invokeMethod('forceMusicToBluetoothA2dp');
      } catch (_) {}
      await _audioPlayer.resume();
    } catch (_) {}
  }

  Future<void> _recoverPlaybackDuringCall() async {
    if (_isResuming) return;
    if (!_keepPlayingDuringCall) return;
    if (_userPausedManually || _userInteractingManually) return;
    final track = currentTrack;
    if (track == null) return;

    final now = DateTime.now();
    final inAggressiveWindow = _aggressiveRecoverUntil != null &&
        now.isBefore(_aggressiveRecoverUntil!);
    final nativeTransitionWindow =
        await _isNativeRecoveryWindowActiveBestEffort(now);
    final nativeCallActive = await _isNativeCallActiveBestEffort(now);
    final isTecnoFamily = await _isTecnoFamilyBestEffort();
    final forceHardRestart =
        inAggressiveWindow || nativeTransitionWindow || nativeCallActive;

    try {
      _isResuming = true;

      try {
        await _platform.invokeMethod('forceMusicToBluetoothA2dp');
      } catch (_) {}

      if (!forceHardRestart) {
        await _audioPlayer.resume();
        _lastSoftReassertAt = DateTime.now();
        return;
      }

      // Prefer resume first; only hard-restart if recovery remains broken.
      try {
        await _audioPlayer.resume();
        _lastSoftReassertAt = DateTime.now();
        return;
      } catch (_) {}

      // Strict TECNO mode: during active call windows, avoid source reopen
      // entirely and rely on resume-only recovery for stability.
      if (isTecnoFamily && (nativeCallActive || nativeTransitionWindow)) {
        return;
      }

      // Some devices fully tear down media during call focus transitions.
      // Re-open source with throttling and restore last known position.
      final minHardGap = forceHardRestart
          ? const Duration(milliseconds: 1600)
          : const Duration(milliseconds: 2200);
      final canHardRestart = _lastHardRestartAt == null ||
          now.difference(_lastHardRestartAt!) > minHardGap;
      if (!canHardRestart) return;

      _lastHardRestartAt = now;
      final resumeFrom = _lastKnownPosition;
      await play(track);
      if (resumeFrom > const Duration(seconds: 1)) {
        await _audioPlayer.seek(resumeFrom);
      }
    } catch (_) {
    } finally {
      _isResuming = false;
    }
  }

  Future<bool> _isNativeRecoveryWindowActiveBestEffort(DateTime now) async {
    if (_lastNativeRecoveryCheckAt != null &&
        now.difference(_lastNativeRecoveryCheckAt!) <
            const Duration(milliseconds: 120)) {
      return _lastKnownNativeRecoveryActive;
    }

    _lastNativeRecoveryCheckAt = now;
    try {
      final raw = await _platform
          .invokeMethod<dynamic>('isCallTransitionRecoveryWindowActive');
      if (raw is Map) {
        final active = raw['active'] == true;
        _lastKnownNativeRecoveryActive = active;
        return active;
      }
      if (raw is bool) {
        _lastKnownNativeRecoveryActive = raw;
        return raw;
      }
    } catch (_) {}

    return _lastKnownNativeRecoveryActive;
  }

  Future<bool> _isNativeCallActiveBestEffort([DateTime? nowInput]) async {
    final now = nowInput ?? DateTime.now();
    if (_lastNativeCallActiveCheckAt != null &&
        now.difference(_lastNativeCallActiveCheckAt!) <
            const Duration(milliseconds: 180)) {
      return _lastKnownNativeCallActive;
    }

    _lastNativeCallActiveCheckAt = now;
    try {
      final raw =
          await _platform.invokeMethod<dynamic>('isTelephonyCallActive');
      if (raw is bool) {
        _lastKnownNativeCallActive = raw;
        return raw;
      }
    } catch (_) {}

    return _lastKnownNativeCallActive;
  }

  Future<bool> _isTecnoFamilyBestEffort() async {
    if (_isTecnoFamilyDevice != null) {
      return _isTecnoFamilyDevice!;
    }

    bool detected = false;
    if (Platform.isAndroid) {
      try {
        final manufacturer =
            await _platform.invokeMethod<dynamic>('getDeviceManufacturer');
        final brand = await _platform.invokeMethod<dynamic>('getDeviceBrand');
        final makerText = (manufacturer?.toString().toLowerCase() ?? '');
        final brandText = (brand?.toString().toLowerCase() ?? '');
        detected = makerText.contains('tecno') ||
            makerText.contains('infinix') ||
            makerText.contains('itel') ||
            makerText.contains('transsion') ||
            brandText.contains('tecno') ||
            brandText.contains('infinix') ||
            brandText.contains('itel') ||
            brandText.contains('transsion');
      } catch (_) {}
    }

    _isTecnoFamilyDevice = detected;
    return detected;
  }

  Future<void> keepAlivePulseForCallDetection() async {
    if (!_keepPlayingDuringCall) return;
    final now = DateTime.now();
    final nativeTransitionWindow =
        await _isNativeRecoveryWindowActiveBestEffort(now);
    final nativeCallActive = await _isNativeCallActiveBestEffort(now);
    final inAggressiveWindow = _aggressiveRecoverUntil != null &&
        now.isBefore(_aggressiveRecoverUntil!);
    if (!(nativeCallActive || nativeTransitionWindow || inAggressiveWindow)) {
      return;
    }
    await _recoverPlaybackDuringCall();
  }

  Future<void> keepAliveBurstForCallDetection() async {
    if (!_keepPlayingDuringCall) return;

    _aggressiveRecoverUntil =
        DateTime.now().add(const Duration(milliseconds: 3500));
    try {
      await _platform.invokeMethod('startCallTransitionRecoveryWindow', {
        'durationMs': 3500,
      });
    } catch (_) {}

    final pulseDelays = <Duration>[
      Duration.zero,
      const Duration(milliseconds: 220),
      const Duration(milliseconds: 520),
      const Duration(milliseconds: 980),
    ];

    for (final delay in pulseDelays) {
      if (delay == Duration.zero) {
        await _recoverPlaybackDuringCall();
      } else {
        Future<void>.delayed(delay, () async {
          await _recoverPlaybackDuringCall();
        });
      }
    }

    // Avoid dense burst loops here; they can cause focus thrash on TECNO ROMs.
  }

  Future<void> stop() async {
    _userPausedManually = true;
    _lastSoftReassertAt = null;
    _aggressiveRecoverUntil = null;
    await _audioPlayer.stop();
    currentTrack = null;
    _playerState = PlayerState.stopped;
    _playerStateController.add(PlayerState.stopped);
    _log('Audio stopped');
  }

  Future<void> seek(Duration position) async {
    await _audioPlayer.seek(position);
    _log('Seeked to: $position');
  }

  Future<void> setVolume(double volume) async {
    await _audioPlayer.setVolume(volume);
    _log('Volume set to: $volume');
  }

  Future<void> setPlaybackRate(double rate) async {
    await _audioPlayer.setPlaybackRate(rate);
    _log('Playback rate set to: $rate');
  }

  Future<void> release() async {
    _keepPlayingTimer?.cancel();
    _keepPlayingTimer = null;
    await stop();
    await _audioPlayer.release();
    _positionController.close();
    _durationController.close();
    _playerStateController.close();
    _log('Audio player released');
  }

  void _log(String message) {
    // In production, use a logging framework like logger
    // For now, keep print for debugging
    print('HybridAudioService: $message');
  }
}
