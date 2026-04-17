import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../services/hybrid_audio_service.dart';
import '../services/permission_service.dart';
import '../services/call_detector.dart';

class TestScreen extends StatelessWidget {
  const TestScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('🧪 Test Suite')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Section 1: Permission Tests
            _buildTestCard(
              title: '🔐 Permission Tests',
              tests: [
                _buildTestButton(
                  'Request Permissions',
                  onPressed: () async {
                    final granted = await PermissionService.requestBluetoothPermissions();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(granted ? '✅ Permissions granted' : '❌ Permissions denied')),
                    );
                  },
                ),
              ],
            ),
            
            // Section 2: Audio Tests
            _buildTestCard(
              title: '🎵 Audio Tests',
              tests: [
                _buildTestButton(
                  'Initialize Audio',
                  onPressed: () async {
                    final audio = context.read<HybridAudioService>();
                    await audio.initialize();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Audio initialized')),
                    );
                  },
                ),
                _buildTestButton(
                  'Request Music Focus',
                  onPressed: () async {
                    final audio = context.read<HybridAudioService>();
                    await audio.startMusicPlayback();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Music focus requested')),
                    );
                  },
                ),
              ],
            ),
            
            // Section 3: Call Tests
            _buildTestCard(
              title: '📞 Call Tests',
              tests: [
                _buildTestButton(
                  'Simulate Incoming Call',
                  onPressed: () {
                    final detector = context.read<CallDetector>();
                    final audio = context.read<HybridAudioService>();
                    detector.simulateIncomingCall('+1234567890');
                    audio.handleIncomingCall();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Incoming call simulated')),
                    );
                  },
                ),
                _buildTestButton(
                  'Simulate Call End',
                  onPressed: () {
                    final detector = context.read<CallDetector>();
                    final audio = context.read<HybridAudioService>();
                    detector.simulateCallEnded();
                    audio.handleCallEnded();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Call ended')),
                    );
                  },
                ),
              ],
            ),

            // Section 4: Route Change Tests
            _buildTestCard(
              title: '🔀 Route Change Tests',
              tests: [
                _buildTestButton(
                  'Check Current Route',
                  onPressed: () async {
                    final audio = context.read<HybridAudioService>();
                    final state = await audio.getCallAudioState();
                    if (!context.mounted) return;
                    final route = state['route']?.toString() ?? 'PHONE';
                    final muted = state['isMuted'] == true;
                    final speakerOn = state['isSpeakerOn'] == true;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          'Route: $route | Muted: $muted | Speaker: $speakerOn',
                        ),
                      ),
                    );
                  },
                ),
                _buildTestButton(
                  'Route to Phone',
                  onPressed: () async {
                    final audio = context.read<HybridAudioService>();
                    final ok = await audio.routeCallToPhone();
                    final state = await audio.getCallAudioState();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          ok
                              ? '✅ Routed to Phone (${state['route'] ?? 'PHONE'})'
                              : '❌ Failed to route to Phone',
                        ),
                      ),
                    );
                  },
                ),
                _buildTestButton(
                  'Route to Bluetooth',
                  onPressed: () async {
                    final audio = context.read<HybridAudioService>();
                    final ok = await audio.routeCallToBluetooth();
                    final state = await audio.getCallAudioState();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          ok
                              ? '✅ Routed to Bluetooth (${state['route'] ?? 'PHONE'})'
                              : '❌ Failed to route to Bluetooth',
                        ),
                      ),
                    );
                  },
                ),
                _buildTestButton(
                  'Route to Speaker',
                  onPressed: () async {
                    final audio = context.read<HybridAudioService>();
                    final ok = await audio.routeCallToSpeaker();
                    final state = await audio.getCallAudioState();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          ok
                              ? '✅ Routed to Speaker (${state['route'] ?? 'PHONE'})'
                              : '❌ Failed to route to Speaker',
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),

            // Section 5: Integration Tests
            _buildTestCard(
              title: '🔗 Integration Tests',
              tests: [
                _buildTestButton(
                  'Full Test: Music + Call',
                  onPressed: () async {
                    final audio = context.read<HybridAudioService>();
                    final detector = context.read<CallDetector>();
                    
                    debugPrint('🧪 Starting integration test...');
                    
                    // Step 1: Initialize audio
                    await audio.initialize();
                    await audio.startMusicPlayback();
                    
                    // Step 2: Simulate call
                    await Future.delayed(const Duration(seconds: 1));
                    detector.simulateIncomingCall('+1234567890');
                    await audio.handleIncomingCall();
                    
                    // Step 3: Wait and end call
                    await Future.delayed(const Duration(seconds: 2));
                    detector.simulateCallEnded();
                    await audio.handleCallEnded();
                    
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Integration test completed!')),
                    );
                  },
                ),
              ],
            ),

            // Test Results Display
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('📊 Test Logs', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 10),
                    Container(
                      height: 200,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const SingleChildScrollView(
                        child: Text(
                          'Test logs will appear here...\nRun tests to see results.',
                          style: TextStyle(fontFamily: 'Monospace'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
  
  Widget _buildTestCard({required String title, required List<Widget> tests}) {
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            ...tests,
          ],
        ),
      ),
    );
  }
  
  Widget _buildTestButton(String label, {required VoidCallback onPressed}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: ElevatedButton(
        onPressed: onPressed,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.play_arrow, size: 20),
            const SizedBox(width: 8),
            Text(label),
          ],
        ),
      ),
    );
  }
  
}

