// import 'package:flutter/material.dart';
// import 'package:flutter_test/flutter_test.dart';
// import 'package:provider/provider.dart';
// import '../lib/main.dart';
// import '../lib/services/bluetooth_manager.dart';
// import '../lib/services/call_detector.dart';
// import '../lib/services/hybrid_audio_service.dart';
// import '../lib/services/audio_player_service.dart';

// // Mock classes for testing
// class MockBluetoothManager extends BluetoothManager {
//   @override
//   Future<bool> checkBluetoothStatus() async {
//     return true; // Mock as available
//   }
  
//   @override
//   Future<void> startScan({Duration timeout = const Duration(seconds: 2)}) async {
//     // Mock scanning
//     await Future.delayed(const Duration(milliseconds: 100));
//   }
// }

// void main() {
//   testWidgets('App launches successfully', (WidgetTester tester) async {
//     // Build our app with providers
//     await tester.pumpWidget(
//       MultiProvider(
//         providers: [
//           ChangeNotifierProvider(create: (_) => MockBluetoothManager()),
//           Provider(create: (_) => CallDetector()),
//           Provider(create: (_) => HybridAudioService()),
//           Provider(create: (_) => AudioPlayerService()),
//         ],
//         child: const MyApp(),
//       ),
//     );
    
//     // Verify the app title
//     expect(find.text('Bluetooth Call Music'), findsOneWidget);
    
//     // Verify navigation items
//     expect(find.byIcon(Icons.music_note), findsOneWidget);
//     expect(find.byIcon(Icons.bluetooth), findsOneWidget);
//     expect(find.byIcon(Icons.phone), findsOneWidget);
//   });
// }  @override
//   String toString() {
//     return 'BluetoothDevice(id: this.id, name: this.name, address: this.address, isConnected: this.isConnected, type: this.type)';
//   }