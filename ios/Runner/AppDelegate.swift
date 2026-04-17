import Flutter
import UIKit
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate {
  private let channelName = "bluetooth_call_music/channel"
  private var currentRoute = "PHONE"
  private var isMuted = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: channelName,
        binaryMessenger: controller.binaryMessenger
      )

      channel.setMethodCallHandler { [weak self] call, result in
        guard let self else {
          result(FlutterError(code: "NO_APP", message: "App delegate unavailable", details: nil))
          return
        }

        switch call.method {
        case "initializeAudioFocus",
             "requestAudioFocusForMusic",
             "requestAudioFocusForCall",
             "setAudioModeNormal",
             "setAudioModeInCall",
             "setMusicVolume",
             "setCallVolume",
             "abandonAudioFocus",
             "restoreMusicVolume":
          result(true)

        case "getCurrentVolume", "getMusicVolume":
          result(80)

        case "getCallVolume":
          result(100)

        case "isMusicActive":
          result(false)

        case "setCallRoute":
          let args = call.arguments as? [String: Any]
          let routeArg = (args?["route"] as? String) ?? "PHONE"
          result(self.applyCallRoute(routeArg))

        case "enableSpeakerphone":
          let args = call.arguments as? [String: Any]
          let enable = (args?["enable"] as? Bool) ?? false
          result(self.applyCallRoute(enable ? "SPEAKER" : "PHONE"))

        case "muteCall":
          let args = call.arguments as? [String: Any]
          self.isMuted = (args?["mute"] as? Bool) ?? false
          result(true)

        case "getCallAudioState":
          result([
            "route": self.currentRoute,
            "isMuted": self.isMuted,
            "isSpeakerOn": self.currentRoute == "SPEAKER",
          ])

        case "getCallControlStatus":
          result([
            "isDefaultDialer": false,
            "isInCallServiceConnected": false,
            "hasActiveCall": false,
          ])

        case "isDefaultDialer", "requestDefaultDialerRole", "endCall":
          result(false)

        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func applyCallRoute(_ route: String) -> Bool {
    let normalized = normalizeRoute(route)
    let session = AVAudioSession.sharedInstance()

    do {
      try session.setCategory(.playAndRecord, options: [.allowBluetooth, .allowBluetoothA2DP])
      try session.setMode(.voiceChat)
      try session.setActive(true)

      switch normalized {
      case "SPEAKER":
        try session.overrideOutputAudioPort(.speaker)
        currentRoute = "SPEAKER"
      case "BLUETOOTH":
        try session.overrideOutputAudioPort(.none)
        if let bluetoothInput = session.availableInputs?.first(where: { input in
          input.portType == .bluetoothHFP || input.portType == .bluetoothA2DP || input.portType == .bluetoothLE
        }) {
          try session.setPreferredInput(bluetoothInput)
          currentRoute = "BLUETOOTH"
        } else {
          currentRoute = "PHONE"
        }
      default:
        try session.overrideOutputAudioPort(.none)
        if let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
          try session.setPreferredInput(builtInMic)
        }
        currentRoute = "PHONE"
      }

      return true
    } catch {
      return false
    }
  }

  private func normalizeRoute(_ route: String) -> String {
    switch route.uppercased() {
    case "BLUETOOTH": return "BLUETOOTH"
    case "SPEAKER": return "SPEAKER"
    default: return "PHONE"
    }
  }
}
