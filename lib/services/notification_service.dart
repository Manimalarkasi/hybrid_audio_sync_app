import 'dart:async';

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  bool _isInitialized = false;

  Future<void> initialize() async {
    if (_isInitialized) return;

    _isInitialized = true;
    _log('NotificationService initialized (no-op mode)');
  }

  Future<void> showMusicNotification({
    required String title,
    required String artist,
    required bool isPlaying,
  }) async {
    _log('Music notification requested: $title - $artist (playing: $isPlaying)');
  }

  Future<void> showCallNotification({
    required String callerName,
    required String phoneNumber,
  }) async {
    _log('Call notification requested: $callerName ($phoneNumber)');
  }

  Future<void> showSystemNotification({
    required String title,
    required String body,
    String? payload,
  }) async {
    _log('System notification requested: $title - $body (payload: $payload)');
  }

  Future<void> cancelAllNotifications() async {
    _log('Cancel all notifications requested');
  }

  Future<void> cancelMusicNotification() async {
    _log('Cancel music notification requested');
  }

  Future<void> cancelCallNotification() async {
    _log('Cancel call notification requested');
  }

  void _log(String message) {
    // In production, use a logging framework like logger
    // For now, keep print for debugging
    print('HybridAudioService: $message');
  }
}

