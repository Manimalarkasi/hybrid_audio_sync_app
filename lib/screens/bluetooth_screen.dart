import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../services/bluetooth_manager.dart';
import '../widgets/device_tile.dart';

class BluetoothScreen extends StatefulWidget {
  const BluetoothScreen({super.key});

  @override
  State<BluetoothScreen> createState() => _BluetoothScreenState();
}

class _BluetoothScreenState extends State<BluetoothScreen> {
  late BluetoothManager _bluetoothManager;
  bool _shownBluetoothDisabledPopup = false;

  @override
  void initState() {
    super.initState();
    _bluetoothManager = BluetoothManager();

    // Detect already connected speaker on screen open
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bluetoothManager.loadPairedDevices();
      _bluetoothManager.detectConnectedAudioDeviceName(force: true);
      _checkBluetoothStatusAndWarn();
    });
  }

  Future<void> _checkBluetoothStatusAndWarn() async {
    if (!mounted || _shownBluetoothDisabledPopup) return;

    final isEnabled = await _bluetoothManager.checkBluetoothStatus();
    if (!isEnabled && mounted) {
      _shownBluetoothDisabledPopup = true;
      _showBluetoothDisabledDialog();
    }
  }

  void _showBluetoothDisabledDialog() {
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Bluetooth Disabled'),
          content: const Text('Please enable Bluetooth access.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('OK'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: _bluetoothManager,
      child: Consumer<BluetoothManager>(
        builder: (context, manager, _) {
          final connectedName =
              manager.connectedDevice?.name ?? 'Bluetooth Audio Device';

          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ================= CONNECTED STATUS CARD =================
                Card(
                  elevation: 3,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Icon(
                          manager.isConnected
                              ? Icons.bluetooth_connected
                              : Icons.bluetooth_disabled,
                          size: 48,
                          color:
                              manager.isConnected ? Colors.blue : Colors.grey,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          manager.isConnected
                              ? 'Connected to $connectedName'
                              : 'Not Connected',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color:
                                manager.isConnected ? Colors.green : Colors.red,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        if (manager.isConnected) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Audio routed via Bluetooth',
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ]
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 20),

                // ================= SCAN BUTTON =================
                ElevatedButton.icon(
                  icon: Icon(
                    manager.isScanning ? Icons.stop : Icons.search,
                  ),
                  label: Text(
                    manager.isScanning
                        ? 'Stop Scanning'
                        : 'Scan for Bluetooth Devices',
                  ),
                  onPressed: () async {
                    if (manager.isScanning) {
                      await manager.stopScan();
                    } else {
                      await manager.startScan();
                    }
                    // Force refresh connected device name after scan
                    await manager.detectConnectedAudioDeviceName(force: true);
                    setState(() {});
                  },
                ),
                const SizedBox(height: 6),
                Text(
                  'Scan finds nearby Bluetooth devices only. It does not auto-connect to your phone.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                  textAlign: TextAlign.center,
                ),

                const SizedBox(height: 16),

                // ================= AVAILABLE DEVICES HEADER =================
                Row(
                  children: [
                    const Text(
                      'Available Devices',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${manager.devices.length}',
                      style: TextStyle(
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 8),

                // ================= DEVICE LIST =================
                Expanded(
                  child: manager.devices.isEmpty
                      ? const Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.bluetooth_searching,
                                size: 64,
                                color: Colors.grey,
                              ),
                              SizedBox(height: 12),
                              Text(
                                'No devices found',
                                style: TextStyle(color: Colors.grey),
                              ),
                              SizedBox(height: 6),
                              Text(
                                'Tap "Scan for Bluetooth Devices"',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          ),
                        )
                      : ListView.builder(
                          itemCount: manager.devices.length,
                          itemBuilder: (context, index) {
                            final device = manager.devices[index];

                            return DeviceTile(
                              device: device,
                              isConnecting: manager.isConnecting &&
                                  manager.connectedDevice?.id == device.id,
                              onTap: () async {
                                await manager.connectToDevice(device);
                                await manager.detectConnectedAudioDeviceName(force: true);
                                setState(() {});
                              },
                              onDisconnect: () async {
                                await manager.disconnectDevice();
                                await manager.detectConnectedAudioDeviceName(force: true);
                                setState(() {});
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
