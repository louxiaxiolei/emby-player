import UIKit
import ReplayKit
import AVFoundation

/// iOS 邊播邊錄 — 完整實作。
///
/// 作法: RPScreenRecorder.startCapture 逐幀給我們畫面 (CMSampleBuffer),
/// 用 AVAssetWriter + PixelBufferAdaptor 把畫面寫成 H.264 mp4;
/// App 內聲音走 .audioApp sample, 以 AAC 寫入第二條軌 (來源不支援時自動略過)。
/// 停止後回傳 tmp 目錄的 mp4 路徑, Dart 側用 Gal 存入系統相簿。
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
    private var startTime: CMTime?
    private(set) var isRecording = false
    private let queue = DispatchQueue(label: "com.tobey.recorder.writer")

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

        // 以目前螢幕邏輯解析度為錄影尺寸 (上限 1080 寬, 省空間)
        let scale = UIScreen.main.scale
        var width = Int(UIScreen.main.bounds.width * scale)
        var height = Int(UIScreen.main.bounds.height * scale)
        if width > 1080 {
            height = height * 1080 / width
            width = 1080
        }
        width -= width % 2
        height -= height % 2

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tobey-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)

        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else {
            completion(RecorderError.writerSetupFailed); return
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 6_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { completion(RecorderError.writerSetupFailed); return }
        writer.add(videoInput)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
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
        self.startTime = nil
        self.isRecording = true

        RPScreenRecorder.shared().isMicrophoneEnabled = false
        RPScreenRecorder.shared().startCapture { [weak self] sampleBuffer, sampleType, error in
            guard let self = self else { return }
            if let error = error {
                // 系統中止 (例如使用者從控制中心停掉) — 讓下一次 stop 能正常收尾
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

    private func handleSample(_ sampleBuffer: CMSampleBuffer, type: RPSampleBufferType) {
        guard let writer = writer else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        switch type {
        case .video:
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            if writer.status == .unknown {
                writer.startWriting()
                writer.startSession(atSourceTime: pts)
                startTime = pts
            }
            guard writer.status == .writing,
                  let input = videoInput, input.isReadyForMoreMediaData,
                  let adaptor = pixelAdaptor else { return }
            adaptor.append(pixelBuffer, withPresentationTime: pts)

        case .audioApp:
            guard writer.status == .writing,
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
            guard let self = self, let writer = self.writer else {
                completion(nil, RecorderError.notRecording); return
            }
            self.queue.async {
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                writer.finishWriting {
                    let path = writer.status == .completed ? writer.outputURL.path : nil
                    self.writer = nil
                    self.videoInput = nil
                    self.audioInput = nil
                    self.pixelAdaptor = nil
                    self.startTime = nil
                    DispatchQueue.main.async {
                        completion(path, path == nil ? RecorderError.writerSetupFailed : nil)
                    }
                }
            }
        }
    }
}
