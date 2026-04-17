import 'package:flutter/material.dart';
import 'dart:async';
import '../models/app_call_state.dart';
import '../services/hybrid_audio_service.dart';

class CallOverlay extends StatefulWidget {
  final AppCallState callState;
  final VoidCallback onAnswer;
  final VoidCallback onDecline;
  final VoidCallback onEnd;

  const CallOverlay({
    super.key,
    required this.callState,
    required this.onAnswer,
    required this.onDecline,
    required this.onEnd,
  });

  @override
  State<CallOverlay> createState() => _CallOverlayState();
}

class _CallOverlayState extends State<CallOverlay> {
  late HybridAudioService _audioService;
  StreamSubscription<Map<String, dynamic>>? _callAudioStateSubscription;
  String _selectedRoute = 'PHONE';
  bool _isMuted = false;
  bool _isSpeakerOn = false;
  bool _isCallControlReady = false;
  bool _hasAttemptedDialerRoleRequest = false;
  Timer? _realtimeSyncTimer;
  bool _isSyncingFromNative = false;
  bool _isAdjustingMusicSlider = false;
  bool _isAdjustingCallSlider = false;
  double _musicVolumeSlider = 0.8;
  double _callVolumeSlider = 1.0;
  bool _isBluetoothMediaConnected = false;
  String? _bluetoothMediaDeviceName;
  DateTime? _lastBluetoothProbeAt;

  @override
  void initState() {
    super.initState();
    _audioService = HybridAudioService();
    _callAudioStateSubscription =
        _audioService.callAudioStateStream.listen((audioState) {
      if (!mounted || !widget.callState.isAnswered) return;
      _applyNativeCallAudioState(audioState);
    });
    _loadCurrentVolumes();
    if (widget.callState.isAnswered) {
      _audioService.routeCallToPhone();
      _startRealtimeSync();
      _prepareNativeCallControl();
    }
  }

  @override
  void didUpdateWidget(covariant CallOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.callState.isAnswered && widget.callState.isAnswered) {
      _loadCurrentVolumes();
      _audioService.routeCallToPhone();
      _startRealtimeSync();
      _prepareNativeCallControl();
    }
    if (oldWidget.callState.isAnswered && !widget.callState.isAnswered) {
      _stopRealtimeSync();
      if (_isCallControlReady) {
        setState(() {
          _isCallControlReady = false;
        });
      }
    }
  }

  Future<void> _refreshCallControlStatus() async {
    final status = await _audioService.getCallControlStatus();
    if (!mounted) return;

    final ready = status['isDefaultDialer'] == true &&
        status['isInCallServiceConnected'] == true;

    if (_isCallControlReady != ready) {
      setState(() {
        _isCallControlReady = ready;
      });
    }
  }

  Future<void> _prepareNativeCallControl() async {
    await _refreshCallControlStatus();

    if (_isCallControlReady || _hasAttemptedDialerRoleRequest) {
      return;
    }

    _hasAttemptedDialerRoleRequest = true;
    await _audioService.requestDefaultDialerRole();
    await Future.delayed(const Duration(milliseconds: 300));
    await _refreshCallControlStatus();
  }

  void _startRealtimeSync() {
    _realtimeSyncTimer?.cancel();
    _syncFromNative();
    _realtimeSyncTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _syncFromNative(),
    );
  }

  void _stopRealtimeSync() {
    _realtimeSyncTimer?.cancel();
    _realtimeSyncTimer = null;
  }

  Future<void> _syncFromNative() async {
    if (!mounted || !widget.callState.isAnswered || _isSyncingFromNative) {
      return;
    }

    _isSyncingFromNative = true;
    try {
      final audioStateFuture = _audioService.getCallAudioState();
      final musicVolumeFuture = _audioService.getMusicVolume();
      final callVolumeFuture = _audioService.getCallVolume();

      final audioState = await audioStateFuture;
      final musicPercent = await musicVolumeFuture;
      final callPercent = await callVolumeFuture;

      String? bluetoothDeviceName = _bluetoothMediaDeviceName;
      final now = DateTime.now();
      final shouldProbeBluetooth = _lastBluetoothProbeAt == null ||
          now.difference(_lastBluetoothProbeAt!) >= const Duration(seconds: 2);
      if (shouldProbeBluetooth) {
        _lastBluetoothProbeAt = now;
        bluetoothDeviceName =
            await _audioService.getConnectedBluetoothMediaDevice();
      }

      if (!mounted) return;

      _applyNativeCallAudioState(audioState);
      _applyNativeVolumes(musicPercent, callPercent);
      _applyBluetoothMediaState(bluetoothDeviceName);
    } finally {
      _isSyncingFromNative = false;
    }
  }

  void _applyBluetoothMediaState(String? deviceName) {
    final normalized = deviceName?.trim();
    final connected = normalized != null && normalized.isNotEmpty;
    if (_isBluetoothMediaConnected != connected ||
        _bluetoothMediaDeviceName != normalized) {
      setState(() {
        _isBluetoothMediaConnected = connected;
        _bluetoothMediaDeviceName = connected ? normalized : null;
      });
    }
  }

  void _applyNativeCallAudioState(Map<String, dynamic> audioState) {
    final routeRaw = (audioState['route']?.toString().toUpperCase() ?? 'PHONE');
    final normalizedRoute = (routeRaw == 'PHONE' ||
            routeRaw == 'BLUETOOTH' ||
            routeRaw == 'SPEAKER')
        ? routeRaw
        : 'PHONE';
    final isMuted = audioState['isMuted'] == true;
    final isSpeakerOn =
        audioState['isSpeakerOn'] == true || normalizedRoute == 'SPEAKER';

    if (_selectedRoute != normalizedRoute ||
        _isMuted != isMuted ||
        _isSpeakerOn != isSpeakerOn) {
      setState(() {
        _selectedRoute = normalizedRoute;
        _isMuted = isMuted;
        _isSpeakerOn = isSpeakerOn;
      });
    }
  }

  Future<void> _loadCurrentVolumes() async {
    final musicPercent = await _audioService.getMusicVolume();
    final callPercent = await _audioService.getCallVolume();

    if (!mounted) return;

    setState(() {
      _musicVolumeSlider = (musicPercent / 100).clamp(0.0, 1.0);
      _callVolumeSlider = (callPercent / 100).clamp(0.0, 1.0);
    });
  }

  void _applyNativeVolumes(int musicPercent, int callPercent) {
    final musicSlider = (musicPercent / 100).clamp(0.0, 1.0);
    final callSlider = (callPercent / 100).clamp(0.0, 1.0);

    final shouldUpdateMusic = !_isAdjustingMusicSlider &&
        (_musicVolumeSlider - musicSlider).abs() >= 0.01;
    final shouldUpdateCall = !_isAdjustingCallSlider &&
        (_callVolumeSlider - callSlider).abs() >= 0.01;

    if (!shouldUpdateMusic && !shouldUpdateCall) {
      return;
    }

    setState(() {
      if (shouldUpdateMusic) {
        _musicVolumeSlider = musicSlider;
      }
      if (shouldUpdateCall) {
        _callVolumeSlider = callSlider;
      }
    });
  }

  Future<void> _setCallRoute(String route) async {
    await _prepareNativeCallControl();

    bool success;
    switch (route) {
      case 'BLUETOOTH':
        success = await _audioService.routeCallToBluetooth();
        break;
      case 'SPEAKER':
        success = await _audioService.routeCallToSpeaker();
        break;
      default:
        success = await _audioService.routeCallToPhone();
        route = 'PHONE';
        break;
    }

    if (!mounted) return;

    if (success) {
      setState(() {
        _selectedRoute = route;
        _isSpeakerOn = route == 'SPEAKER';
      });
    }

    await Future.delayed(const Duration(milliseconds: 120));
    await _syncFromNative();
    await _refreshCallControlStatus();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.callState.isActive) {
      return const SizedBox.shrink();
    }

    return Positioned(
      top: MediaQuery.of(context).padding.top + 10,
      left: 20,
      right: 20,
      child: AnimatedOpacity(
        opacity: widget.callState.isActive ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 300),
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(15),
          child: Container(
            decoration: BoxDecoration(
              color: _getCardColor(widget.callState.status),
              borderRadius: BorderRadius.circular(15),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.2),
                  blurRadius: 10,
                  spreadRadius: 2,
                ),
              ],
            ),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Call Status
                Row(
                  children: [
                    Icon(
                      _getCallIcon(widget.callState.status),
                      color: Colors.white,
                      size: 30,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _getCallTitle(widget.callState.status),
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                          if (widget.callState.callerLabel.isNotEmpty)
                            const SizedBox(height: 4),
                          if (widget.callState.callerLabel.isNotEmpty)
                            Text(
                              widget.callState.callerLabel,
                              style: const TextStyle(
                                fontSize: 14,
                                color: Colors.white70,
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: _showSystemSettingsSheet,
                      icon: const Icon(Icons.settings, color: Colors.white),
                      tooltip: 'Open phone settings',
                    ),
                  ],
                ),

                // Music Status Info
                if (widget.callState.isAnswered)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Row(
                      children: [
                        const Icon(Icons.music_note,
                            color: Colors.white70, size: 16),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Music continues at user-selected media volume',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.white70,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                if (widget.callState.isAnswered)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      children: [
                        Icon(
                          _isBluetoothMediaConnected
                              ? Icons.bluetooth_connected
                              : Icons.bluetooth_disabled,
                          color: _isBluetoothMediaConnected
                              ? Colors.greenAccent
                              : Colors.redAccent,
                          size: 16,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _isBluetoothMediaConnected
                                ? 'Bluetooth media connected${_bluetoothMediaDeviceName != null ? ': $_bluetoothMediaDeviceName' : ''}'
                                : 'Bluetooth media disconnected',
                            style: TextStyle(
                              fontSize: 12,
                              color: _isBluetoothMediaConnected
                                  ? Colors.greenAccent
                                  : Colors.redAccent,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                if (widget.callState.isAnswered && !_isCallControlReady)
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text(
                      'Set this app as default Phone app to mirror native call buttons.',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ),

                if (widget.callState.isAnswered)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const Text(
                            'Call Audio:',
                            style: TextStyle(color: Colors.white),
                          ),
                          ChoiceChip(
                            label: const Text('Phone'),
                            selected: _selectedRoute == 'PHONE',
                            onSelected: (selected) async {
                              if (!selected) return;
                              await _setCallRoute('PHONE');
                            },
                          ),
                          ChoiceChip(
                            label: const Text('Speaker'),
                            selected: _selectedRoute == 'SPEAKER',
                            onSelected: (selected) async {
                              if (!selected) return;
                              await _setCallRoute('SPEAKER');
                            },
                          ),
                          ChoiceChip(
                            label: const Text('Bluetooth'),
                            selected: _selectedRoute == 'BLUETOOTH',
                            onSelected: (selected) async {
                              if (!selected) return;
                              await _setCallRoute('BLUETOOTH');
                            },
                          ),
                        ],
                      ),
                    ),
                  ),

                if (widget.callState.isAnswered)
                  Container(
                    margin: const EdgeInsets.only(top: 12),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.music_note,
                                color: Colors.white, size: 18),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Bluetooth / Media Volume',
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                            Text(
                              '${(_musicVolumeSlider * 100).toInt()}%',
                              style: const TextStyle(color: Colors.white70),
                            ),
                          ],
                        ),
                        Slider(
                          value: _musicVolumeSlider,
                          onChangeStart: (_) {
                            _isAdjustingMusicSlider = true;
                          },
                          onChanged: (value) {
                            setState(() {
                              _musicVolumeSlider = value;
                            });
                            _audioService.setMusicVolume((value * 100).toInt());
                          },
                          onChangeEnd: (_) {
                            _isAdjustingMusicSlider = false;
                            _syncFromNative();
                          },
                        ),
                        Row(
                          children: [
                            const Icon(Icons.phone,
                                color: Colors.white, size: 18),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Call Volume',
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                            Text(
                              '${(_callVolumeSlider * 100).toInt()}%',
                              style: const TextStyle(color: Colors.white70),
                            ),
                          ],
                        ),
                        Slider(
                          value: _callVolumeSlider,
                          onChangeStart: (_) {
                            _isAdjustingCallSlider = true;
                          },
                          onChanged: (value) {
                            setState(() {
                              _callVolumeSlider = value;
                            });
                            _audioService.setCallVolume((value * 100).toInt());
                          },
                          onChangeEnd: (_) {
                            _isAdjustingCallSlider = false;
                            _syncFromNative();
                          },
                        ),
                      ],
                    ),
                  ),

                // Call Controls
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: _buildCallControls(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Color _getCardColor(AppCallStatus status) {
    switch (status) {
      case AppCallStatus.ringing:
        return Colors.orange;
      case AppCallStatus.answered:
        return Colors.blue;
      case AppCallStatus.outgoing:
        return Colors.green;
      default:
        return Colors.grey;
    }
  }

  IconData _getCallIcon(AppCallStatus status) {
    switch (status) {
      case AppCallStatus.ringing:
        return Icons.ring_volume;
      case AppCallStatus.answered:
        return Icons.phone_in_talk;
      case AppCallStatus.outgoing:
        return Icons.call_made;
      default:
        return Icons.phone;
    }
  }

  String _getCallTitle(AppCallStatus status) {
    switch (status) {
      case AppCallStatus.ringing:
        return 'Incoming Call';
      case AppCallStatus.answered:
        return 'Call in Progress';
      case AppCallStatus.outgoing:
        return 'Outgoing Call';
      default:
        return 'Call';
    }
  }

  List<Widget> _buildCallControls() {
    if (widget.callState.isRinging) {
      return [
        ElevatedButton.icon(
          icon: const Icon(Icons.phone_disabled),
          label: const Text('Decline'),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.red,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          ),
          onPressed: widget.onDecline,
        ),
        ElevatedButton.icon(
          icon: const Icon(Icons.phone),
          label: const Text('Answer'),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          ),
          onPressed: () {
            _audioService.routeCallToPhone();
            widget.onAnswer();
          },
        ),
      ];
    } else if (widget.callState.isAnswered) {
      return [
        SizedBox(
          width: 130,
          child: ElevatedButton.icon(
            icon: Icon(_isMuted ? Icons.mic_off : Icons.mic),
            label: Text(_isMuted ? 'Unmute' : 'Mute'),
            style: ElevatedButton.styleFrom(
              backgroundColor:
                  _isMuted ? Colors.red.shade700 : Colors.grey.shade800,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              final newMuteState = !_isMuted;
              final success = await _audioService.muteCall(newMuteState);
              if (success && mounted) {
                setState(() {
                  _isMuted = newMuteState;
                });
              }
            },
          ),
        ),
        SizedBox(
          width: 130,
          child: ElevatedButton.icon(
            icon: Icon(
                _selectedRoute == 'SPEAKER' ? Icons.volume_up : Icons.speaker),
            label: const Text(
              'Speaker',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: _selectedRoute == 'SPEAKER'
                  ? Colors.blue.shade700
                  : Colors.grey.shade800,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              await _setCallRoute('SPEAKER');
            },
          ),
        ),
        SizedBox(
          width: 130,
          child: ElevatedButton.icon(
            icon: Icon(
              _selectedRoute == 'BLUETOOTH'
                  ? Icons.bluetooth_connected
                  : Icons.bluetooth,
            ),
            label: const Text(
              'Bluetooth',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: _selectedRoute == 'BLUETOOTH'
                  ? Colors.blue.shade700
                  : Colors.grey.shade800,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              await _setCallRoute('BLUETOOTH');
            },
          ),
        ),
        SizedBox(
          width: 110,
          child: ElevatedButton.icon(
            icon: const Icon(Icons.call_end),
            label: const Text('End'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            ),
            onPressed: () async {
              final ended = await _audioService.endCall();
              if (ended && mounted) {
                await _audioService.handleCallEnded();
                widget.onEnd();
              } else if (mounted) {
                await _syncFromNative();
              }
            },
          ),
        ),
      ];
    }

    return [];
  }

  void _showSystemSettingsSheet() {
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
  void dispose() {
    _callAudioStateSubscription?.cancel();
    _stopRealtimeSync();
    super.dispose();
  }
}
