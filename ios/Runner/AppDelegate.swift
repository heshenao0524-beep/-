import AVFoundation
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var audioRouteChannel: FlutterMethodChannel?
  private var routeObserver: NSObjectProtocol?
  private var lastRoute: String?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 本地通知（提醒来电）在前台时也要能弹出，点击要能回到 App。
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // 训练 / 通话的声音路由：戴耳机走耳机，不戴走扬声器；中途插拔耳机告诉 Dart。
    let channel = FlutterMethodChannel(
      name: "lina/audio_route",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "start":
        result(self.startAudioRoute())
      case "stop":
        self.stopAudioRoute()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    audioRouteChannel = channel
  }

  private func currentAudioRoute(allowSpeakerFallback: Bool) -> String {
    let session = AVAudioSession.sharedInstance()
    let headsetPorts: Set<AVAudioSession.Port> = [
      .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio,
    ]
    let outputs = session.currentRoute.outputs
    if outputs.contains(where: { headsetPorts.contains($0.portType) }) {
      return "headset"
    }
    if outputs.contains(where: { $0.portType == .builtInReceiver }) {
      if allowSpeakerFallback {
        // 训练启动或拔掉耳机时不能掉进听筒；若用户在通话页显式切听筒（override）则尊重选择。
        try? session.overrideOutputAudioPort(.speaker)
        return "speaker"
      }
      return "unknown"
    }
    if outputs.contains(where: { $0.portType == .builtInSpeaker }) {
      return "speaker"
    }
    return "unknown"
  }

  private func startAudioRoute() -> String {
    if routeObserver == nil {
      routeObserver = NotificationCenter.default.addObserver(
        forName: AVAudioSession.routeChangeNotification,
        object: nil,
        queue: .main
      ) { [weak self] note in
        guard let self = self, self.routeObserver != nil else { return }
        let rawReason =
          (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
        let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
        let route = self.currentAudioRoute(
          allowSpeakerFallback: reason != .override
        )
        if route != self.lastRoute {
          self.lastRoute = route
          self.audioRouteChannel?.invokeMethod("changed", arguments: route)
        }
      }
    }
    let route = currentAudioRoute(allowSpeakerFallback: true)
    lastRoute = route
    return route
  }

  private func stopAudioRoute() {
    if let observer = routeObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    routeObserver = nil
    lastRoute = nil
  }
}
