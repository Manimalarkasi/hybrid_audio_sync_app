import 'package:flutter/material.dart';
import '../services/hybrid_audio_service.dart';

class VolumeController extends StatefulWidget {
  final bool isDuringCall;
  final double initialVolume;
  final ValueChanged<double>? onVolumeChanged;
  
  const VolumeController({
    super.key,
    this.isDuringCall = false,
    this.initialVolume = 0.8,
    this.onVolumeChanged,
  });
  
  @override
  State<VolumeController> createState() => _VolumeControllerState();
}

class _VolumeControllerState extends State<VolumeController> {
  late double _volume;
  late HybridAudioService _audioService;
  
  @override
  void initState() {
    super.initState();
    _volume = widget.initialVolume;
    _audioService = HybridAudioService();
  }
  
  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 4,
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  widget.isDuringCall ? Icons.phone : Icons.music_note,
                  color: widget.isDuringCall ? Colors.blue : Colors.green,
                ),
                const SizedBox(width: 10),
                Text(
                  widget.isDuringCall ? 'Call Volume' : 'Music Volume',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                Text(
                  '${(_volume * 100).toInt()}%',
                  style: TextStyle(
                    fontSize: 14,
                    color: Colors.grey.shade600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  Icons.volume_mute,
                  color: _volume == 0 ? Colors.red : Colors.grey,
                ),
                Expanded(
                  child: Slider(
                    value: _volume,
                    min: 0,
                    max: 1,
                    divisions: 20,
                    label: '${(_volume * 100).toInt()}%',
                    onChanged: (value) {
                      setState(() {
                        _volume = value;
                      });
                      
                      if (widget.isDuringCall) {
                        _audioService.setCallVolume((value * 100).toInt());
                      } else {
                        _audioService.setMusicVolume((value * 100).toInt());
                      }
                      
                      widget.onVolumeChanged?.call(value);
                    },
                  ),
                ),
                Icon(
                  Icons.volume_up,
                  color: _volume > 0.7 ? Colors.green : Colors.grey,
                ),
              ],
            ),
            if (widget.isDuringCall)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    const Icon(Icons.info, size: 16, color: Colors.blue),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Call volume and media volume are adjusted separately',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.blue,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
