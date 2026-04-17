import 'dart:io';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:device_info_plus/device_info_plus.dart';

class PermissionService {

  static Future<bool> requestBluetoothPermissions() async {
    try {
      debugPrint('🔑 Requesting permissions...');
      if (!Platform.isAndroid) {
        return true;
      }

      final android12OrAbove = await _isAndroid12OrAbove();

      PermissionStatus locationStatus;
      PermissionStatus bluetoothStatus;
      PermissionStatus bluetoothConnectStatus = PermissionStatus.granted;
      PermissionStatus bluetoothScanStatus = PermissionStatus.granted;

      if (android12OrAbove) {
        locationStatus = await Permission.locationWhenInUse.request();
        bluetoothStatus = await Permission.bluetooth.request();
        bluetoothConnectStatus = await Permission.bluetoothConnect.request();
        bluetoothScanStatus = await Permission.bluetoothScan.request();
      } else {
        locationStatus = await Permission.location.request();
        bluetoothStatus = await Permission.bluetooth.request();
      }

      final phoneStatus = await Permission.phone.request();
      final notificationStatus = await Permission.notification.request();

      debugPrint('''
📋 Permission Status:
  • Location: ${locationStatus.toString()}
  • Bluetooth: ${bluetoothStatus.toString()}
  • Bluetooth Connect: ${bluetoothConnectStatus.toString()}
  • Bluetooth Scan: ${bluetoothScanStatus.toString()}
  • Phone: ${phoneStatus.toString()}
  • Notification: ${notificationStatus.toString()}
''');

      if (android12OrAbove) {
        return locationStatus.isGranted &&
            bluetoothConnectStatus.isGranted &&
            bluetoothScanStatus.isGranted &&
            phoneStatus.isGranted;
      }

      return locationStatus.isGranted &&
          bluetoothStatus.isGranted &&
          phoneStatus.isGranted;
    } catch (e) {
      debugPrint('Permission request error: $e');
      return false;
    }
  }

  static Future<bool> checkPermissions() async {
    if (Platform.isAndroid) {
      if (await _isAndroid12OrAbove()) {
        return await Permission.bluetoothScan.isGranted &&
               await Permission.bluetoothConnect.isGranted &&
               await Permission.phone.isGranted;
      } else {
        return await Permission.location.isGranted &&
               await Permission.bluetooth.isGranted &&
               await Permission.phone.isGranted;
      }
    }
    return true;
  }
  static Future<bool> checkAllPermissions() async {
    try {
      final statuses = await [
        Permission.locationWhenInUse,
        Permission.bluetooth,
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
        Permission.phone,
        Permission.location,
        Permission.notification,
      ].request();
      
      return statuses.values.every((status) => status.isGranted);
    } catch (e) {
      debugPrint('❌ Check permissions error: $e');
      return false;
    }
  }

  static Future<bool> _isAndroid12OrAbove() async {
    return (await DeviceInfoPlugin().androidInfo).version.sdkInt >= 31;
  }
  
  static Future<void> openPermissionSettings() async {
    await openAppSettings();
  }
  
  static Future<bool> requestContactsPermission() async {
    try {
      debugPrint('🔑 Requesting contacts permission...');
      final status = await Permission.contacts.request();
      debugPrint('📋 Contacts permission: ${status.toString()}');
      return status.isGranted;
    } catch (e) {
      debugPrint('❌ Contacts permission error: $e');
      return false;
    }
  }

  static Future<bool> checkContactsPermission() async {
    try {
      return await Permission.contacts.isGranted;
    } catch (e) {
      debugPrint('❌ Check contacts permission error: $e');
      return false;
    }
  }
}
