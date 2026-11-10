import UIKit
import ReplayKit
import AVFoundation
import CoreImage

/// iOS 邊播邊錄 — 完整實作 (v2: 方向處理)。
///
/// 作法: RPScreenRecorder.startCapture 逐幀給我們畫面 (CMSampleBuffer),
/// 用 AVAssetWriter + PixelBufferAdaptor 把畫面寫成 H.264 mp4;
/// App 內聲音走 .audioApp sample, 以 AAC 寫入第二條軌 (來源不支援時自動略過)。
/// 停止後回傳 tmp 目錄的 mp4 路徑, Dart 側用 Gal 存入系統相簿。
///
/// 方向 (v1.0.3 的教訓): ReplayKit 在 iPhone 上送來的幀是「原生直向」
/// (1290x2796), 橫屏 App 的畫面在幀裡是側著的, 直接寫入就會得到直向影片。
/// 本版在第一幀抵達時才建立 writer, 用幀的真實尺寸;
/// 若當下介面是橫屏而幀是直向, 用 CIContext 把每幀轉正 90° 再寫入,
/// 成品是像素層級的橫向影片, 任何播放器打開都正確, 不依賴旋轉 metadata。
///
/// 系統行為 (Apple 規定, 無法繞過):
/// - 開始錄製時系統會顯示錄影指示, 使用者可在控制中心停止
/// - RPScreenRecorder 擷取的是整個螢幕, 切到其他 App 也會被錄進去
/// - 受 DRM 保護的畫面會是黑的
final class ScreenRecorder {
    static let shared = ScreenRecorder()

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private(set) var isRecording = false
    private let queue = DispatchQueue(label: "com.tobey.recorder.writer")

    // 方向處理狀態 (第一幀時決定, 整段錄影固定)
    private var interfaceOrientation: UIInterfaceOrientation = .portrait
    private var rotation: CGImagePropertyOrientation? // nil = 不轉
    private var rotationPool: CVPixelBufferPool?
    private let ciContext = CIContext()

    enum RecorderError: Error {
        case alreadyRecording
        case notRecording
        case writerSetupFailed
        case screenUnavailable
    }

    func start(completion: @escaping (Error?) -> Void) {
        guard !isRecording else { completion(RecorderError.alreadyRecording); return }
        guard RPScreenRecorder.shared().isAvailable else {
            completion(RecorderError.screenUnavailable); return
        }
        // 在主執行緒 (channel 呼叫即主執行緒) 先記下目前介面方向
        interfaceOrientation = currentInterfaceOrientation()
        rotation = nil
        rotationPool = nil
        writer = nil
        outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tobey-\(Int(Date().timeIntervalSince1970)).mp4")
        if let url = outputURL { try? FileManager.default.removeItem(at: url) }
        isRecording = true

        RPScreenRecorder.shared().isMicrophoneEnabled = false
        RPScreenRecorder.shared().startCapture { [weak self] sampleBuffer, sampleType, error in
            guard let self = self else { return }
            if let error = error {
                print("[TobeyRecorder] capture error: \(error.localizedDescription)")
                return
            }
            self.queue.async { self.handleSample(sampleBuffer, type: sampleType) }
        } completionHandler: { error in
            if let error = error {
                self.isRecording = false
                completion(error)
            } else {
                completion(nil)
            }
        }
    }

    private func currentInterfaceOrientation() -> UIInterfaceOrientation {
        for scene in UIApplication.shared.connectedScenes {
            if let ws = scene as? UIWindowScene { return ws.interfaceOrientation }
        }
        return .portrait
    }

    /// 第一幀抵達時建立 writer; 尺寸用幀的真實大小, 方向依介面方向決定
    private func setupWriterIfNeeded(with pixelBuffer: CVPixelBuffer) -> Bool {
        if writer != nil { return true }
        guard let url = outputURL,
              let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }

        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        var outW = srcW, outH = srcH
        // 幀是直向但介面橫屏 → 需要轉正: 輸出尺寸互換
        if srcH > srcW && (interfaceOrientation == .landscapeLeft || interfaceOrientation == .landscapeRight) {
            // landscapeLeft (裝置順時針轉, home 鍵在左) → 內容需順時針轉正 (.right)
            // landscapeRight → 逆時針轉正 (.left)
            rotation = interfaceOrientation == .landscapeLeft ? .right : .left
            outW = srcH - (srcH % 2)
            outH = srcW - (srcW % 2)
            let poolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 3,
            ]
            let bufferAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: outW,
                kCVPixelBufferHeightKey as String: outH,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary,
                bufferAttrs as CFDictionary, &pool)
            rotationPool = pool
        }

        // 畫質拉滿: 優先 HEVC 30 Mbps (同畫質檔案比 H.264 小, iPhone 都有硬編);
        // 裝置/writer 不接受時退回 H.264 40 Mbps。
        // 注意: HEVC 不帶 ProfileLevel 鍵 (AVVideoProfileLevelHEVC_Main_AutoLevel
        // 這個 Swift 常量在目前 SDK 不存在, 寫了會編譯失敗; 不帶時系統自動選 Main profile)。
        func makeVideoInput(codec: AVVideoCodecType, bitRate: Int, profile: String?) -> AVAssetWriterInput {
            var compression: [String: Any] = [AVVideoAverageBitRateKey: bitRate]
            if let profile = profile { compression[AVVideoProfileLevelKey] = profile }
            let settings: [String: Any] = [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: outW,
                AVVideoHeightKey: outH,
                AVVideoCompressionPropertiesKey: compression,
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            return input
        }
        var videoInput = makeVideoInput(codec: .hevc, bitRate: 30_000_000, profile: nil)
        if writer.canAdd(videoInput) {
            writer.add(videoInput)
        } else {
            videoInput = makeVideoInput(codec: .h264, bitRate: 40_000_000,
                profile: AVVideoProfileLevelH264HighAutoLevel)
            guard writer.canAdd(videoInput) else { return false }
            writer.add(videoInput)
        }

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: outW,
                kCVPixelBufferHeightKey as String: outH,
            ])

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = true
        if writer.canAdd(audioInput) { writer.add(audioInput); self.audioInput = audioInput }
        else { self.audioInput = nil }

        self.writer = writer
        self.videoInput = videoInput
        self.pixelAdaptor = adaptor
        return true
    }

    private func handleSample(_ sampleBuffer: CMSampleBuffer, type: RPSampleBufferType) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        switch type {
        case .video:
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            guard setupWriterIfNeeded(with: pixelBuffer), let writer = writer else { return }
            if writer.status == .unknown {
                guard writer.startWriting() else {
                    print("[TobeyRecorder] startWriting 失敗: \(writer.error?.localizedDescription ?? "?")")
                    return
                }
                writer.startSession(atSourceTime: pts)
            }
            guard writer.status == .writing,
                  let input = videoInput, input.isReadyForMoreMediaData,
                  let adaptor = pixelAdaptor else { return }
            if let rotation = rotation, let pool = rotationPool {
                // 轉正後寫入: CIImage 旋轉 → 畫進 pool 的橫向 buffer
                var dest: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dest)
                guard let destBuffer = dest else { return }
                var image = CIImage(cvPixelBuffer: pixelBuffer).oriented(rotation)
                let origin = image.extent.origin
                if origin.x != 0 || origin.y != 0 {
                    image = image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
                }
                ciContext.render(image, to: destBuffer)
                adaptor.append(destBuffer, withPresentationTime: pts)
            } else {
                adaptor.append(pixelBuffer, withPresentationTime: pts)
            }

        case .audioApp:
            guard let writer = writer, writer.status == .writing,
                  let input = audioInput, input.isReadyForMoreMediaData else { return }
            input.append(sampleBuffer)

        case .audioMic:
            break // 麥克風預設不錄 (isMicrophoneEnabled = false), 收到也略過
        @unknown default:
            break
        }
    }

    func stop(completion: @escaping (String?, Error?) -> Void) {
        guard isRecording else { completion(nil, RecorderError.notRecording); return }
        isRecording = false
        RPScreenRecorder.shared().stopCapture { [weak self] _ in
            guard let self = self else { completion(nil, RecorderError.notRecording); return }
            self.queue.async {
                guard let writer = self.writer else {
                    // 一幀都沒錄到 (例如按太快)
                    DispatchQueue.main.async { completion(nil, RecorderError.writerSetupFailed) }
                    return
                }
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                writer.finishWriting {
                    let path = writer.status == .completed ? writer.outputURL.path : nil
                    self.writer = nil
                    self.videoInput = nil
                    self.audioInput = nil
                    self.pixelAdaptor = nil
                    self.rotation = nil
                    self.rotationPool = nil
                    self.outputURL = nil
                    DispatchQueue.main.async {
                        completion(path, path == nil ? RecorderError.writerSetupFailed : nil)
                    }
                }
            }
        }
    }
}
