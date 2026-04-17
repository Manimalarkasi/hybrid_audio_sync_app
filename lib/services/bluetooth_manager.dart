import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:audio_session/audio_session.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart';
import '../models/bluetooth_device.dart' as local_models;

class BluetoothManager with ChangeNotifier {
  static const MethodChannel _platform =
      MethodChannel('bluetooth_call_music/channel');

  // 🔒 Singleton (DO NOT dispose from UI)
  static final BluetoothManager _instance = BluetoothManager._internal();
  factory BluetoothManager() => _instance;
  BluetoothManager._internal() {
    _safeInit();
  }

  // ================= INTERNAL STATE =================

  final List<local_models.BluetoothDevice> _devices = [];
  local_models.BluetoothDevice? _connectedDevice;
  local_models.BluetoothDevice? _lastUserConnectedDevice;

  local_models.BluetoothDevice? get connectedAudioDevice =>
      _connectedDevice;

  bool _isScanning = false;
  bool _isConnecting = false;
  bool _isConnected = false;

  bool isBluetoothAudioConnected = false;
  bool isWiredHeadsetConnected = false;
  bool isMutedByUser = false;

  AudioSession? _audioSession;
  StreamSubscription<List<ScanResult>>? _scanSub;
  Future<void>? _detectAudioDeviceInFlight;
  DateTime? _lastAudioDeviceDetectAt;

  // String? _lastConnectedDeviceId;
  // String? _lastConnectedDeviceName;

  // ================= GETTERS =================

  List<local_models.BluetoothDevice> get devices => List.unmodifiable(_devices);

  local_models.BluetoothDevice? get connectedDevice => _connectedDevice;

  bool get isScanning => _isScanning;
  bool get isConnecting => _isConnecting;
  bool get isConnected => _isConnected;

// String? get lastConnectedDeviceId => _lastConnectedDeviceId;
// String? get lastConnectedDeviceName => _lastConnectedDeviceName;
  // ================= INIT =================

  Future<void> _safeInit() async {
    if (kIsWeb) return;

    _audioSession = await AudioSession.instance;

    await _initAudioSession();
    await detectAlreadyConnectedAudioDevice();
    await loadPairedDevices();
    await detectConnectedAudioDeviceName(force: true);
    await _listenForBluetoothDisconnect();
    // await detectConnectedAudioDeviceName();
    FlutterBluePlus.adapterState.listen((state) {
      if (state != BluetoothAdapterState.on) {
        _handleBluetoothDisconnected();
      }
    });
  }

  // ================= AUDIO SESSION =================

  Future<void> _initAudioSession() async {
    await _audioSession!.configure(
      const AudioSessionConfiguration(
        androidAudioAttributes: AndroidAudioAttributes(
          usage: AndroidAudioUsage.media,
          contentType: AndroidAudioContentType.music,
        ),
        androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
        androidWillPauseWhenDucked: false,
      ),
    );

    // _audioSession!.devicesChangedEventStream.listen((event) {
    //   final allDevices = [...event.devicesAdded, ...event.devicesRemoved];

    //   isBluetoothAudioConnected = allDevices.any(
    //     (d) => d.type == AudioDeviceType.bluetoothA2dp,
    //   );

    //   isWiredHeadsetConnected = allDevices.any(
    //     (d) => d.type == AudioDeviceType.wiredHeadset,
    //   );

    //   notifyListeners();
    // });
    _audioSession!.devicesChangedEventStream.listen((event) {
      final hasBluetooth = event.devicesAdded.any(
            (d) => d.type == AudioDeviceType.bluetoothA2dp,
          ) ||
          event.devicesRemoved.any(
            (d) => d.type == AudioDeviceType.bluetoothA2dp,
          );

      if (!hasBluetooth && _isConnected) {
        _connectedDevice = null;
        _isConnected = false;
        notifyListeners();
      }
    });
  }

  // ================= DETECT CONNECTED DEVICE =================

  Future<void> detectAlreadyConnectedAudioDevice() async {
    final devices = await _audioSession?.getDevices();
    if (devices == null) return;

    AudioDevice? bluetooth;

    for (final d in devices) {
      if (d.type == AudioDeviceType.bluetoothA2dp) {
        bluetooth = d;
        break;
      }
    }

    if (bluetooth != null) {
      _connectedDevice = local_models.BluetoothDevice(
        id: 'a2dp-${bluetooth.name}',
        name: bluetooth.name.isNotEmpty ? bluetooth.name : 'Bluetooth Speaker',
        address: '',
        isConnected: true,
        type: local_models.DeviceType.speaker,
      );
      _isConnected = true;
    } else {
      _connectedDevice = null;
      _isConnected = false;
    }

    notifyListeners();
  }

  /// 🔥 Get real connected Bluetooth device name
// Future<void> detectConnectedBluetoothDevice() async {
//   try {
//     final connected = FlutterBluePlus.connectedDevices;

//     if (connected.isNotEmpty) {
//       final device = connected.first;

//       final name = device.platformName.isNotEmpty
//           ? device.platformName
//           : 'Bluetooth Device';

//       _connectedDevice = local_models.BluetoothDevice(
//         id: device.remoteId.str,
//         name: name,
//         address: device.remoteId.str,
//         isConnected: true,
//         type: _determineDeviceType(name),
//       );

//       _isConnected = true;

//       debugPrint('✅ Connected device detected: $name');
//       notifyListeners();
//     }
//   } catch (e) {
//     debugPrint('❌ Connected device detection error: $e');
//   }
// }

  Future<void> detectConnectedAudioDeviceName({bool force = false}) async {
    if (!force && _detectAudioDeviceInFlight != null) {
      await _detectAudioDeviceInFlight;
      return;
    }

    final now = DateTime.now();
    if (!force &&
        _lastAudioDeviceDetectAt != null &&
        now.difference(_lastAudioDeviceDetectAt!) <
            const Duration(milliseconds: 700)) {
      return;
    }

    final future = _detectConnectedAudioDeviceNameInternal(now);
    _detectAudioDeviceInFlight = future;
    try {
      await future;
    } finally {
      if (identical(_detectAudioDeviceInFlight, future)) {
        _detectAudioDeviceInFlight = null;
      }
    }
  }

  Future<void> _detectConnectedAudioDeviceNameInternal(DateTime now) async {
    _lastAudioDeviceDetectAt = now;

    local_models.BluetoothDevice? nextDevice;
    bool nextConnected = false;

    try {
      final nativeDevice = await _platform.invokeMethod<Map<dynamic, dynamic>>(
        'getConnectedBluetoothAudioDevice',
      );

      final nativeName = (nativeDevice?['name'] as String?)?.trim();
      final nativeAddress = (nativeDevice?['address'] as String?)?.trim();
      final isLikelyPhoneName = _looksLikePhoneName(nativeName);

      if (nativeName != null && nativeName.isNotEmpty && !isLikelyPhoneName) {
        nextDevice = local_models.BluetoothDevice(
          id: nativeAddress?.isNotEmpty == true
              ? nativeAddress!
              : 'native-audio-route',
          name: nativeName,
          address: nativeAddress ?? '',
          isConnected: true,
          type: _determineDeviceType(nativeName),
        );
        nextConnected = true;
      }
    } catch (e) {
      debugPrint('⚠️ Native Bluetooth audio lookup failed: $e');
    }

    if (!nextConnected) {
      final session = await AudioSession.instance;
      final devices = await session.getDevices();

      for (final d in devices) {
        if (d.type == AudioDeviceType.bluetoothA2dp) {
          nextDevice = local_models.BluetoothDevice(
            id: 'audio-route',
            name: d.name.isNotEmpty ? d.name : 'Bluetooth Speaker',
            address: '',
            isConnected: true,
            type: local_models.DeviceType.speaker,
          );
          nextConnected = true;
          break;
        }
      }
    }

    if (nextConnected && nextDevice != null) {
      _lastUserConnectedDevice = nextDevice;
    }

    final previousId = _connectedDevice?.id;
    final previousName = _connectedDevice?.name;
    final changed = previousId != nextDevice?.id ||
        previousName != nextDevice?.name ||
        _isConnected != nextConnected;

    _connectedDevice = nextDevice;
    _isConnected = nextConnected;

    if (changed) {
      notifyListeners();
    }
  }

  Future<void> loadPairedDevices() async {
    final bonded = await FlutterBluePlus.bondedDevices;

    for (final d in bonded) {
      final id = d.remoteId.str;

      if (_devices.any((e) => e.id == id)) continue;

      final name = d.platformName.isNotEmpty
          ? d.platformName
          : 'Paired Device (${id.length >= 5 ? id.substring(id.length - 5) : id})';

      _devices.add(
        local_models.BluetoothDevice(
          id: id,
          name: name,
          address: id,
          isConnected: false,
          type: _determineDeviceType(name),
        ),
      );
    }

    debugPrint('📎 Loaded paired devices');
    notifyListeners();
  }

  // ================= PERMISSIONS =================

  Future<bool> requestBluetoothPermissions() async {
    if (!defaultTargetPlatform.name.toLowerCase().contains('android')) {
      return true;
    }

    final sdkInt = (await DeviceInfoPlugin().androidInfo).version.sdkInt;

    if (sdkInt >= 31) {
      final statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
      ].request();
      return statuses.values.every((e) => e.isGranted);
    }

    final statuses = await [
      Permission.location,
      Permission.bluetooth,
    ].request();
    return statuses.values.every((e) => e.isGranted);
  }

  Future<bool> checkBluetoothStatus() async {
    if (kIsWeb) return false;

    try {
      final isAvailable = await FlutterBluePlus.isSupported;
      if (!isAvailable) return false;

      final state = await FlutterBluePlus.adapterState.first;
      return state == BluetoothAdapterState.on;
    } catch (e) {
      debugPrint('❌ Bluetooth check error: $e');
      return false;
    }
  }

  // ================= SCAN =================

  // Future<void> startScan({Duration timeout = const Duration(seconds: 15)}) async {
  //   if (_isScanning) return;

  //   final granted = await requestBluetoothPermissions();
  //   if (!granted) return;

  //   _devices.clear();
  //   // await detectAlreadyConnectedAudioDevice();

  //   _isScanning = true;
  //   notifyListeners();

  //   await FlutterBluePlus.startScan(timeout: timeout);

  //   _scanSub = FlutterBluePlus.scanResults.listen((results) {
  //     for (final r in results) {
  //       final id = r.device.remoteId.str;
  //       if (_devices.any((d) => d.id == id)) continue;

  //       final name = r.device.platformName.isNotEmpty
  //           ? r.device.platformName
  //           : r.advertisementData.advName.isNotEmpty
  //               ? r.advertisementData.advName
  //               : 'Unknown Device';

  //       _devices.add(
  //         local_models.BluetoothDevice(
  //           id: id,
  //           name: name,
  //           address: id,
  //           isConnected: false,
  //           type: _determineDeviceType(name),
  //         ),
  //       );
  //     }
  //     notifyListeners();
  //   });

  //   Future.delayed(timeout, stopScan);
  // }

  Future<void> startScan(
      {Duration timeout = const Duration(seconds: 15)}) async {
    if (_isScanning) return;

    final granted = await requestBluetoothPermissions();
    if (!granted) return;

    _devices.clear();
    _isScanning = true;
    notifyListeners();

    // 🔥 Load paired devices FIRST (like system UI)
    await Future.wait([
      loadPairedDevices(),
      detectConnectedAudioDeviceName(force: true),
    ]);

    await FlutterBluePlus.startScan(timeout: timeout);

    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      for (final r in results) {
        final id = r.device.remoteId.str;
        if (_devices.any((d) => d.id == id)) continue;

        final name = r.device.platformName.isNotEmpty
            ? r.device.platformName
            : r.advertisementData.advName.isNotEmpty
                ? r.advertisementData.advName
                : 'Unknown Device';

        _devices.add(
          local_models.BluetoothDevice(
            id: id,
            name: name,
            address: id,
            type: _determineDeviceType(name),
          ),
        );
      }
      notifyListeners();
    });

    Future.delayed(timeout, stopScan);
  }

  Future<void> stopScan() async {
    if (!_isScanning) return;
    await FlutterBluePlus.stopScan();
    await _scanSub?.cancel();
    _scanSub = null;
    _isScanning = false;
    notifyListeners();
  }

  // ================= CONNECT =================

  Future<void> connectToDevice(local_models.BluetoothDevice device) async {
    if (_isConnecting) return;

    final previousDevice = _connectedDevice;
    final previousIsConnected = _isConnected;

    _isConnecting = true;
    _connectedDevice = device.copyWith(isConnected: true);
    _isConnected = true;
    notifyListeners();

    try {
      final results = await FlutterBluePlus.scanResults.first;
      final result = results.firstWhere(
        (r) => r.device.remoteId.str == device.id,
      );

      await result.device.connect(autoConnect: true);
      // final services = await result.device.discoverServices();
      _lastUserConnectedDevice = device.copyWith(isConnected: true);

      _connectedDevice = _lastUserConnectedDevice;
      _isConnected = true;

      // _lastConnectedDeviceId = device.id;
      // _lastConnectedDeviceName = device.name;

      debugPrint('✅ Audio device selected: ${device.name}');
    } catch (e) {
      debugPrint('❌ Connect error: $e');
      _connectedDevice = previousDevice;
      _isConnected = previousIsConnected;
    }

    _isConnecting = false;
    notifyListeners();
  }
// Future<void> discoverServices() async {
//     if (_connectedDevice == null) return;

//     try {
//       final results = await FlutterBluePlus.scanResults.first;
//       final result = results.firstWhere(
//         (r) => r.device.remoteId.str == _connectedDevice!.id,
//       );

//       final services = await result.device.discoverServices();
//       debugPrint('🔍 Discovered ${services.length} services on ${_connectedDevice!.name}');
//     } catch (e) {
//       debugPrint('❌ Service discovery error: $e');
//     }
//   }
// }

  Future<void> disconnectDevice() async {
    if (!_isConnected || _connectedDevice == null) return;

    try {
      debugPrint('🔌 Disconnecting from ${_connectedDevice!.name}...');

      final connectedDevices =
          FlutterBluePlus.connectedDevices; // Use class name
      final device = connectedDevices.firstWhere(
          (d) => d.remoteId.str == _connectedDevice!.id,
          orElse: () => throw 'Device not connected');

      await device.disconnect();

      _connectedDevice = null;
      _isConnected = false;
      debugPrint('✅ Disconnected');
      notifyListeners();
    } catch (e) {
      debugPrint('❌ Disconnect error: $e');
    }
  }

  // ================= AUTO DISCONNECT LISTENER =================
  Future<void> _listenForBluetoothDisconnect() async {
    FlutterBluePlus.adapterState.listen((state) {
      if (state != BluetoothAdapterState.on && _isConnected) {
        _connectedDevice = null;
        _isConnected = false;
        notifyListeners();
      }
    });
  }

  // ================= MUSIC CONTROL =================

  Future<void> muteMusic() async {
    await _audioSession?.setActive(false);
    isMutedByUser = true;
    notifyListeners();
  }

  Future<void> resumeMusic() async {
    await _audioSession?.setActive(true);
    isMutedByUser = false;
    notifyListeners();
  }

  // ================= HELPERS =================

  local_models.DeviceType _determineDeviceType(String name) {
    final n = name.toLowerCase();
    if (n.contains('car')) return local_models.DeviceType.car;
    if (n.contains('head') || n.contains('ear')) {
      return local_models.DeviceType.headset;
    }
    if (n.contains('speaker') || n.contains('jbl')) {
      return local_models.DeviceType.speaker;
    }
    return local_models.DeviceType.unknown;
  }

  bool _looksLikePhoneName(String? value) {
    if (value == null) return false;
    final v = value.trim().toLowerCase();
    if (v.isEmpty) return false;

    const phoneHints = <String>[
      'tecno',
      'infinix',
      'itel',
      'transsion',
      'android',
      'redmi',
      'xiaomi',
      'samsung',
      'realme',
      'vivo',
      'oppo',
      'oneplus',
      'pixel',
      'phone',
    ];
    return phoneHints.any(v.contains);
  }

  void _handleBluetoothDisconnected() {
    if (_isConnected) {
      _connectedDevice = null;
      _isConnected = false;
      debugPrint('🔴 Bluetooth disconnected');
      notifyListeners();
    }
  }
}

  
//   // ================= DISPOSE =================
//   @override
//   void dispose() {
//     _disposed = true;
//     _scanSub?.cancel();
//     _adapterSub?.cancel();
//     super.dispose();
//   }
// }




