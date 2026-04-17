// lib/models/app_call_state.dart
class AppCallState {
  final AppCallStatus status;
  final String? phoneNumber;
  final String? callerName;
  final DateTime timestamp;
  final bool isIncoming;
  final AppCallEndReason endReason;

  AppCallState({
    required this.status,
    this.phoneNumber,
    this.callerName,
    DateTime? timestamp,
    this.isIncoming = true,
    this.endReason = AppCallEndReason.none,
  }) : timestamp = timestamp ?? DateTime.now();

  factory AppCallState.fromMap(Map<String, dynamic> map) {
    final statusStr = map['state'] as String?;
    AppCallStatus status;

    switch (statusStr) {
      case 'RINGING':
        status = AppCallStatus.ringing;
        break;
      case 'OFFHOOK':
        status = AppCallStatus.answered;
        break;
      case 'IDLE':
        status = AppCallStatus.ended;
        break;
      case 'OUTGOING':
        status = AppCallStatus.outgoing;
        break;
      default:
        status = AppCallStatus.idle;
    }

    return AppCallState(
      status: status,
      phoneNumber: map['number'] as String?,
      callerName: map['callerName'] as String?,
      isIncoming: statusStr != 'OUTGOING',
      endReason: AppCallEndReason.none,
    );
  }

  bool get isActive =>
      status == AppCallStatus.ringing ||
      status == AppCallStatus.answered ||
      status == AppCallStatus.outgoing;
  bool get isRinging => status == AppCallStatus.ringing;
  bool get isAnswered => status == AppCallStatus.answered;
  bool get isEnded => status == AppCallStatus.ended;

  String get callerLabel {
    if (callerName != null && callerName!.trim().isNotEmpty) {
      return callerName!.trim();
    }
    if (phoneNumber != null && phoneNumber!.trim().isNotEmpty) {
      return phoneNumber!.trim();
    }
    return 'Unknown number';
  }

  String get endReasonLabel {
    switch (endReason) {
      case AppCallEndReason.none:
        return 'Call ended';
      case AppCallEndReason.busy:
        return 'Line busy';
      case AppCallEndReason.noBalance:
        return 'Insufficient balance';
      case AppCallEndReason.unavailableNumber:
        return 'Number unavailable';
      case AppCallEndReason.declined:
        return 'Call declined';
    }
  }
}

enum AppCallStatus {
  idle,
  ringing,
  answered,
  outgoing,
  ended,
}

enum AppCallEndReason {
  none,
  busy,
  noBalance,
  unavailableNumber,
  declined,
}
