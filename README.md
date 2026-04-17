# Bluetooth Call + Music Controller (Flutter + Android)

This app demonstrates Android system-level handling for:

- Bluetooth speaker connected
- Music playback active
- Real incoming call detection
- Music ducking (reduced volume) during call
- Call + music co-existence handled via Android audio focus
- Automatic music volume restore after call ends

## Important Reality (for Viva)

Android does **not** allow third-party apps to fully force telecom routing behavior on every device/ROM.
This project uses the correct supported path:

- `READ_PHONE_STATE` for call state signals
- Android `AudioManager` + audio focus (`GAIN_TRANSIENT_MAY_DUCK`) for call/music coexistence
- Stream volume duck/restore for reliable demo behavior

So your viva statement should be:
"We use Android audio focus + call state callbacks. On incoming call, music is ducked (not stopped), call stays clear, and music volume is restored after call ends."

## Project Structure (Core)

### Flutter (`lib/`)

- `main.dart` → App bootstrap + providers
- `screens/home_screen.dart` → Main tabs and call overlay wiring
- `screens/player_screen.dart` → Music UI + playback controls
- `services/call_detector.dart` → Receives native call-state events via method channel
- `services/hybrid_audio_service.dart` → Audio focus and mode calls to native Android
- `services/volume_service.dart` → Extra channel for volume duck/restore controls
- `services/permission_service.dart` → Runtime permission requests

### Android Native (`android/app/src/main/`)

- `kotlin/.../MainActivity.kt` →
  - Method channel handlers (`bluetooth_call_music/channel`, `bluetooth_call_music/volume`)
  - Phone state receiver registration
  - Audio focus request/abandon logic
  - Music duck/restore logic
  - Callback to Flutter: `onCallStateChanged`
- `AndroidManifest.xml` → Required Bluetooth/phone/audio permissions

## Exact Runtime Flow

1. App starts and requests Bluetooth + phone permissions.
1. Flutter initializes `CallDetector` and `HybridAudioService`.
1. User plays music from app (or external player).
1. Incoming call occurs, Android emits call state (`RINGING` / `OFFHOOK` / `IDLE`), and native forwards `onCallStateChanged` to Flutter.
1. App requests transient call focus with ducking and music volume is reduced (not fully stopped).
1. While call is active, call remains clear and music continues at lower volume (device/ROM dependent).
1. After call ends (`IDLE`), app restores normal audio mode/focus and previous music volume.

## Step-by-Step Demo (Viva Ready)

1. Pair Bluetooth speaker with Android phone.
2. Open this app and allow all permissions.
3. Start music in app (or keep Spotify/local music running).
4. Keep app in foreground.
5. Make a real call to this phone from another phone.
6. Show that call event appears in app UI.
7. Demonstrate that music is ducked (lower volume), not hard-stopped.
8. Answer call and confirm voice clarity.
9. End call and show music volume restoration.

## Real-Call Simulation Additions

The Calls tab now supports realistic outgoing call flows:

- Normal connect
- Busy line
- No balance voice message
- Number unavailable

Tone playback behavior:

- Incoming call: ringtone loop
- Outgoing call: dialing tone loop
- Ended outcome: busy / no-balance / unavailable prompt tone

Optional dedicated tone files (all under `assets/audio/`):

- `ringtone.mp3`
- `dialing.mp3`
- `busy.mp3`
- `no_balance.mp3`
- `number_unavailable.mp3`

If these files are not present, the app falls back to `audio.mp3`.

## Build & Run

```bash
flutter clean
flutter pub get
flutter run
```

## Permissions Used (Android)

- `READ_PHONE_STATE`
- `MODIFY_AUDIO_SETTINGS`
- `BLUETOOTH`, `BLUETOOTH_ADMIN` (legacy)
- `BLUETOOTH_CONNECT`, `BLUETOOTH_SCAN` (Android 12+)
- `ACCESS_FINE_LOCATION` (legacy BT scan support)

## Known Device Variations

- Some OEMs aggressively pause third-party music apps on call events.
- Bluetooth profile switching (`A2DP` ↔ `HFP`) is OEM dependent.
- This app follows Android-supported behavior; exact mixing may vary by device brand.
