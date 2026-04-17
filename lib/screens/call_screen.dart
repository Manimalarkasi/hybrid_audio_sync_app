import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:provider/provider.dart';

import '../models/app_call_state.dart';
import '../services/audio_player_service.dart';
import '../services/bluetooth_manager.dart';
import '../services/call_detector.dart';
import '../services/hybrid_audio_service.dart';
import '../services/permission_service.dart';

class CallScreen extends StatefulWidget {
  const CallScreen({super.key});

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  // static const bool _strictSplitAudioMode = true;
  static const bool _strictSplitAudioMode = false;
  late final CallDetector _callDetector;
  late final HybridAudioService _audioService;
  late final AudioPlayerService _audioPlayerService;
  late final BluetoothManager _bluetoothManager;
  final TextEditingController _phoneNumberController = TextEditingController();

  List<Contact> _contacts = [];
  bool _isLoadingContacts = false;
  bool _hasContactsPermission = false;
  String _selectedRoute = 'PHONE';
  bool _isMuted = false;
  bool _isCallUiSyncActive = false;
  bool _isBluetoothMediaConnected = false;
  String? _bluetoothMediaDeviceName;
  DateTime? _lastBluetoothProbeAt;
  DateTime? _lastNativeUiSyncAt;
  bool _isSyncingInCallUi = false;
  Timer? _callUiSyncTimer;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  PlayerState _playerState = PlayerState.stopped;
  bool _isLaunchingDialer = false;

  @override
  void initState() {
    super.initState();
    _callDetector = CallDetector();
    _audioService = HybridAudioService();
    _bluetoothManager = BluetoothManager();
    _audioPlayerService =
        Provider.of<AudioPlayerService>(context, listen: false);
    _playerState = _audioPlayerService.playerState;
    _playerStateSubscription =
        _audioPlayerService.playerStateStream.listen((state) {
      if (!mounted) return;
      if (_playerState == state) return;
      setState(() {
        _playerState = state;
      });
    });
    _bluetoothManager.addListener(_onBluetoothManagerChanged);
    unawaited(_audioService.prepareForCallScreen());
    unawaited(_syncBluetoothStatusFromManager());
    _checkContactsPermission();
  }

  void _onBluetoothManagerChanged() {
    if (!mounted) return;
    _applyBluetoothStatusFromManager();
  }

  void _applyBluetoothStatusFromManager() {
    final managerName = _bluetoothManager.connectedDevice?.name.trim();
    final managerConnected = managerName != null &&
        managerName.isNotEmpty &&
        _bluetoothManager.isConnected;
    final nextName = managerConnected ? managerName : null;

    if (_isBluetoothMediaConnected == managerConnected &&
        _bluetoothMediaDeviceName == nextName) {
      return;
    }

    setState(() {
      _isBluetoothMediaConnected = managerConnected;
      _bluetoothMediaDeviceName = nextName;
    });
  }

  Future<void> _syncBluetoothStatusFromManager({bool force = false}) async {
    try {
      await _bluetoothManager.detectConnectedAudioDeviceName(force: force);
      if (!mounted) return;
      _applyBluetoothStatusFromManager();
    } catch (_) {}
  }

  Future<void> _checkContactsPermission() async {
    final hasPermission = await PermissionService.checkContactsPermission();
    if (mounted) {
      setState(() {
        _hasContactsPermission = hasPermission;
      });
      if (hasPermission) {
        _loadContacts();
      }
    }
  }

  Future<void> _requestContactsPermission() async {
    final granted = await PermissionService.requestContactsPermission();
    if (mounted) {
      setState(() {
        _hasContactsPermission = granted;
      });
      if (granted) {
        _loadContacts();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Contacts permission denied')),
        );
      }
    }
  }

  Future<void> _loadContacts() async {
    setState(() {
      _isLoadingContacts = true;
    });

    try {
      final contacts = await FlutterContacts.getContacts(
        withProperties: true,
        withPhoto: false,
      );

      final contactsWithPhones =
          contacts.where((c) => c.phones.isNotEmpty).toList();

      if (mounted) {
        setState(() {
          _contacts = contactsWithPhones;
          _isLoadingContacts = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoadingContacts = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error loading contacts: $e')),
        );
      }
    }
  }

  Future<void> _syncInCallUiFromNative({bool force = false}) async {
    if (_isSyncingInCallUi) return;

    final now = DateTime.now();
    if (!force &&
        _lastNativeUiSyncAt != null &&
        now.difference(_lastNativeUiSyncAt!) <
            const Duration(milliseconds: 220)) {
      return;
    }

    _isSyncingInCallUi = true;
    _lastNativeUiSyncAt = now;
    try {
      final audioStateFuture = _audioService.getCallAudioState();
      final audioState = await audioStateFuture;

      String? btDevice = _bluetoothMediaDeviceName;
      final shouldProbeBluetooth = _lastBluetoothProbeAt == null ||
          now.difference(_lastBluetoothProbeAt!) >= const Duration(seconds: 4);
      if (shouldProbeBluetooth) {
        _lastBluetoothProbeAt = now;

        await _bluetoothManager.detectConnectedAudioDeviceName();
        btDevice = _bluetoothManager.connectedDevice?.name;

        // Only hit the native bluetooth lookup when manager has no result.
        btDevice ??= await _audioService.getConnectedBluetoothMediaDevice();
      }

      if (!mounted) return;

      final routeRaw =
          (audioState['route']?.toString().toUpperCase() ?? 'PHONE');
      final normalizedRoute = (routeRaw == 'PHONE' ||
              routeRaw == 'SPEAKER' ||
              routeRaw == 'BLUETOOTH')
          ? routeRaw
          : 'PHONE';

      final btName = btDevice?.trim();
      final btConnected = btName != null && btName.isNotEmpty;

      final nextMuted = audioState['isMuted'] == true;
      final nextDeviceName = btConnected ? btName : null;
      if (_selectedRoute == normalizedRoute &&
          _isMuted == nextMuted &&
          _isBluetoothMediaConnected == btConnected &&
          _bluetoothMediaDeviceName == nextDeviceName) {
        return;
      }

      setState(() {
        _selectedRoute = normalizedRoute;
        _isMuted = nextMuted;
        _isBluetoothMediaConnected = btConnected;
        _bluetoothMediaDeviceName = nextDeviceName;
      });
    } catch (_) {
    } finally {
      _isSyncingInCallUi = false;
    }
  }

  void _startInCallUiSync() {
    if (_isCallUiSyncActive) return;
    _isCallUiSyncActive = true;
    _syncInCallUiFromNative(force: true);
    _callUiSyncTimer?.cancel();
    _callUiSyncTimer = Timer.periodic(
      const Duration(milliseconds: 380),
      (_) => unawaited(_syncInCallUiFromNative()),
    );
  }

  void _stopInCallUiSync() {
    _callUiSyncTimer?.cancel();
    _callUiSyncTimer = null;
    _isCallUiSyncActive = false;
  }

  Future<void> _setCallRoute(String route) async {
    final previousRoute = _selectedRoute;
    setState(() {
      _selectedRoute = route;
    });

    bool ok;
    switch (route) {
      case 'BLUETOOTH':
        ok = await _audioService.routeCallToBluetooth();
        break;
      case 'SPEAKER':
        ok = await _audioService.routeCallToSpeaker();
        break;
      default:
        ok = await _audioService.routeCallToPhone();
        route = 'PHONE';
        break;
    }

    if (!mounted) return;
    if (!ok) {
      setState(() {
        _selectedRoute = previousRoute;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to switch call route to $route')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Call route switched to $route')),
      );
    }
    await _syncInCallUiFromNative(force: true);
    unawaited(
      Future<void>.delayed(
        const Duration(milliseconds: 180),
        () => _syncInCallUiFromNative(force: true),
      ),
    );
  }

  Future<void> _launchRealCall(String rawNumber, {String? displayName}) async {
    final number = rawNumber.trim();
    if (number.isEmpty || _isLaunchingDialer) {
      return;
    }

    setState(() {
      _isLaunchingDialer = true;
    });

    try {
      // Run pre-call preparation with a short timeout so route setup is
      // deterministic without making dialer launch feel blocked.
      await _prepareOutgoingCallBestEffort();
      final opened = await _audioService.launchPhoneCall(
        number,
        preferDialer: false,
      );
      if (!mounted) return;

      if (!opened) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open dialer on this device')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLaunchingDialer = false;
        });
      }
    }
  }

  Future<void> _prepareOutgoingCallBestEffort() async {
    try {
      await _audioService
          .prepareForOutgoingPhoneCall()
          .timeout(const Duration(milliseconds: 650));
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AppCallState?>(
      stream: _callDetector.callStateStream,
      builder: (context, snapshot) {
        final callState = snapshot.data;
        final isCallActive = callState?.isActive == true ||
            callState?.status == AppCallStatus.outgoing;

        if (callState?.isAnswered == true) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _startInCallUiSync();
            }
          });
        } else {
          _stopInCallUiSync();
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                color: _getCardColor(callState?.status ?? AppCallStatus.idle),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Icon(
                        _getCallIcon(callState?.status ?? AppCallStatus.idle),
                        size: 80,
                        color: Colors.white,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        _getCallTitle(callState),
                        style: const TextStyle(
                          fontSize: 22,
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (callState?.isEnded == true)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            callState!.endReasonLabel,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                      if (isCallActive)
                        const Padding(
                          padding: EdgeInsets.only(top: 12),
                          child: Text(
                            'Music continues at media volume',
                            style: TextStyle(
                              color: Colors.white70,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              _buildDebugPanel(),
              const SizedBox(height: 24),
              isCallActive
                  ? _buildActiveCallControls(callState!)
                  : _buildIdleCallControls(),
              const SizedBox(height: 24),
              if (!isCallActive) _buildContactsSection(),
            ],
          ),
        );
      },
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
      case AppCallStatus.ended:
        return Colors.red.shade400;
      default:
        return Colors.grey;
    }
  }

  IconData _getCallIcon(AppCallStatus status) {
    switch (status) {
      case AppCallStatus.ringing:
        return Icons.call_received;
      case AppCallStatus.answered:
        return Icons.call;
      case AppCallStatus.outgoing:
        return Icons.call_made;
      case AppCallStatus.ended:
        return Icons.call_end;
      default:
        return Icons.phone_disabled;
    }
  }

  String _getCallTitle(AppCallState? callState) {
    final status = callState?.status ?? AppCallStatus.idle;
    switch (status) {
      case AppCallStatus.ringing:
        return 'Incoming Call';
      case AppCallStatus.answered:
        return 'Call in Progress';
      case AppCallStatus.outgoing:
        return 'Dialing...';
      case AppCallStatus.ended:
        return 'Call Ended';
      default:
        return 'No Active Call';
    }
  }

  Widget _buildActiveCallControls(AppCallState callState) {
    if (callState.isRinging) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            Text(
              'Incoming call detected.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              icon: const Icon(Icons.call),
              label: const Text('Answer Call'),
              onPressed: () async {
                try {
                  await HybridAudioService.platform.invokeMethod('answerCall');
                } catch (_) {}
              },
            ),
          ],
        ),
      );
    }

    if (callState.status == AppCallStatus.outgoing) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Text(
          'Outgoing call in progress. Continue call handling in the real phone app.',
          textAlign: TextAlign.center,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Column(
            children: [
              ListTile(
                leading: Icon(
                  _isBluetoothMediaConnected
                      ? Icons.bluetooth_connected
                      : Icons.bluetooth_disabled,
                  color: _isBluetoothMediaConnected && !_strictSplitAudioMode
                      ? Colors.blue
                      : Colors.grey,
                ),
                title: Text(
                  _isBluetoothMediaConnected
                      ? (_bluetoothMediaDeviceName ?? 'Bluetooth connected')
                      : 'Bluetooth media disconnected',
                ),
                subtitle: _strictSplitAudioMode
                    ? const Text('Split mode active: call is locked to Phone')
                    : const Text('Tap to route call to Bluetooth'),
                trailing: _selectedRoute == 'BLUETOOTH'
                    ? const Icon(Icons.check, color: Colors.blue)
                    : null,
                onTap: !_strictSplitAudioMode && _isBluetoothMediaConnected
                    ? () => _setCallRoute('BLUETOOTH')
                    : !_strictSplitAudioMode
                        ? () async {
                            await _syncBluetoothStatusFromManager(force: true);
                            if (!mounted) return;
                            if (_isBluetoothMediaConnected) {
                              await _setCallRoute('BLUETOOTH');
                            }
                          }
                        : null,
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.volume_up),
                title: const Text('Speaker'),
                subtitle: _strictSplitAudioMode
                    ? const Text('Split mode active: call is locked to Phone')
                    : const Text('Tap to route call to Speaker'),
                trailing: _selectedRoute == 'SPEAKER'
                    ? const Icon(Icons.check, color: Colors.blue)
                    : null,
                onTap: _strictSplitAudioMode
                    ? null
                    : () => _setCallRoute('SPEAKER'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.phone),
                title: const Text('Phone'),
                trailing: _selectedRoute == 'PHONE'
                    ? const Icon(Icons.check, color: Colors.blue)
                    : null,
                onTap: () => _setCallRoute('PHONE'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.center,
          children: [
            ElevatedButton.icon(
              onPressed: () async {
                final muteState = !_isMuted;
                final ok = await _audioService.muteCall(muteState);
                if (ok && mounted) {
                  setState(() {
                    _isMuted = muteState;
                  });
                  unawaited(_syncInCallUiFromNative(force: true));
                  unawaited(
                    Future<void>.delayed(
                      const Duration(milliseconds: 160),
                      () => _syncInCallUiFromNative(force: true),
                    ),
                  );
                }
              },
              icon: Icon(_isMuted ? Icons.mic_off : Icons.mic),
              label: Text(_isMuted ? 'Unmute' : 'Mute'),
            ),
            ElevatedButton.icon(
              onPressed: () async {
                final ended = await _audioService.endCall();
                if (!ended && mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Use the real phone app to end this call.'),
                    ),
                  );
                }
                unawaited(_syncInCallUiFromNative(force: true));
                unawaited(
                  Future<void>.delayed(
                    const Duration(milliseconds: 220),
                    () => _syncInCallUiFromNative(force: true),
                  ),
                );
              },
              icon: const Icon(Icons.call_end),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              label: const Text('End Call'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildIdleCallControls() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _phoneNumberController,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(
            labelText: 'Phone number',
            hintText: 'Enter number to call',
            prefixIcon: Icon(Icons.phone),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                icon: const Icon(Icons.call),
                label: const Text('Call (Real Phone)'),
                onPressed: _isLaunchingDialer
                    ? null
                    : () async {
                        final number = _phoneNumberController.text.trim();
                        if (number.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                                content: Text('Enter a phone number first')),
                          );
                          return;
                        }

                        unawaited(_launchRealCall(number));
                      },
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          'Incoming call testing should be done from the real phone app/network.',
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildDebugPanel() {
    final routeLabel = _selectedRoute;
    final managerName = _bluetoothManager.connectedDevice?.name.trim();
    final managerConnected = managerName != null &&
        managerName.isNotEmpty &&
        _bluetoothManager.isConnected;
    final bluetoothLabel = managerConnected
        ? managerName
        : (_isBluetoothMediaConnected
            ? (_bluetoothMediaDeviceName ?? 'Connected')
            : 'Disconnected');

    return Card(
      elevation: 1,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Debug Panel',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            _buildDebugRow('Call route', routeLabel),
            _buildDebugRow('Bluetooth media', bluetoothLabel),
            _buildDebugRow('Player state', _playerStateLabel(_playerState)),
          ],
        ),
      ),
    );
  }

  Widget _buildDebugRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: Text(
              '$label:',
              style: const TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  String _playerStateLabel(PlayerState state) {
    switch (state) {
      case PlayerState.playing:
        return 'playing';
      case PlayerState.paused:
        return 'paused';
      case PlayerState.stopped:
        return 'stopped';
      case PlayerState.completed:
        return 'completed';
      case PlayerState.disposed:
        return 'disposed';
    }
  }

  Widget _buildContactsSection() {
    return Card(
      child: SizedBox(
        height: 360,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Contacts',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (!_hasContactsPermission)
                    ElevatedButton.icon(
                      icon: const Icon(Icons.contacts, size: 18),
                      label: const Text('Allow Access'),
                      onPressed: _requestContactsPermission,
                    )
                  else if (_contacts.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.refresh),
                      onPressed: _loadContacts,
                      tooltip: 'Refresh contacts',
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _buildContactsList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContactsList() {
    if (!_hasContactsPermission) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.contacts_outlined, size: 64, color: Colors.grey),
            SizedBox(height: 16),
            Text(
              'Contacts permission required',
              style: TextStyle(fontSize: 16, color: Colors.grey),
            ),
            SizedBox(height: 8),
            Text(
              'Tap "Allow Access" to view contacts',
              style: TextStyle(fontSize: 14, color: Colors.grey),
            ),
          ],
        ),
      );
    }

    if (_isLoadingContacts) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    }

    if (_contacts.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.person_off_outlined, size: 64, color: Colors.grey),
            const SizedBox(height: 16),
            const Text(
              'No contacts found',
              style: TextStyle(fontSize: 16, color: Colors.grey),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Refresh'),
              onPressed: _loadContacts,
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      itemCount: _contacts.length,
      itemBuilder: (context, index) {
        final contact = _contacts[index];
        final phoneNumber = contact.phones.isNotEmpty
            ? contact.phones.first.number
            : 'No number';

        return ListTile(
          leading: CircleAvatar(
            child: Text(
              contact.displayName.isNotEmpty
                  ? contact.displayName[0].toUpperCase()
                  : '?',
            ),
          ),
          title: Text(contact.displayName),
          subtitle: Text(phoneNumber),
          trailing: IconButton(
            icon: const Icon(Icons.phone, color: Colors.green),
            onPressed: () async {
              if (contact.phones.isNotEmpty) {
                _phoneNumberController.text = phoneNumber;
                unawaited(
                  _launchRealCall(
                    phoneNumber,
                    displayName: contact.displayName,
                  ),
                );
              }
            },
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _playerStateSubscription?.cancel();
    _bluetoothManager.removeListener(_onBluetoothManagerChanged);
    _stopInCallUiSync();
    _phoneNumberController.dispose();
    super.dispose();
  }
}
