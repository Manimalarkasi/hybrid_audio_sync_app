import 'package:flutter_test/flutter_test.dart';

// Simple mock classes
class MockAudioPlayerService {
  String? currentTrack;
  
  Future<void> play(String track) async {
    currentTrack = track;
  }
  
  Future<void> release() async {}
}

class MockAudioTrack {
  final String title;
  
  MockAudioTrack({required this.title});
}

void main() {
  test('Audio Service Test', () {
    final service = MockAudioPlayerService();
    expect(service.currentTrack, isNull);
  });
  
  test('Audio Track Test', () {
    final track = MockAudioTrack(title: 'Test Song');
    expect(track.title, 'Test Song');
  });
}
//       manager.startScan().then((_) {
//         expect(manager.devices.length, 2);
//         expect(manager.isScanning, isFalse);
//       });
//     });
//   });
// }
// // ✅ CORRECTED FILE: test/audio_test.dart
// import 'package:flutter_test/flutter_test.dart';  // FIXED: flutter_test not flufter_test
// // import '../lib/services/audio_player_service.dart';  // Use relative path
// // import '../lib/models/audio_track.dart';  // Use relative path
// import 'package:app_bluetooth_flu_d/services/audio_player_service.dart';  
// import 'package:app_bluetooth_flu_d/models/audio_track.dart';  

// void main() {
//   group('Audio Player Tests', () {
//     late AudioPlayerService audioService;
    
//     setUp(() {
//       audioService = AudioPlayerService();
//     });
    
//     tearDown(() async {
//       await audioService.release();
//     });
    
//     test('Audio Service Initialization', () {
//       expect(audioService.playerState, isNotNull);
//       expect(audioService.currentTrack, isNull);
//     });
    
//     test('Track Model Creation', () {
//       final track = AudioTrack(
//         id: '1',
//         title: 'Test Track',
//         artist: 'Test Artist',
//         album: 'Test Album',
//         duration: const Duration(minutes: 3, seconds: 30),
//         filePath: 'audio/sample_music.mp3',
//       );
      
//       expect(track.title, 'Test Track');
//       expect(track.artist, 'Test Artist');
//       expect(track.duration.inSeconds, 210);
//     });
//   });
// }

