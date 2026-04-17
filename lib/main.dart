
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
// import 'package:flutter/foundation.dart';
import 'screens/home_screen.dart';
import 'services/bluetooth_manager.dart';
import 'services/call_detector.dart';
import 'services/hybrid_audio_service.dart';
import 'services/audio_player_service.dart';
//   // ✅ ADD THIS

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  debugPrint('🚀 Starting Bluetooth Call Music App...');
  // Initialize CallDetector for incoming call detection
  await CallDetector().initialize();

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (context) => BluetoothManager(),
        ),
        Provider<CallDetector>(
          create: (context) => CallDetector(),
          dispose: (context, service) => service.dispose(),
        ),
        Provider<HybridAudioService>(
          create: (context) => HybridAudioService(),
        ),
        Provider<AudioPlayerService>(
          create: (context) => AudioPlayerService(),
          dispose: (context, service) => service.release(),
        ),
      ],
      child: const MyApp(),
    ),
  );
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Bluetooth Call Music',
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: true,
        visualDensity: 
        VisualDensity.adaptivePlatformDensity,
        appBarTheme: const AppBarTheme(
          centerTitle: true,
          elevation: 2,
          backgroundColor: Colors.blue,
          foregroundColor: Colors.white,
        ),
        // ✅ FIXED: Use CardTheme (not CardThemeData)
        cardTheme: CardThemeData(
          elevation: 4,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          margin: const EdgeInsets.all(8),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.blue,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
            elevation: 2,
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        floatingActionButtonTheme: const FloatingActionButtonThemeData(
          backgroundColor: Colors.blue,
          foregroundColor: Colors.white,
        ),
        // Add input decoration theme
        inputDecorationTheme: InputDecorationTheme(
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: Colors.grey),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: Colors.blue, width: 2),
          ),
          contentPadding: const EdgeInsets.all(16),
        ),
      ),
      home: const HomeScreen(),
//       home: const Scaffold(
//   body: Center(
//     child: Text(
//       'HOME SCREEN LOADED',
//       style: TextStyle(fontSize: 22),
//     ),
//   ),
// ),
      debugShowCheckedModeBanner: false,
    );
  }
}