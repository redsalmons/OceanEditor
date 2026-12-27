import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "OceanDeviceInfo") else { return }
    FlutterMethodChannel(name: "oceandiary/device", binaryMessenger: registrar.messenger())
      .setMethodCallHandler { call, result in
        if call.method == "deviceName" {
          result(UIDevice.current.name)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
  }
}
