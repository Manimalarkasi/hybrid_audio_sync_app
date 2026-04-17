// import 'dart:async';
// import 'package:flutter/services.dart';
// import 'package:telephony/telephony.dart' hide CallState;
// import '../models/call_state.dart';

// class CallDetector {
//   static final CallDetector _instance = CallDetector._internal();
//   factory CallDetector() => _instance;
//   CallDetector._internal();

//   final Telephony telephony = Telephony.instance;
//   final StreamController<CallState> _callStateController =
//       StreamController<CallState>.broadcast();

//   Stream<CallState?> get callStateStream => _callStateController.stream;
//   CallState? currentCallState;

//   Future<void> initialize() async {
//     try {
//       // Check permission
//       final hasPermission = await telephony.requestPhoneAndSmsPermissions;
//       if (hasPermission != true) {
//         print('Phone permissions not granted');
//         return;
//       }

//       // Listen for call events
//       telephony.listenIncomingCall(
//         onNewCall: (phoneNumber) {
//           _handleIncomingCall(phoneNumber);
//         },
//         onCallEnded: (phoneNumber) {
//           _handleCallEnded();
//         },
//         onMissedCall: (phoneNumber) {
//           _handleMissedCall(phoneNumber);
//         },
//         listenInBackground: false,
//       );

//       // Also listen via MethodChannel for Android native detection
//       const MethodChannel('bluetooth_call_music/channel')
//           .setMethodCallHandler(_handleMethodCall);

//       print('CallDetector initialized');

//     } catch (e) {
//       print('Error initializing CallDetector: $e');
//     }
//   }

//   Future<dynamic> _handleMethodCall(MethodCall call) async {
//     if (call.method == 'onCallStateChanged') {
//       final data = call.arguments as Map<dynamic, dynamic>;
//       final callState = CallState.fromMap({
//         'state': data['state'],
//         'number': data['number'],
//       });

//       _updateCallState(callState);
//     }
//   }

//   void _handleIncomingCall(String? phoneNumber) {
//     final callState = CallState(
//       status: CallStatus.ringing,
//       phoneNumber: phoneNumber,
//       isIncoming: true,
//     );

//     _updateCallState(callState);
//     print('Incoming call from: $phoneNumber');
//   }

//   void _handleCallEnded() {
//     final callState = CallState(
//       status: CallStatus.ended,
//       timestamp: DateTime.now(),
//     );

//     _updateCallState(callState);
//     print('Call ended');
//   }

//   void _handleMissedCall(String? phoneNumber) {
//     final callState = CallState(
//       status: CallStatus.ended,
//       phoneNumber: phoneNumber,
//       isIncoming: true,
//     );

//     _updateCallState(callState);
//     print('Missed call from: $phoneNumber');
//   }

//   void _updateCallState(CallState newState) {
//     currentCallState = newState;
//     _callStateController.add(newState);
//   }

//   // For demo purposes - simulate incoming call
//   void simulateIncomingCall(String phoneNumber) {
//     final callState = CallState(
//       status: CallStatus.ringing,
//       phoneNumber: phoneNumber,
//       isIncoming: true,
//     );

//     _updateCallState(callState);
//     print('Simulated incoming call from: $phoneNumber');
//   }

//   void simulateCallAnswered() {
//     if (currentCallState?.status == CallStatus.ringing) {
//       final callState = CallState(
//         status: CallStatus.answered,
//         phoneNumber: currentCallState?.phoneNumber,
//         isIncoming: true,
//       );

//       _updateCallState(callState);
//       print('Call answered');
//     }
//   }

//   void simulateCallEnded() {
//     final callState = CallState(
//       status: CallStatus.ended,
//       phoneNumber: currentCallState?.phoneNumber,
//       isIncoming: true,
//     );

//     _updateCallState(callState);
//     print('Call ended (simulated)');
//   }

//   void dispose() {
//     _callStateController.close();
//   }
// }

import 'dart:async';
import 'package:flutter/services.dart';
import '../models/app_call_state.dart';
import 'hybrid_audio_service.dart';

class CallDetector {
  static final CallDetector _instance = CallDetector._internal();
  factory CallDetector() => _instance;
  CallDetector._internal();

  StreamController<AppCallState?> _callStateController =
      StreamController<AppCallState?>.broadcast();

  Stream<AppCallState?> get callStateStream => _callStateController.stream;
  AppCallState? currentCallState;
  Timer? _simulationTimer;
  String? _lastKnownNumber;
  String? _lastKnownCallerName;
  String? _lastNativeState;
  DateTime? _lastNativeStateAt;

  void _ensureController() {
    if (_callStateController.isClosed) {
      _callStateController = StreamController<AppCallState?>.broadcast();
    }
  }

  Future<void> initialize() async {
    try {
      // Listen via MethodChannel for Android native detection
      const MethodChannel('bluetooth_call_music/channel')
          .setMethodCallHandler(_handleMethodCall);

      _log('CallDetector initialized (Native Android detection)');
    } catch (e) {
      _log('Error initializing CallDetector: $e');
    }
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (call.method == 'onCallStateChanged') {
      final data = call.arguments as Map<dynamic, dynamic>;
      final state = data['state'] as String?;
      final numberRaw = data['number'] as String?;
      final callerNameRaw = data['callerName'] as String?;

      if (numberRaw != null && numberRaw.trim().isNotEmpty) {
        _lastKnownNumber = numberRaw.trim();
      }
      if (callerNameRaw != null && callerNameRaw.trim().isNotEmpty) {
        _lastKnownCallerName = callerNameRaw.trim();
      }

      final number = (numberRaw != null && numberRaw.trim().isNotEmpty)
          ? numberRaw.trim()
          : _lastKnownNumber;
      final callerName =
          (callerNameRaw != null && callerNameRaw.trim().isNotEmpty)
              ? callerNameRaw.trim()
              : _lastKnownCallerName;

      // Some ROMs emit duplicate telephony states in quick succession.
      // Dropping immediate duplicates prevents repeated focus/routing churn.
      if (_isDuplicateNativeState(state, number, callerName)) {
        return;
      }

      AppCallState callState;

      switch (state) {
        case 'RINGING':
          unawaited(HybridAudioService().handleIncomingCall());
          callState = AppCallState(
            status: AppCallStatus.ringing,
            phoneNumber: number,
            callerName: callerName,
            isIncoming: true,
          );
          _log('Native: Incoming call from: ${callerName ?? number}');
          break;

        case 'OFFHOOK':
          unawaited(HybridAudioService().handleIncomingCall());
          callState = AppCallState(
            status: AppCallStatus.answered,
            phoneNumber: number,
            callerName: callerName,
            isIncoming: true,
          );
          _log('Native: Call answered: ${callerName ?? number}');
          break;

        case 'IDLE':
          unawaited(HybridAudioService().handleCallEnded());
          callState = AppCallState(
            status: AppCallStatus.ended,
            phoneNumber: number,
            callerName: callerName,
            isIncoming: true,
            endReason: AppCallEndReason.none,
          );
          _log('Native: Call ended: ${callerName ?? number}');
          _lastKnownNumber = null;
          _lastKnownCallerName = null;
          break;

        case 'OUTGOING':
          unawaited(HybridAudioService().handleIncomingCall());
          callState = AppCallState(
            status: AppCallStatus.outgoing,
            phoneNumber: number,
            callerName: callerName,
            isIncoming: false,
          );
          _log('Native: Outgoing call to: ${callerName ?? number}');
          break;

        default:
          callState = AppCallState(
            status: AppCallStatus.idle,
            phoneNumber: number,
            callerName: callerName,
          );
      }

      _updateCallState(callState);
      return;
    }

    if (call.method == 'onCallAudioStateChanged') {
      HybridAudioService().handleNativeCallAudioState(call.arguments);
    }
  }

  void _updateCallState(AppCallState newState) {
    _ensureController();
    currentCallState = newState;
    _callStateController.add(newState);
  }

  // For demo purposes - simulate incoming call
  void simulateIncomingCall(String phoneNumber) {
    _cancelSimulationTimer();
    final callState = AppCallState(
      status: AppCallStatus.ringing,
      phoneNumber: phoneNumber,
      isIncoming: true,
    );

    _updateCallState(callState);
    _log('Simulated incoming call from: $phoneNumber');
  }

  void simulateCallAnswered() {
    _cancelSimulationTimer();
    if (currentCallState?.status == AppCallStatus.ringing) {
      final callState = AppCallState(
        status: AppCallStatus.answered,
        phoneNumber: currentCallState?.phoneNumber,
        isIncoming: true,
      );

      _updateCallState(callState);
      _log('Call answered');
    }
  }

  void simulateCallEnded() {
    _cancelSimulationTimer();
    final callState = AppCallState(
      status: AppCallStatus.ended,
      phoneNumber: currentCallState?.phoneNumber,
      isIncoming: true,
      endReason: AppCallEndReason.none,
    );

    _updateCallState(callState);
    _log('Call ended (simulated)');
  }

  void simulateCallDeclined() {
    _cancelSimulationTimer();
    final callState = AppCallState(
      status: AppCallStatus.ended,
      phoneNumber: currentCallState?.phoneNumber,
      isIncoming: true,
      endReason: AppCallEndReason.declined,
    );
    _updateCallState(callState);
    _log('Incoming call declined (simulated)');
  }

  void simulateOutgoingCall(String phoneNumber) {
    _cancelSimulationTimer();
    final callState = AppCallState(
      status: AppCallStatus.outgoing,
      phoneNumber: phoneNumber,
      isIncoming: false,
    );

    _updateCallState(callState);
    _log('Outgoing call started (simulated): $phoneNumber');
  }

  void simulateOutgoingConnected(
      {Duration connectDelay = const Duration(seconds: 3)}) {
    _cancelSimulationTimer();
    _simulationTimer = Timer(connectDelay, () {
      if (currentCallState?.status != AppCallStatus.outgoing) {
        return;
      }

      final callState = AppCallState(
        status: AppCallStatus.answered,
        phoneNumber: currentCallState?.phoneNumber,
        isIncoming: false,
      );
      _updateCallState(callState);
      _log('Outgoing call connected (simulated)');
    });
  }

  void simulateOutgoingBusy(
      {Duration resultDelay = const Duration(seconds: 4)}) {
    _completeOutgoingWithReason(
      AppCallEndReason.busy,
      'Outgoing result: busy line',
      resultDelay,
    );
  }

  void simulateOutgoingNoBalance(
      {Duration resultDelay = const Duration(seconds: 4)}) {
    _completeOutgoingWithReason(
      AppCallEndReason.noBalance,
      'Outgoing result: no balance',
      resultDelay,
    );
  }

  void simulateOutgoingUnavailableNumber(
      {Duration resultDelay = const Duration(seconds: 4)}) {
    _completeOutgoingWithReason(
      AppCallEndReason.unavailableNumber,
      'Outgoing result: number unavailable',
      resultDelay,
    );
  }

  void _completeOutgoingWithReason(
    AppCallEndReason reason,
    String logMessage,
    Duration delay,
  ) {
    _cancelSimulationTimer();
    _simulationTimer = Timer(delay, () {
      if (currentCallState?.status != AppCallStatus.outgoing) {
        return;
      }

      final callState = AppCallState(
        status: AppCallStatus.ended,
        phoneNumber: currentCallState?.phoneNumber,
        isIncoming: false,
        endReason: reason,
      );
      _updateCallState(callState);
      _log(logMessage);
    });
  }

  void _cancelSimulationTimer() {
    _simulationTimer?.cancel();
    _simulationTimer = null;
  }

  bool _isDuplicateNativeState(
    String? state,
    String? number,
    String? callerName,
  ) {
    final normalizedState = (state ?? '').trim();
    if (normalizedState.isEmpty) {
      return false;
    }

    final now = DateTime.now();
    final sameState = _lastNativeState == normalizedState;
    final sameNumber = (_lastKnownNumber ?? '') == (number ?? '');
    final sameCaller = (_lastKnownCallerName ?? '') == (callerName ?? '');
    final rapidRepeat = _lastNativeStateAt != null &&
        now.difference(_lastNativeStateAt!) < const Duration(milliseconds: 850);

    _lastNativeState = normalizedState;
    _lastNativeStateAt = now;

    return sameState && sameNumber && sameCaller && rapidRepeat;
  }

  void dispose() {
    // Singleton service: keep stream alive for full app lifecycle.
    _cancelSimulationTimer();
  }

  void _log(String message) {
    print('HybridAudioService: $message');
  }
}
