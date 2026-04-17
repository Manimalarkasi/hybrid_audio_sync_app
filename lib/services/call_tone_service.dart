import 'package:audioplayers/audioplayers.dart';
import '../models/app_call_state.dart';

class CallToneService {
  static final CallToneService _instance = CallToneService._internal();
  factory CallToneService() => _instance;
  CallToneService._internal();

  final AudioPlayer _tonePlayer = AudioPlayer();
  String? _activeLoopAsset;

  static const String _fallbackTone = 'audio/audio.mp3';
  static const String _ringtone = 'audio/ringtone.mp3';
  static const String _dialingTone = 'audio/dialing.mp3';
  static const String _busyTone = 'audio/busy.mp3';
  static const String _noBalanceTone = 'audio/no_balance.mp3';
  static const String _unavailableTone = 'audio/number_unavailable.mp3';

  Future<void> initialize() async {
    await _tonePlayer.setAudioContext(
      AudioContextConfig(
        route: AudioContextConfigRoute.speaker,
        focus: AudioContextConfigFocus.mixWithOthers,
        respectSilence: false,
      ).build(),
    );
    await _tonePlayer.setPlayerMode(PlayerMode.mediaPlayer);
    await _tonePlayer.setVolume(1.0);
  }

  Future<void> playIncomingRingtoneLoop() async {
    if (_activeLoopAsset == _ringtone) return;
    await _playAssetLoop(_ringtone);
  }

  Future<void> playOutgoingDialingLoop() async {
    if (_activeLoopAsset == _dialingTone) return;
    await _playAssetLoop(_dialingTone);
  }

  Future<void> playEndReasonTone(AppCallEndReason reason) async {
    switch (reason) {
      case AppCallEndReason.busy:
        await _playAssetOnce(_busyTone);
        return;
      case AppCallEndReason.noBalance:
        await _playAssetOnce(_noBalanceTone);
        return;
      case AppCallEndReason.unavailableNumber:
        await _playAssetOnce(_unavailableTone);
        return;
      case AppCallEndReason.declined:
        await _playAssetOnce(_busyTone);
        return;
      case AppCallEndReason.none:
        await stop();
        return;
    }
  }

  Future<void> stop() async {
    _activeLoopAsset = null;
    await _tonePlayer.stop();
  }

  Future<void> dispose() async {
    await _tonePlayer.stop();
    await _tonePlayer.dispose();
  }

  Future<void> _playAssetLoop(String preferredAsset) async {
    _activeLoopAsset = preferredAsset;
    try {
      await _tonePlayer.stop();
      await _tonePlayer.setReleaseMode(ReleaseMode.loop);
      await _tonePlayer.play(AssetSource(preferredAsset));
    } catch (_) {
      try {
        await _tonePlayer.play(AssetSource(_fallbackTone));
      } catch (_) {
      }
    }
  }

  Future<void> _playAssetOnce(String preferredAsset) async {
    _activeLoopAsset = null;
    await _tonePlayer.stop();
    await _tonePlayer.setReleaseMode(ReleaseMode.stop);
    try {
      await _tonePlayer.play(AssetSource(preferredAsset));
    } catch (_) {
      try {
        await _tonePlayer.play(AssetSource(_fallbackTone));
      } catch (_) {
      }
    }
  }
}
