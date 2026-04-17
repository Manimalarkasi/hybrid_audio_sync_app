enum DeviceType {
  speaker,
  headset,
  car,
  unknown,
}

class BluetoothDevice {
  final String id;
  final String name;
  final String address;
  final bool isConnected;
  final DeviceType type;

  BluetoothDevice({
    required this.id,
    required this.name,
    required this.address,
    this.isConnected = false,
    this.type = DeviceType.unknown,
  });

  BluetoothDevice copyWith({
    String? id,
    String? name,
    String? address,
    bool? isConnected,
    DeviceType? type,
  }) {
    return BluetoothDevice(
      id: id ?? this.id,
      name: name ?? this.name,
      address: address ?? this.address,
      isConnected: isConnected ?? this.isConnected,
      type: type ?? this.type,
    );
  }

  factory BluetoothDevice.fromMap(Map<String, dynamic> map) {
    return BluetoothDevice(
      id: map['id'] ?? '',
      name: map['name'] ?? 'Unknown Device',
      address: map['address'] ?? '',
      isConnected: map['isConnected'] ?? false,
      type: DeviceType.values.firstWhere(
        (e) => e.name == (map['type'] ?? 'unknown'),
        orElse: () => DeviceType.unknown,
      ),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'address': address,
      'isConnected': isConnected,
      'type': type.name,
    };
  }

  // ✅ ADD THIS
  
}
