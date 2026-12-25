// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import AVFoundation
import ScreenCaptureKit

enum RecorderCommand {
    
    case start(url: URL, width: Int, height: Int, countdown: Int)
    case stop
}

@MainActor
protocol RecorderDelegate: AnyObject {

    func recorderDidStart()
    func recorderDidStop()
    func recorderDidFail(error: Error)
}

enum RecorderError: LocalizedError {

    case unsupportedVideoSettings
    case unsupportedAudioSettings
    case cannotWrite

    var errorDescription: String? {

        switch self {
        case .unsupportedVideoSettings: return
            "The selected video settings can't be combined. ProRes requires the MOV format and supports neither a custom bit rate nor a custom quality."
        case .unsupportedAudioSettings: return
            "The selected audio settings can't be combined. Please try a different sample rate or bit rate."
        case .cannotWrite: return
            "The video file can't be written."
        }
    }
}

@MainActor
class Recorder: Loggable {

    // Enables debug output to the console
    nonisolated static let logging: Bool = false

    // Event receiver
    var delegate: RecorderDelegate?

    // Recorder settings
    var settings = RecorderSettings.Preset.systemDefault.settings

    // Command queue for controlling the recorder
    private let commands = AtomicQueue<RecorderCommand>()
    
    // The current recording state
    private(set) var recording: Bool = false

    // Number of video files that are still being completed
    private var unfinished: Int = 0

    // Called when all video files have been completed
    private var finishHandler: (() -> Void)?

    // The current frame number
    private(set) var frame: Int = 0

    // Counts the number of frame errors (dropped frame etc.)
    private(set) var frameErrors: Int = 0

    // Frame counter to skip initial frames after recording starts
    private var countdown: Int?

    private var url: URL?
    private var width: Int = 0
    private var height: Int = 0
    
    // AVWriter
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    
    /* Inserts a command into the command queue
     */
    func enqueue(_ cmd: RecorderCommand) {
            
        commands.push(cmd)
    }
    
    /* Appends a video frame and control the recorder state
     */
    func appendVideo(texture: MTLTexture?, timestamp: CMTime?) {
        
        // Update the recording icon
        app.windowController?.effectWindow?.onAir = recording

        // We cannot record without a texture and a timestamp
        guard let texture = texture else { return }
        guard let timestamp = timestamp else { return }

        // Process pending commands
        for cmd in commands.popAll() {
            
            log("Frame \(frame): Processing command \(cmd)")
            switch cmd {
                
            case .start(let url, let width, let height, let countdown):
                
                if recording {
                    
                    log("Frame \(frame): Cannot start a running recorder.", .warning)
                    continue
                }
                
                self.url = url
                self.width = width
                self.height = height
                self.countdown = countdown
                
            case .stop:
                
                if !recording {
                    
                    log("Frame \(frame): Cannot stop a stopped recorder.", .warning)
                    continue
                }
                
                stopRecording()
            }
        }
        
        // Handle countdown
        if let remaining = countdown {
            
            if remaining > 0 {
                countdown = remaining - 1
            } else {

                self.countdown = nil

                do {
                    try startRecording(to: url!, timestamp: timestamp)
                } catch {
                    log("Frame \(frame): Can't start recording: \(error)", .error)
                    delegate?.recorderDidFail(error: error)
                }
            }
        }

        // Exit if the recorder is in idle state
        if !recording { return }
        
        // Stop recording if the texture size did change
        if width != texture.width || height != texture.height {
            
            log("Frame \(frame): Rect has changed. Stopping the recorder...")
           enqueue(.stop)
            return
        }

        // Advance the frame counter
        frame += 1
        if frame & 63 == 0 { log("Recording frame \(frame)") }

        guard videoInput!.isReadyForMoreMediaData else {
            
            log("Frame \(frame): AVAssetWriter does not accept new input", .warning)
            frameErrors += 1
            return
        }

        guard let pixelBufferPool = pixelBufferAdaptor?.pixelBufferPool else {

            log("Frame \(frame): AVAssetWriter provides no pixelBufferPool.", .warning)
            frameErrors += 1
            return
        }

        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pixelBufferPool, &pixelBuffer)
 
        guard let pixelBuffer = pixelBuffer else {
            
            log("Frame \(frame): AVAssetWriter provides no pixel buffer", .warning)
            frameErrors += 1
            return
        }

        // Copy the Metal texture into the pixel buffer
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        texture.getBytes(CVPixelBufferGetBaseAddress(pixelBuffer)!,
                         bytesPerRow: bytesPerRow,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                         mipmapLevel: 0)
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        // Append the pixel buffer to the video
        if !pixelBufferAdaptor!.append(pixelBuffer, withPresentationTime: timestamp) {

            log("Frame \(frame): Failed to record frame", .warning)
            frameErrors += 1

            // Give up if the file can't be written any more (e.g., if the disk is full)
            if assetWriter?.status == .failed {

                let error = assetWriter?.error ?? RecorderError.cannotWrite
                stopRecording()
                delegate?.recorderDidFail(error: error)
            }
        }
    }

    func appendAudio(buffer: CMSampleBuffer) {

        if !recording { return }
        
        if audioInput?.isReadyForMoreMediaData == true {
            audioInput!.append(buffer)
        }
    }
    
    private func startRecording(to url: URL, timestamp: CMTime) throws {

        log("Frame \(frame): startRecording(\(url), \(timestamp))")
        
        assert(!recording)
        
        // Remove the file if it already exists
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }

        let assetWriter = try AVAssetWriter(outputURL: url,
                                            fileType: settings.videoType.avFileType)

        // Create settings
        var videoSettings = settings.makeVideoSettings()
        var audioSettings = settings.makeAudioSettings()

        // Add required parameters if not yet provided
        if videoSettings?[AVVideoWidthKey] == nil { videoSettings?[AVVideoWidthKey] = width }
        if audioSettings?[AVVideoHeightKey] == nil { videoSettings?[AVVideoHeightKey] = height }
        if audioSettings?[AVSampleRateKey] == nil { audioSettings?[AVSampleRateKey] = 44100 }

        log("Video settings:\n\(videoSettings?.prettify ?? "nil")")
        log("Audio settings:\n\(audioSettings?.prettify ?? "nil")")

        // Setup video input. Unsupported settings must be sorted out first, because
        // creating the input would crash the application.
        guard assetWriter.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            throw RecorderError.unsupportedVideoSettings
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard assetWriter.canAdd(videoInput) else { throw RecorderError.unsupportedVideoSettings }
        assetWriter.add(videoInput)

        // Setup audio input (if audio is recorded)
        var audioInput: AVAssetWriterInput?
        if let audioSettings = audioSettings {

            guard assetWriter.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
                throw RecorderError.unsupportedAudioSettings
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            guard assetWriter.canAdd(input) else { throw RecorderError.unsupportedAudioSettings }
            assetWriter.add(input)
            audioInput = input
        }

        // Create pixel buffer adaptor
        let pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
        )

        guard assetWriter.startWriting() else { throw assetWriter.error ?? RecorderError.cannotWrite }
        assetWriter.startSession(atSourceTime: timestamp)

        self.assetWriter = assetWriter
        self.videoInput = videoInput
        self.audioInput = audioInput
        self.pixelBufferAdaptor = pixelBufferAdaptor

        recording = true
        frame = 0
        frameErrors = 0

        delegate?.recorderDidStart()
    }

    private func stopRecording() {

        log("Frame \(frame): stopRecording")
        assert(recording)

        // Complete the file. Without this step, it can't be opened.
        if let writer = assetWriter, writer.status == .writing {

            unfinished += 1
            videoInput?.markAsFinished()
            audioInput?.markAsFinished()
            writer.finishWriting {

                // Use the run loop instead of a task, because the main queue may be
                // blocked while the application waits for its termination.
                RunLoop.main.perform(inModes: [.common, .modalPanel]) {

                    MainActor.assumeIsolated {

                        self.unfinished -= 1
                        if self.unfinished == 0 { self.finishHandler?(); self.finishHandler = nil }
                    }
                }
            }
        }

        log("\(frame) frames recorded with \(frameErrors) frame errors.", .info)
        recording = false
        frame = 0
        frameErrors = 0

        delegate?.recorderDidStop()
    }

    // Stops a running recording and calls the handler when all files are complete.
    // Returns false if there is nothing to wait for.
    func finish(handler: @escaping () -> Void) -> Bool {

        countdown = nil
        if recording { stopRecording() }
        if unfinished == 0 { return false }

        finishHandler = handler
        return true
    }
}
