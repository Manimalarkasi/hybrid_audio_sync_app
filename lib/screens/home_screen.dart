import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'package:provider/provider.dart';

import '../services/permission_service.dart';
import '../services/bluetooth_manager.dart';
import '../services/call_detector.dart';
import '../services/hybrid_audio_service.dart';
import '../services/call_tone_service.dart';
import '../services/audio_player_service.dart';
import '../models/app_call_state.dart';

import 'bluetooth_screen.dart';
import 'player_screen.dart';
import 'call_screen.dart';
import 'test_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;
  late HybridAudioService _audioService;
  late CallDetector _callDetector;
  late CallToneService _callToneService;
  late AudioPlayerService _audioPlayerService;
  StreamSubscription<AppCallState?>? _callStateSubscription;
  AppCallStatus _lastCallStatus = AppCallStatus.idle;
  AppCallState? _currentCallState;

  @override
  void initState() {
    super.initState();
    _audioService = HybridAudioService();
    _callDetector = CallDetector();
    _callToneService = CallToneService();
    _audioPlayerService =
        Provider.of<AudioPlayerService>(context, listen: false);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _requestPermissions();
      await _initializeServices();
    });
  }

  Future<void> _initializeServices() async {
    await _audioService.initialize();
    await _callToneService.initialize();
    await _callDetector.initialize();
    _currentCallState = _callDetector.currentCallState;
    _audioPlayerService.setKeepPlayingDuringCall(true);
    _setupAutomaticCallAudioHandling();
  }

  void _setupAutomaticCallAudioHandling() {
    _callStateSubscription?.cancel();
    _callStateSubscription = _callDetector.callStateStream.listen((state) {
      if (state == null) return;

      final shouldUpdateUi = _currentCallState?.status != state.status ||
          _currentCallState?.phoneNumber != state.phoneNumber ||
          _currentCallState?.callerName != state.callerName;
      if (shouldUpdateUi && mounted) {
        setState(() {
          _currentCallState = state;
        });
      } else {
        _currentCallState = state;
      }

      final currentStatus = state.status;
      final statusChanged = currentStatus != _lastCallStatus;
      final wasActive = _lastCallStatus == AppCallStatus.ringing ||
          _lastCallStatus == AppCallStatus.answered ||
          _lastCallStatus == AppCallStatus.outgoing;
      final isActive = currentStatus == AppCallStatus.ringing ||
          currentStatus == AppCallStatus.answered ||
          currentStatus == AppCallStatus.outgoing;

      // Avoid repeated call-audio routing/focus churn for duplicate status events.
      if (statusChanged || (wasActive != isActive)) {
        unawaited(_syncHybridCallAudioState(state));
      }

      if (!wasActive && isActive) {
        // Keep current tab; do not auto-jump to call tab during detection.
        unawaited(_audioPlayerService.keepAliveBurstForCallDetection());
      }

      if (currentStatus == AppCallStatus.answered) {
        _callToneService.stop();
      }

      final ended = currentStatus == AppCallStatus.ended ||
          currentStatus == AppCallStatus.idle;
      if (wasActive && ended) {
        _callToneService.stop();
      }

      _lastCallStatus = currentStatus;
    });
  }

  Future<void> _syncHybridCallAudioState(AppCallState state) async {
    final status = state.status;
    final isActive = status == AppCallStatus.ringing ||
        status == AppCallStatus.answered ||
        status == AppCallStatus.outgoing;

    if (isActive) {
      // Keep transition handling lightweight here; initial burst is triggered
      // only at inactive->active boundary in listener above.
      unawaited(_audioPlayerService.keepAlivePulseForCallDetection());
      unawaited(Future<void>.delayed(
        const Duration(milliseconds: 850),
        _audioPlayerService.keepAlivePulseForCallDetection,
      ));
      await _audioService.setCallActiveStateOnly(true);
      return;
    }

    final ended = status == AppCallStatus.ended || status == AppCallStatus.idle;
    if (ended) {
      final nativeCallStillActive = await _audioService.isNativeCallActive();
      if (nativeCallStillActive) {
        // Ignore transient ended/idle pulses while native telephony is still active.
        unawaited(_audioPlayerService.keepAlivePulseForCallDetection());
        await _audioService.setCallActiveStateOnly(true);
        return;
      }
      await _audioService.setCallActiveStateOnly(false);
    }
  }

  Future<void> _requestPermissions() async {
    final hasPermissions = await PermissionService.checkPermissions();
    if (!hasPermissions) {
      await PermissionService.requestBluetoothPermissions();
    }
  }

  static final List<Widget> _widgetOptions = <Widget>[
    const PlayerScreen(),
    const BluetoothScreen(),
    const CallScreen(),
    if (kDebugMode) const TestScreen(),
  ];

  void _onItemTapped(int index) {
    setState(() {
      _selectedIndex = index;
    });
  }

  void _showTopSettingsSheet() {
    showModalBottomSheet(
      context: context,
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.call),
                title: const Text('Phone Call Settings'),
                onTap: () async {
                  Navigator.pop(context);
                  await _audioService.openSystemSettings('call');
                },
              ),
              ListTile(
                leading: const Icon(Icons.volume_up),
                title: const Text('Sound Settings'),
                onTap: () async {
                  Navigator.pop(context);
                  await _audioService.openSystemSettings('sound');
                },
              ),
              ListTile(
                leading: const Icon(Icons.bluetooth),
                title: const Text('Bluetooth Settings'),
                onTap: () async {
                  Navigator.pop(context);
                  await _audioService.openSystemSettings('bluetooth');
                },
              ),
              ListTile(
                leading: const Icon(Icons.apps),
                title: const Text('Default Apps Settings'),
                onTap: () async {
                  Navigator.pop(context);
                  await _audioService.openSystemSettings('default_apps');
                },
              ),
              ListTile(
                leading: const Icon(Icons.battery_charging_full),
                title: const Text('Battery And Background Settings'),
                onTap: () async {
                  Navigator.pop(context);
                  final requested =
                      await _audioService.requestIgnoreBatteryOptimizations();
                  if (!requested) {
                    await _audioService.openSystemSettings('battery');
                  }
                },
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bluetoothManager = Provider.of<BluetoothManager>(context);
    final callState = _currentCallState;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Bluetooth Call Music'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Settings',
            onPressed: _showTopSettingsSheet,
          ),
          // Bluetooth status indicator
          IconButton(
            icon: Icon(
              bluetoothManager.isConnected
                  ? Icons.bluetooth_connected
                  : Icons.bluetooth,
              color: bluetoothManager.isConnected ? Colors.blue : Colors.grey,
            ),
            onPressed: () {
              setState(() {
                _selectedIndex = 1;
              });
            },
          ),
          // Call status indicator
          if (callState?.isActive == true)
            Badge(
              backgroundColor: Colors.red,
              child: IconButton(
                icon: const Icon(Icons.phone),
                onPressed: () {
                  setState(() {
                    _selectedIndex = 2;
                  });
                },
              ),
            ),
        ],
      ),
      body: IndexedStack(
        index: _selectedIndex,
        children: _widgetOptions,
      ),
      bottomNavigationBar: BottomNavigationBar(
        items: const <BottomNavigationBarItem>[
          BottomNavigationBarItem(
            icon: Icon(Icons.music_note),
            label: 'Music',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.bluetooth),
            label: 'Bluetooth',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.phone),
            label: 'Calls',
          ),
          if (kDebugMode) // ✅ ADD TEST TAB ONLY IN DEBUG
            BottomNavigationBarItem(
                icon: Icon(Icons.bug_report), label: 'Test'),
        ],
        currentIndex: _selectedIndex,
        selectedItemColor: Colors.blue,
        unselectedItemColor: Colors.grey,
        onTap: _onItemTapped,
      ),
    );
  }

  @override
  void dispose() {
    _callStateSubscription?.cancel();
    super.dispose();
  }
}
