import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:provider/provider.dart';
import 'dart:async';
import '../services/audio_player_service.dart';
import '../services/hybrid_audio_service.dart';
import '../services/bluetooth_manager.dart';
import '../models/audio_track.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  // Removed unused _openSpotify and _openYouTube methods
  late AudioPlayerService _audioPlayerService;
  late HybridAudioService _hybridAudioService;
  late BluetoothManager _bluetoothManager;
  StreamSubscription<bool>? _callStateSubscription;
  StreamSubscription<Map<String, dynamic>>? _callAudioStateSubscription;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  bool _isPlaying = false;
  bool _isDuringCall = false;
  double _musicVolume = 0.8;
  double _callVolume = 1.0;
  DateTime? _lastBluetoothConfirmAt;
  bool _lastBluetoothConfirmed = false;
  bool _isHandlingPlayAction = false;
  bool _showCompatibilityBanner = false;
  bool _compatibilityBannerDismissed = false;
  bool _showFocusBlockedBanner = false;
  bool _focusBlockedBannerDismissed = false;
  int _focusDeniedDuringCallStreak = 0;
  DateTime? _lastBtWarningAt;
  final Map<String, GlobalKey> _trackTileKeys = <String, GlobalKey>{};
  Timer? _musicVolumeWriteDebounce;
  Timer? _callVolumeWriteDebounce;

  final List<AudioTrack> _tracks = [
    AudioTrack(
      id: '1',
      title: 'Built-in Track',
      artist: 'Internal Library',
      album: 'Default',
      duration: Duration.zero,
      filePath: 'audio/audio.mp3',
      isAsset: true,
    ),
    AudioTrack(
      id: '2',
      title: 'Built-in Track (Copy)',
      artist: 'Internal Library',
      album: 'Default',
      duration: Duration.zero,
      filePath: 'audio/audio.mp3',
      isAsset: true,
    ),
  ];

  @override
  void initState() {
    super.initState();
    _audioPlayerService =
        Provider.of<AudioPlayerService>(context, listen: false);
    _hybridAudioService = HybridAudioService();
    _bluetoothManager = BluetoothManager();
    unawaited(_hybridAudioService.setPlayerScreenForceActive(true));
    _audioPlayerService.setKeepPlayingDuringCall(true);

    _callStateSubscription =
        _hybridAudioService.callStateStream.listen((isCallActive) {
      if (!mounted) return;
      if (_isDuringCall == isCallActive) return;
      setState(() {
        _isDuringCall = isCallActive;
        if (!isCallActive) {
          _focusDeniedDuringCallStreak = 0;
          _showFocusBlockedBanner = false;
          _focusBlockedBannerDismissed = false;
        }
      });

      unawaited(_hybridAudioService.setPlayerScreenForceActive(true));
      unawaited(_refreshCompatibilityBannerState());
    });

    _playerStateSubscription =
        _audioPlayerService.playerStateStream.listen((state) {
      if (!mounted) return;
      final nextIsPlaying = state == PlayerState.playing;
      if (_isPlaying == nextIsPlaying) return;
      setState(() {
        _isPlaying = nextIsPlaying;
      });
    });

    _callAudioStateSubscription =
        _hybridAudioService.callAudioStateStream.listen((state) {
      if (!mounted) return;
      _updateFocusBlockedBannerFromState(state);
    });

    _loadInitialVolumes();
    unawaited(_refreshCompatibilityBannerState());
  }

  Future<void> _refreshCompatibilityBannerState() async {
    if (!mounted) return;

    try {
      final isRestrictedRom =
          await _hybridAudioService.isLikelySplitRestrictedRom();
      final callActive = _isDuringCall || await _hybridAudioService.isNativeCallActive();
      final hasBtMedia = await _ensureBluetoothMediaConnectedSilently();
      final shouldShow = isRestrictedRom &&
          callActive &&
          _isPlaying &&
          hasBtMedia &&
          !_compatibilityBannerDismissed;

      if (!mounted) return;
      if (_showCompatibilityBanner != shouldShow) {
        setState(() {
          _showCompatibilityBanner = shouldShow;
        });
      }
    } catch (_) {
      if (!mounted) return;
      if (_showCompatibilityBanner) {
        setState(() {
          _showCompatibilityBanner = false;
        });
      }
    }
  }

  void _updateFocusBlockedBannerFromState(Map<String, dynamic> state) {
    final raw = state['mediaFocusDeniedDuringCallStreak'];
    final deniedStreak = raw is int ? raw : int.tryParse('$raw') ?? 0;
    final shouldShow = _isDuringCall &&
        _isPlaying &&
        deniedStreak >= 3 &&
        !_focusBlockedBannerDismissed;

    if (_focusDeniedDuringCallStreak == deniedStreak &&
        _showFocusBlockedBanner == shouldShow) {
      return;
    }

    setState(() {
      _focusDeniedDuringCallStreak = deniedStreak;
      _showFocusBlockedBanner = shouldShow;
    });
  }

  Future<bool> _ensureBluetoothMediaConnectedSilently() async {
    try {
      final managerName = _bluetoothManager.connectedDevice?.name.trim();
      final managerConnected = managerName != null &&
          managerName.isNotEmpty &&
          _bluetoothManager.isConnected;
      if (managerConnected) {
        _lastBluetoothConfirmAt = DateTime.now();
        _lastBluetoothConfirmed = true;
        return true;
      }

      String? nativeDeviceName;
      await Future.wait([
        _bluetoothManager.detectConnectedAudioDeviceName(),
        () async {
          nativeDeviceName =
              await _hybridAudioService.getConnectedBluetoothMediaDevice();
        }(),
      ]);

      final refreshedName = _bluetoothManager.connectedDevice?.name.trim();
      if (refreshedName != null && refreshedName.isNotEmpty) {
        _lastBluetoothConfirmAt = DateTime.now();
        _lastBluetoothConfirmed = true;
        return true;
      }

      final connected = nativeDeviceName != null && nativeDeviceName!.trim().isNotEmpty;
      _lastBluetoothConfirmed = connected;
      if (connected) {
        _lastBluetoothConfirmAt = DateTime.now();
      }
      return connected;
    } catch (_) {
      _lastBluetoothConfirmed = false;
      return false;
    }
  }

  Future<void> _loadInitialVolumes() async {
    try {
      final musicPercent = await _hybridAudioService.getMusicVolume();
      final callPercent = await _hybridAudioService.getCallVolume();
      if (!mounted) return;
      final nextMusic = (musicPercent / 100.0).clamp(0.0, 1.0);
      final nextCall = (callPercent / 100.0).clamp(0.0, 1.0);
      if ((_musicVolume - nextMusic).abs() < 0.001 &&
          (_callVolume - nextCall).abs() < 0.001) {
        return;
      }
      setState(() {
        _musicVolume = nextMusic;
        _callVolume = nextCall;
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    // Removed unused hasTracks and canSkipTracks variables

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            children: [
              if (_showFocusBlockedBanner)
                Card(
                  color: Colors.red.shade50,
                  shape: RoundedRectangleBorder(
                    side: BorderSide(color: Colors.red.shade300),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.warning_amber_rounded,
                                color: Colors.red),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Bluetooth Split Blocked By Phone Policy',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                setState(() {
                                  _focusBlockedBannerDismissed = true;
                                  _showFocusBlockedBanner = false;
                                });
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'During this call, media focus was denied $_focusDeniedDuringCallStreak times. Turn OFF "Phone calls" for this Bluetooth device and keep "Media audio" ON.',
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: () async {
                                await _hybridAudioService
                                    .openSystemSettings('bluetooth');
                              },
                              icon: const Icon(Icons.bluetooth_audio),
                              label: const Text('Open Bluetooth Settings'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () async {
                                await _hybridAudioService
                                    .openSystemSettings('call');
                              },
                              icon: const Icon(Icons.call),
                              label: const Text('Open Call Settings'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              if (_showFocusBlockedBanner) const SizedBox(height: 12),
              if (_showCompatibilityBanner)
                Card(
                  color: Colors.orange.shade50,
                  shape: RoundedRectangleBorder(
                    side: BorderSide(color: Colors.orange.shade300),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.info_outline, color: Colors.orange),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Compatibility Mode',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                setState(() {
                                  _compatibilityBannerDismissed = true;
                                  _showCompatibilityBanner = false;
                                });
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Disable Bluetooth Phone Calls profile and keep Media Audio ON to split call and song paths on this device.',
                        ),
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: FilledButton.icon(
                            onPressed: () async {
                              await _hybridAudioService.openSystemSettings('bluetooth');
                            },
                            icon: const Icon(Icons.bluetooth_audio),
                            label: const Text('Open Bluetooth Settings'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (_showCompatibilityBanner) const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20.0),
                  child: Column(
                    children: [
                      const Icon(Icons.music_note,
                          size: 64, color: Colors.blue),
                      const SizedBox(height: 16),
                      Text(
                        _audioPlayerService.currentTrack?.title ??
                            'No track selected',
                        style: const TextStyle(
                            fontSize: 20, fontWeight: FontWeight.bold),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _audioPlayerService.currentTrack?.artist ??
                            'Unknown Artist',
                        style: TextStyle(
                            fontSize: 16, color: Colors.grey.shade600),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      StreamBuilder<Duration>(
                        stream: _audioPlayerService.positionStream,
                        builder: (context, snapshot) {
                          final position = snapshot.data ?? Duration.zero;
                          return StreamBuilder<Duration>(
                            stream: _audioPlayerService.durationStream,
                            builder: (context, durationSnapshot) {
                              final duration =
                                  durationSnapshot.data ?? Duration.zero;
                              final safeMax = duration.inSeconds > 0
                                  ? duration.inSeconds.toDouble()
                                  : 1.0;
                              final safeValue = position.inSeconds
                                  .toDouble()
                                  .clamp(0.0, safeMax);

                              return Column(
                                children: [
                                  Slider(
                                    value: safeValue,
                                    min: 0,
                                    max: safeMax,
                                    onChanged: (value) {
                                      _audioPlayerService.seek(
                                          Duration(seconds: value.toInt()));
                                    },
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(_formatDuration(position)),
                                        Text(_formatDuration(duration)),
                                      ],
                                    ),
                                  ),
                                ],
                              );
                            },
                          );
                        },
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                         children: [
                           IconButton(
                             icon: const Icon(Icons.skip_previous, size: 36),
                             onPressed: _playPreviousTrack,
                           ),
                           IconButton(
                             icon: Icon(
                               _isPlaying
                                   ? Icons.pause_circle_filled
                                   : Icons.play_circle_filled,
                               size: 56,
                               color: Colors.blue,
                             ),
                             onPressed: () {
                               if (_isPlaying) {
                                 _pauseMusic();
                               } else {
                                 _playMusic();
                               }
                             },
                           ),
                           IconButton(
                             icon: const Icon(Icons.skip_next, size: 36),
                             onPressed: _playNextTrack,
                           ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              _buildVolumePanel(),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Song List',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      // const SizedBox(height: 8),
                      // ElevatedButton.icon(
                      //   onPressed: _openSpotify,
                      //   icon: const Icon(Icons.music_note, color: Colors.green),
                      //   label: const Text('Spotify'),
                      // ),
                      // const SizedBox(height: 8),
                      // ElevatedButton.icon(
                      //   onPressed: _openYouTube,
                      //   icon:
                      //       const Icon(Icons.ondemand_video, color: Colors.red),
                      //   label: const Text('YouTube'),
                      // ),
                      const SizedBox(height: 8),
                      ElevatedButton.icon(
                        onPressed: _pickAndPlayLocalSong,
                        icon: const Icon(Icons.folder_open),
                        label: const Text('Pick Downloaded Song'),
                      ),
                      const SizedBox(height: 8),
                      if (_tracks.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                              'No songs available. Pick a downloaded song.'),
                        )
                      else
                        ListView.separated(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: _tracks.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final track = _tracks[index];
                            final isCurrent =
                                _audioPlayerService.currentTrack?.id ==
                                    track.id;
                            return ListTile(
                              key: _trackKey(track),
                              contentPadding: EdgeInsets.zero,
                              selected: isCurrent,
                              selectedTileColor:
                                  Colors.blue.withValues(alpha: 0.12),
                              leading: Icon(
                                isCurrent
                                    ? Icons.play_circle
                                    : Icons.music_note,
                                color: isCurrent ? Colors.blue : null,
                              ),
                              title: Text(track.title,
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text(
                                track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: isCurrent
                                  ? const Icon(Icons.check_circle,
                                      color: Colors.blue)
                                  : null,
                              onTap: () => _playTrack(track),
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final seconds = duration.inSeconds.remainder(60);

    if (hours > 0) {
      return '$hours:${twoDigits(minutes)}:${twoDigits(seconds)}';
    } else {
      return '${twoDigits(minutes)}:${twoDigits(seconds)}';
    }
  }

  Widget _buildVolumePanel() {
    return Card(
      elevation: 3,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Audio Controls',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                const Icon(Icons.music_note, color: Colors.green),
                const SizedBox(width: 8),
                const Expanded(child: Text('Media / Bluetooth Volume')),
                Text('${(_musicVolume * 100).toInt()}%'),
              ],
            ),
            Slider(
              value: _musicVolume,
              min: 0,
              max: 1,
              divisions: 20,
              label: '${(_musicVolume * 100).toInt()}%',
              onChanged: (value) {
                setState(() {
                  _musicVolume = value;
                });
                _audioPlayerService.setVolume(value);
                _musicVolumeWriteDebounce?.cancel();
                _musicVolumeWriteDebounce =
                    Timer(const Duration(milliseconds: 120), () {
                  unawaited(
                    _hybridAudioService.setMusicVolume((value * 100).toInt()),
                  );
                });
              },
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  Icons.phone,
                  color: _isDuringCall ? Colors.blue : Colors.grey,
                ),
                const SizedBox(width: 8),
                const Expanded(child: Text('Call Volume')),
                Text('${(_callVolume * 100).toInt()}%'),
              ],
            ),
            Slider(
              value: _callVolume,
              min: 0,
              max: 1,
              divisions: 20,
              label: '${(_callVolume * 100).toInt()}%',
              onChanged: (value) {
                setState(() {
                  _callVolume = value;
                });
                _callVolumeWriteDebounce?.cancel();
                _callVolumeWriteDebounce =
                    Timer(const Duration(milliseconds: 150), () {
                  unawaited(
                    _hybridAudioService.setCallVolume((value * 100).toInt()),
                  );
                });
              },
            ),
            if (!_isDuringCall)
              Text(
                'Call volume applies during active calls.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
          ],
        ),
      ),
    );
  }

  // Future<void> _playMusic() async {
  //   if (_isHandlingPlayAction) return;
  //   _isHandlingPlayAction = true;
  //   final bluetoothReady = await _ensureBluetoothMediaConnected();
  //   if (!bluetoothReady) {
  //     _isHandlingPlayAction = false;
  //     return;
  //   }

  //   try {
  //     if (mounted) {
  //       setState(() {
  //         _isPlaying = true;
  //       });
  //     }

  //     if (_audioPlayerService.currentTrack == null && _tracks.isNotEmpty) {
  //       await Future.wait([
  //         _audioPlayerService.play(_tracks.first),
  //         _hybridAudioService.startMusicPlayback(),
  //       ]);
  //       if (mounted) {
  //         _scrollToCurrentTrack();
  //       }
  //     } else {
  //       await Future.wait([
  //         _audioPlayerService.resume(),
  //         _hybridAudioService.startMusicPlayback(),
  //       ]);
  //     }

  //     unawaited(_refreshCompatibilityBannerState());
  //   } catch (_) {
  //     if (mounted) {
  //       setState(() {
  //         _isPlaying = false;
  //       });
  //     }
  //     if (!mounted) return;
  //     ScaffoldMessenger.of(context).showSnackBar(
  //       const SnackBar(
  //           content:
  //               Text('Unable to play this song. Please pick another file.')),
  //     );
  //   } finally {
  //     _isHandlingPlayAction = false;
  //   }
  // }
  Future<void> _playMusic() async {
  if (_isHandlingPlayAction) return;
  _isHandlingPlayAction = true;
  // Update UI immediately for responsiveness
  if (mounted) {
    setState(() {
      _isPlaying = true;
    });
  }
  final bluetoothReady = await _ensureBluetoothMediaConnected();
  if (!bluetoothReady) {
    _isHandlingPlayAction = false;
    if (mounted) {
      setState(() {
        _isPlaying = false;
      });
    }
    return;
  }
  try {
    if (_audioPlayerService.currentTrack == null && _tracks.isNotEmpty) {
      await Future.wait([
        _audioPlayerService.play(_tracks.first),
        _hybridAudioService.startMusicPlayback(),
      ]);
      if (mounted) {
        _scrollToCurrentTrack();
      }
    } else {
      await Future.wait([
        _audioPlayerService.resume(),
        _hybridAudioService.startMusicPlayback(),
      ]);
    }
    unawaited(_refreshCompatibilityBannerState());
  } catch (_) {
    if (mounted) {
      setState(() {
        _isPlaying = false;
      });
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content:
              Text('Unable to play this song. Please pick another file.')),
    );
  } finally {
    _isHandlingPlayAction = false;
  }
}



  Future<void> _pauseMusic() async {
    await _audioPlayerService.pause();
    if (mounted && _showCompatibilityBanner) {
      setState(() {
        _showCompatibilityBanner = false;
      });
    }
  }

  // Future<void> _playTrack(AudioTrack track) async {
  //   if (_isHandlingPlayAction) return;
  //   _isHandlingPlayAction = true;
  //   final isTrackSwitch = _audioPlayerService.currentTrack != null;
  //   final bluetoothReady =
  //       isTrackSwitch ? true : await _ensureBluetoothMediaConnected();
  //   if (!bluetoothReady) {
  //     _isHandlingPlayAction = false;
  //     return;
  //   }

  //   try {
  //     if (mounted) {
  //       setState(() {
  //         _isPlaying = true;
  //       });
  //     }

  //     await _audioPlayerService.play(track);
  //     unawaited(_hybridAudioService.startMusicPlayback());
  //     if (!mounted) return;
  //     _scrollToCurrentTrack();
  //   } catch (_) {
  //     if (mounted) {
  //       setState(() {
  //         _isPlaying = false;
  //       });
  //     }
  //     if (!mounted) return;
  //     ScaffoldMessenger.of(context).showSnackBar(
  //       const SnackBar(content: Text('Failed to play selected song.')),
  //     );
  //   } finally {
  //     _isHandlingPlayAction = false;
  //   }
  // }

  Future<void> _playTrack(AudioTrack track) async {
    // Allow user to override auto-recovery during call
    _audioPlayerService.setUserInteracting();
  if (_isHandlingPlayAction) return;
  _isHandlingPlayAction = true;
  // Update UI immediately for responsiveness
  if (mounted) {
    setState(() {
      _isPlaying = true;
    });
  }
  final isTrackSwitch = _audioPlayerService.currentTrack != null;
  final bluetoothReady =
      isTrackSwitch ? true : await _ensureBluetoothMediaConnected();
  if (!bluetoothReady) {
    _isHandlingPlayAction = false;
    if (mounted) {
      setState(() {
        _isPlaying = false;
      });
    }
    return;
  }
  try {
    await _audioPlayerService.play(track);
    unawaited(_hybridAudioService.startMusicPlayback());
    if (!mounted) return;
    _scrollToCurrentTrack();
  } catch (_) {
    if (mounted) {
      setState(() {
        _isPlaying = false;
      });
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Failed to play selected song.')),
    );
  } finally {
    _isHandlingPlayAction = false;
  }
}

  Future<void> _pickAndPlayLocalSong() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.audio,
        allowMultiple: false,
        withData: false,
      );

      if (result == null || result.files.isEmpty) {
        return;
      }

      final selected = result.files.first;
      final path = selected.path;
      if (path == null || path.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Unable to access selected file path.')),
        );
        return;
      }

      final fileName = selected.name.trim().isNotEmpty
          ? selected.name.trim()
          : path.split(RegExp(r'[\\/]')).last;

      final localTrack = AudioTrack(
        id: 'local-${DateTime.now().millisecondsSinceEpoch}',
        title: fileName,
        artist: 'Local Storage',
        album: 'Downloaded Songs',
        duration: Duration.zero,
        filePath: path,
        isAsset: false,
      );

      final existingIndex =
          _tracks.indexWhere((t) => t.filePath == localTrack.filePath);
      if (existingIndex == -1) {
        setState(() {
          _tracks.add(localTrack);
        });
      }
      if (mounted) {
      setState(() {
        _isPlaying = true;
      });
    }

      await _playTrack(
          existingIndex == -1 ? localTrack : _tracks[existingIndex]);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to open selected song.')),
      );
    }
  }

  Future<bool> _ensureBluetoothMediaConnected() async {
    try {
      final managerName = _bluetoothManager.connectedDevice?.name.trim();
      final managerConnected = managerName != null &&
          managerName.isNotEmpty &&
          _bluetoothManager.isConnected;
      if (managerConnected) {
        _lastBluetoothConfirmAt = DateTime.now();
        _lastBluetoothConfirmed = true;
        return true;
      }

      final now = DateTime.now();
      if (_lastBluetoothConfirmed &&
          _lastBluetoothConfirmAt != null &&
          now.difference(_lastBluetoothConfirmAt!) <
              const Duration(seconds: 3)) {
        return true;
      }

      String? nativeDeviceName;
      await Future.wait([
        _bluetoothManager.detectConnectedAudioDeviceName(),
        () async {
          nativeDeviceName =
              await _hybridAudioService.getConnectedBluetoothMediaDevice();
        }(),
      ]);

      final refreshedName = _bluetoothManager.connectedDevice?.name.trim();
      if (refreshedName != null && refreshedName.isNotEmpty) {
        _lastBluetoothConfirmAt = DateTime.now();
        _lastBluetoothConfirmed = true;
        return true;
      }

      final deviceName = nativeDeviceName;

      final connected = deviceName != null && deviceName.trim().isNotEmpty;
      if (connected) {
        _lastBluetoothConfirmAt = DateTime.now();
        _lastBluetoothConfirmed = true;
        return true;
      }

      _lastBluetoothConfirmed = false;

      if (!mounted) return false;
      final nowWarn = DateTime.now();
      if (_lastBtWarningAt == null ||
          nowWarn.difference(_lastBtWarningAt!) > const Duration(seconds: 2)) {
        _lastBtWarningAt = nowWarn;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Connect a Bluetooth media device to play songs.'),
          ),
        );
      }
      return false;
    } catch (_) {
      _lastBluetoothConfirmed = false;
      if (!mounted) return false;
      final nowWarn = DateTime.now();
      if (_lastBtWarningAt == null ||
          nowWarn.difference(_lastBtWarningAt!) > const Duration(seconds: 2)) {
        _lastBtWarningAt = nowWarn;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unable to verify Bluetooth media connection.'),
          ),
        );
      }
      return false;
    }
  }

  int _currentTrackIndex() {
    final currentTrack = _audioPlayerService.currentTrack;
    if (currentTrack == null) {
      return _tracks.isNotEmpty ? 0 : -1;
    }

    var index = _tracks.indexWhere((t) => t.id == currentTrack.id);
    if (index != -1) return index;

    index = _tracks.indexWhere((t) => t.filePath == currentTrack.filePath);
    if (index != -1) return index;

    index = _tracks.indexWhere(
      (t) =>
          t.title.trim().toLowerCase() ==
          currentTrack.title.trim().toLowerCase(),
    );
    if (index != -1) return index;

    return _tracks.isNotEmpty ? 0 : -1;
  }

  GlobalKey _trackKey(AudioTrack track) {
    return _trackTileKeys.putIfAbsent(track.id, () => GlobalKey());
  }

  void _scrollToCurrentTrack() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final currentIndex = _currentTrackIndex();
      if (currentIndex < 0 || currentIndex >= _tracks.length) return;

      final currentTrack = _tracks[currentIndex];
      final key = _trackTileKeys[currentTrack.id];
      final context = key?.currentContext;
      if (context == null) return;

      Scrollable.ensureVisible(
        context,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeInOut,
        alignment: 0.5,
      );
    });
  }

  // void _playPreviousTrack() {
  //   if (_tracks.isEmpty) return;
  //   var currentIndex = _currentTrackIndex();
  //   if (currentIndex < 0) currentIndex = 0;
  //   final targetIndex = (currentIndex - 1 + _tracks.length) % _tracks.length;
  //   unawaited(_playTrack(_tracks[targetIndex]));
  // }
  void _playPreviousTrack() {
  if (_tracks.isEmpty) return;
  var currentIndex = _currentTrackIndex();
  if (currentIndex < 0) currentIndex = 0;
  final targetIndex = (currentIndex - 1 + _tracks.length) % _tracks.length;
  // Update UI immediately for responsiveness
  if (mounted) {
    setState(() {
      _isPlaying = true;
    });
  }
  unawaited(_playTrack(_tracks[targetIndex]));
}

  // void _playNextTrack() {
  //   if (_tracks.isEmpty) return;
  //   var currentIndex = _currentTrackIndex();
  //   if (currentIndex < 0) currentIndex = 0;
  //   final targetIndex = (currentIndex + 1) % _tracks.length;
  //   unawaited(_playTrack(_tracks[targetIndex]));
  // }
  void _playNextTrack() {
  if (_tracks.isEmpty) return;
  var currentIndex = _currentTrackIndex();
  if (currentIndex < 0) currentIndex = 0;
  final targetIndex = (currentIndex + 1) % _tracks.length;
  // Update UI immediately for responsiveness
  if (mounted) {
    setState(() {
      _isPlaying = true;
    });
  }
  unawaited(_playTrack(_tracks[targetIndex]));
}


  @override
  void dispose() {
    unawaited(_hybridAudioService.setPlayerScreenForceActive(false));
    _callStateSubscription?.cancel();
    _callAudioStateSubscription?.cancel();
    _playerStateSubscription?.cancel();
    _musicVolumeWriteDebounce?.cancel();
    _callVolumeWriteDebounce?.cancel();
    super.dispose();
  }
}
