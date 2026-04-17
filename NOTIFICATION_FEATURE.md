# Bluetooth Call Notification Feature

## What's New?

When you receive an incoming call **AND** a Bluetooth device is connected, the app will now show a system notification asking:

**"Do you want to use 'Bluetooth Call Music' app?"**

The notification has 2 buttons:
- **Yes** - Opens the app to the call screen
- **No** - Dismisses the notification and lets the call work normally

## How It Works

1. **Automatic Detection**: When a call comes in, the app automatically checks if any Bluetooth audio device (A2DP or Headset) is connected

2. **Smart Notification**: If Bluetooth is connected, a high-priority notification appears with action buttons

3. **User Choice**: 
   - Tap **Yes** → App opens automatically to handle the call
   - Tap **No** → Notification disappears, call proceeds normally through phone
   - Tap the notification itself → Opens the app

4. **Auto-Dismiss**: The notification automatically disappears when:
   - You answer the call
   - The call ends
   - You press "No"

## Technical Details

### Android Implementation
- Uses `NotificationCompat` with action buttons
- Checks Bluetooth audio profile (A2DP and Headset) connection status
- Integrates with existing phone state receiver
- Respects Android 13+ notification permissions

### Permissions Required
Already included in your app:
- `POST_NOTIFICATIONS` (Android 13+)
- `BLUETOOTH_CONNECT` (Android 12+)
- `READ_PHONE_STATE`

## Testing the Feature

1. Connect a Bluetooth speaker/headset to your phone
2. Keep the Bluetooth device connected
3. Receive an incoming call (or use the test screen to simulate)
4. You should see the notification with Yes/No buttons
5. Test both buttons to confirm behavior

## Notes
- Only shows when Bluetooth **audio device** is connected (not just Bluetooth enabled)
- Notification uses system-level priority for visibility
- Works even when app is in background
- Dismisses automatically when call state changes

## Files Modified
- `android/app/src/main/kotlin/.../MainActivity.kt`
  - Added notification channel creation
  - Added Bluetooth audio device detection
  - Added notification with action buttons
  - Added broadcast receiver for button actions
