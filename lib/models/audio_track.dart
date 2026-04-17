class AudioTrack {
  final String id;
  final String title;
  final String artist;
  final String album;
  final Duration duration;
  final String filePath;
  final bool isAsset;
  
  AudioTrack({
    required this.id,
    required this.title,
    this.artist = 'Unknown Artist',
    this.album = 'Unknown Album',
    required this.duration,
    required this.filePath,
    this.isAsset = true,
  });
  
  factory AudioTrack.fromMap(Map<String, dynamic> map) {
    return AudioTrack(
      id: map['id'] ?? '',
      title: map['title'] ?? 'Unknown Track',
      artist: map['artist'] ?? 'Unknown Artist',
      album: map['album'] ?? 'Unknown Album',
      duration: Duration(seconds: map['duration'] ?? 0),
      filePath: map['filePath'] ?? '',
      isAsset: map['isAsset'] ?? true,
    );
  }
  
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'title': title,
      'artist': artist,
      'album': album,
      'duration': duration.inSeconds,
      'filePath': filePath,
      'isAsset': isAsset,
    };
  }
}
