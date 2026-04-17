import 'package:flutter/material.dart';
import '../models/bluetooth_device.dart';

class DeviceTile extends StatelessWidget {
  final BluetoothDevice device;
  final bool isConnecting;
  final VoidCallback? onTap;
  final VoidCallback? onDisconnect;
  
  const DeviceTile({
    super.key,
    required this.device,
    this.isConnecting = false,
    this.onTap,
    this.onDisconnect,
  });
  
  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 0),
      child: ListTile(
        leading: _getDeviceIcon(device.type),
        title: Text(
          device.name,
          style: TextStyle(
            fontWeight: device.isConnected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              device.address,
              style: const TextStyle(fontSize: 12),
            ),
            if (device.type != DeviceType.unknown)
              Text(
                _getDeviceTypeString(device.type),
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.grey.shade600,
                ),
              ),
          ],
        ),
        trailing: _buildTrailingWidget(),
        onTap: device.isConnected ? null : onTap,
      ),
    );
  }
  
  Widget _getDeviceIcon(DeviceType type) {
    IconData icon;
    Color color;
    
    switch (type) {
      case DeviceType.speaker:
        icon = Icons.speaker;
        color = Colors.blue;
        break;
      case DeviceType.headset:
        icon = Icons.headset;
        color = Colors.green;
        break;
      case DeviceType.car:
        icon = Icons.directions_car;
        color = Colors.orange;
        break;
      default:
        icon = Icons.devices;
        color = Colors.grey;
    }
    
    return CircleAvatar(
      backgroundColor: color.withOpacity(0.6),
      child: Icon(icon, color: color),
    );
  }
  
  String _getDeviceTypeString(DeviceType type) {
    switch (type) {
      case DeviceType.speaker:
        return 'Bluetooth Speaker';
      case DeviceType.headset:
        return 'Headset';
      case DeviceType.car:
        return 'Car Audio';
      default:
        return 'Unknown Device';
    }
  }
  
  Widget _buildTrailingWidget() {
    if (isConnecting) {
      return const SizedBox(
        width: 24,
        height: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (device.isConnected) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_circle, color: Colors.green, size: 20),
          const SizedBox(width: 8),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            onPressed: onDisconnect,
            tooltip: 'Disconnect',
          ),
        ],
      );
    } else {
      return const Icon(Icons.chevron_right, color: Colors.grey);
    }
  }
}