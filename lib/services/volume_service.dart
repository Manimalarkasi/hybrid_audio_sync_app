import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

class VolumeService {
  static const platform = MethodChannel('bluetooth_call_music/volume');
  
  static Future<void> setMusicVolume(int volume) async {
    try {
      await platform.invokeMethod('setMusicVolume', {'volume': volume});
      debugPrint('🔊 Music volume set to $volume%');
    } catch (e) {
      debugPrint('❌ Volume error: $e');
    }
  }
  
  static Future<void> setCallVolume(int volume) async {
    try {
      await platform.invokeMethod('setCallVolume', {'volume': volume});
      debugPrint('📞 Call volume set to $volume%');
    } catch (e) {
      debugPrint('❌ Call volume error: $e');
    }
  }
  
  static Future<void> duckMusicForCall() async {
    try {
      await platform.invokeMethod('duckMusicForCall');
      debugPrint('🔉 Music volume ducked for call');
    } catch (e) {
      debugPrint('❌ Duck error: $e');
    }
  }
  
  static Future<void> restoreMusicVolume() async {
    try {
      await platform.invokeMethod('restoreMusicVolume');
      debugPrint('🔊 Music volume restored');
    } catch (e) {
      debugPrint('❌ Restore error: $e');
    }
  }
}
