import Flutter
import UIKit

/// iOS 錄製的 MethodChannel 橋接 — 完整實作。
///
/// 安裝方式: `flutter create .` 生成平台工程後,
/// 1. 把 ScreenRecorder.swift 加入 Xcode 的 Runner target (拖進專案即可)
/// 2. 用本檔覆蓋 ios/Runner/AppDelegate.swift
///    (若你的 Flutter 版本生成的 AppDelegate 有額外內容, 只需把
///     registerRecorderChannel() 的呼叫和整個副檔段搬過去)
///
/// Dart <-> 原生協議 (與 lib/features/player/recording_service.dart 對應):
///   startRecording -> 成功回 nil, 失敗回 FlutterError code 對應原因
///   stopRecording  -> 回傳 mp4 絕對路徑 (String)
///   isRecording    -> 回傳 Bool
@main
@objc class AppDelegate: FlutterAppDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        GeneratedPluginRegistrant.register(with: self)
        registerRecorderChannel()
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    private var recorderChannel: FlutterMethodChannel?
    private var registerAttempts = 0

    private func registerRecorderChannel() {
        guard recorderChannel == nil else { return }
        guard let controller = findFlutterViewController() else {
            // 新版 Flutter 用場景 (UIScene) 生命週期, didFinishLaunching 當下
            // window/rootViewController 可能還不存在, 直接 return 會讓通道永遠沒註冊
            // (Dart 側收到 MissingPluginException)。改為稍後重試, 最多約 15 秒。
            registerAttempts += 1
            if registerAttempts <= 60 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.registerRecorderChannel()
                }
            }
            return
        }
        let channel = FlutterMethodChannel(
            name: "tobey/recorder",
            binaryMessenger: controller.binaryMessenger)
        recorderChannel = channel

        channel.setMethodCallHandler { call, result in
            switch call.method {
            case "startRecording":
                ScreenRecorder.shared.start { error in
                    if let error = error {
                        result(FlutterError(
                            code: "RECORDING_FAILED",
                            message: error.localizedDescription,
                            details: nil))
                    } else {
                        result(nil)
                    }
                }

            case "stopRecording":
                ScreenRecorder.shared.stop { path, error in
                    if let path = path {
                        result(path)
                    } else {
                        result(FlutterError(
                            code: "RECORDING_FAILED",
                            message: error?.localizedDescription ?? "停止錄製失敗",
                            details: nil))
                    }
                }

            case "isRecording":
                result(ScreenRecorder.shared.isRecording)

            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    private func findFlutterViewController() -> FlutterViewController? {
        if let vc = window?.rootViewController as? FlutterViewController { return vc }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for w in windowScene.windows {
                if let vc = w.rootViewController as? FlutterViewController { return vc }
            }
        }
        return nil
    }
}
