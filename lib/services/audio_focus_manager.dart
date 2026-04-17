import 'package:audio_session/audio_session.dart';

class AudioFocusManager {
  static Future<void> configure() async {
    final session = await AudioSession.instance;

    await session.configure(
      const AudioSessionConfiguration(
        androidAudioAttributes: AndroidAudioAttributes(
          usage: AndroidAudioUsage.media,
          contentType: AndroidAudioContentType.music,
        ),
        androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
        androidWillPauseWhenDucked: false, // ⭐ KEY
      ),
    );
  }
}
