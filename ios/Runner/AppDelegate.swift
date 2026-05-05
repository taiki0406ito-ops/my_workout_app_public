import UIKit
import Flutter
import Firebase
import AppTrackingTransparency

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var attChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    let didFinishLaunching = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    NSLog("[ATT] AppDelegate didFinishLaunching completed. Scheduling ATT channel setup.")

    DispatchQueue.main.async { [weak self] in
      self?.setupATTChannel()
    }

    return didFinishLaunching
  }

  private func setupATTChannel() {
    guard let flutterViewController = findFlutterViewController() else {
      NSLog("[ATT] Channel setup failed: FlutterViewController not found.")
      return
    }

    let channel = FlutterMethodChannel(
      name: "com.itotaiki.myWorkoutApp/att",
      binaryMessenger: flutterViewController.binaryMessenger
    )

    attChannel = channel
    NSLog("[ATT] Channel setup succeeded.")
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result("unknown")
        return
      }

      NSLog("[ATT] Channel received method: \(call.method)")

      switch call.method {
      case "getTrackingAuthorizationStatus":
        result(self.currentTrackingAuthorizationStatus())
      case "requestTrackingAuthorization":
        self.requestTrackingAuthorization(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func findFlutterViewController() -> FlutterViewController? {
    if let controller = window?.rootViewController as? FlutterViewController {
      NSLog("[ATT] FlutterViewController found via window.rootViewController.")
      return controller
    }

    let windowScenes = UIApplication.shared.connectedScenes.compactMap {
      $0 as? UIWindowScene
    }

    for scene in windowScenes {
      if let controller = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController as? FlutterViewController {
        NSLog("[ATT] FlutterViewController found via UIWindowScene keyWindow.")
        return controller
      }
    }

    NSLog("[ATT] FlutterViewController lookup failed.")
    return nil
  }

  private func currentTrackingAuthorizationStatus() -> String {
    guard #available(iOS 14, *) else {
      NSLog("[ATT] currentTrackingAuthorizationStatus: notSupported (iOS < 14)")
      return "notSupported"
    }

    let status = ATTrackingManager.trackingAuthorizationStatus
    let statusString = trackingStatusString(status)
    NSLog("[ATT] currentTrackingAuthorizationStatus: \(statusString)")
    return statusString
  }

  private func requestTrackingAuthorization(result: @escaping FlutterResult) {
    guard #available(iOS 14, *) else {
      NSLog("[ATT] requestTrackingAuthorization: notSupported (iOS < 14)")
      result("notSupported")
      return
    }

    let currentStatus = ATTrackingManager.trackingAuthorizationStatus
    let currentStatusString = trackingStatusString(currentStatus)
    let applicationState = applicationStateString(UIApplication.shared.applicationState)
    NSLog("[ATT] requestTrackingAuthorization called. currentStatus=\(currentStatusString), applicationState=\(applicationState)")

    guard currentStatus == .notDetermined else {
      NSLog("[ATT] requestTrackingAuthorization skipped because status is already \(currentStatusString)")
      result(currentStatusString)
      return
    }

    DispatchQueue.main.async {
      NSLog("[ATTProbe] presenting_system_att_dialog")
      ATTrackingManager.requestTrackingAuthorization { status in
        let statusString = self.trackingStatusString(status)
        NSLog("[ATT] requestTrackingAuthorization result: \(statusString)")
        DispatchQueue.main.async {
          result(statusString)
        }
      }
    }
  }

  private func applicationStateString(_ state: UIApplication.State) -> String {
    switch state {
    case .active:
      return "active"
    case .inactive:
      return "inactive"
    case .background:
      return "background"
    @unknown default:
      return "unknown"
    }
  }

  @available(iOS 14, *)
  private func trackingStatusString(_ status: ATTrackingManager.AuthorizationStatus) -> String {
    switch status {
    case .notDetermined:
      return "notDetermined"
    case .restricted:
      return "restricted"
    case .denied:
      return "denied"
    case .authorized:
      return "authorized"
    @unknown default:
      return "unknown"
    }
  }
}
