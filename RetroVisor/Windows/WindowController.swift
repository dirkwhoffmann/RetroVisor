// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import Cocoa
import ScreenCaptureKit

@MainActor
class WindowController: NSWindowController, Loggable {

    var viewController: ViewController? { return self.contentViewController as? ViewController }
    var effectWindow: EffectWindow? { return window as? EffectWindow }
    var metalView: MetalView? { return viewController?.metalView }

    // Enables debug output to the console
    nonisolated static let logging: Bool = false

    // Icon bar containing the recorder icon
    var accessory: IconBarViewController?

    // Video source and sink
    var recorder: Recorder { return app.recorder }
    var streamer: Streamer { return app.streamer }

    // Indicates if the window is passive (click-through state)
    var isFrozen: Bool { return window?.ignoresMouseEvents ?? false }

    // Indicates if the window is invisible (but still active)
    var invisible: Bool = false {
        didSet {
            if invisible {
                window?.isOpaque = false
                window?.backgroundColor = .clear
                window?.isMovable = false
                window?.alphaValue = 0.0
            } else {
                window?.isOpaque = true
                window?.isMovable = true
                window?.alphaValue = 1.0
            }
        }
    }

    override func windowDidLoad() {

        print("windowDidLoad")
        super.windowDidLoad()

        let window = self.window as! EffectWindow

        // Setup the window
        window.hasShadow = true
        window.level = .floating
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.trackingDelegate = self
        window.makeKeyAndOrderFront(nil)
        unfreeze()

        // Setup the streamer
        streamer.delegate = self
        streamer.window = effectWindow

        // Setup the recorder
        recorder.delegate = self

        // Launch the streamer
        streamer.enqueue(.start)
    }

    // Tells the Metal view how many screen pixels the window covers
    func updateOutputSize() {

        guard let window = window else { return }

        metalView?.dstSize = MTLSize(width: window.scaleFactor * Int(window.frame.width),
                                     height: window.scaleFactor * Int(window.frame.height),
                                     depth: 1)
    }

    func showPermissionAlert() {

        let alert = NSAlert()
        alert.messageText = "Screen Recording Permission Required"
        alert.informativeText = """
        This app needs screen recording permission to capture content.
        Please enable it in System Settings › Privacy & Security › Screen Recording, then restart the app.
        """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func freeze() {

        let window = self.window as! TrackingWindow

        window.ignoresMouseEvents = true
        window.styleMask = [.titled, .nonactivatingPanel, .fullSizeContentView]

        Task { @MainActor [weak self] in

            // Wait one runloop cycle after styleMask change
            try? await Task.sleep(nanoseconds: 0)

            if let contentView = self?.window!.contentView {

                contentView.wantsLayer = true
                let layer = self!.window!.contentView!.layer!
                layer.borderWidth = 0
                layer.cornerRadius = 0
            }
        }
    }

    func unfreeze() {

        let window = self.window as! TrackingWindow

        window.ignoresMouseEvents = false
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable,
                            .nonactivatingPanel, .fullSizeContentView]

        Task { @MainActor [weak self] in

            // Wait one runloop cycle after styleMask change
            try? await Task.sleep(nanoseconds: 0)

            if let contentView = self?.window!.contentView {

                contentView.wantsLayer = true
                let layer = self!.window!.contentView!.layer!
                layer.borderColor = NSColor.systemBlue.cgColor
                layer.borderWidth = 2
                layer.cornerRadius = NSWindow.cornerRadius
            }
        }
    }
}

@MainActor
extension WindowController: TrackingWindowDelegate {

    func windowDidStartResize(_ window: TrackingWindow) {

        metalView!.intensity.target = 1.0
        metalView!.intensity.steps = 15
    }

    func windowDidStopResize(_ window: TrackingWindow) {

        metalView!.intensity.target = 0.0
        metalView!.intensity.steps = 15
        
        updateOutputSize()

        // metalView!.updateTextures(rect: window.frame)

        streamer.updateRects()
        streamer.relaunchIfNeeded()
    }

    func windowDidStartDrag(_ window: TrackingWindow) {

        metalView!.intensity.target = 1.0
        metalView!.intensity.steps = 25
    }

    func windowDidStopDrag(_ window: TrackingWindow) {

        metalView!.intensity.target = 0.0
        metalView!.intensity.steps = 25

        streamer.updateRects()
        streamer.relaunchIfNeeded()
    }

    func windowWasDoubleClicked(_ window: TrackingWindow) {

        freeze()
    }

    func windowDidChangeScreen(_ window: TrackingWindow) {

        updateOutputSize()
        streamer.enqueue(.start)
    }

    func windowDidChangeScale(_ window: TrackingWindow) {

        updateOutputSize()
        streamer.enqueue(.start)
    }
}

@MainActor
extension WindowController: StreamerDelegate {

    func textureRectDidChange(rect: CGRect?) {

        metalView?.textureRectDidChange(rect)
    }

    func captureRectDidChange(rect: CGRect?) {

    }

    func streamDidStop(error: Error?) {

        if let image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil) {
            effectWindow?.showPauseOverlay(image: image) {
                app.streamer.enqueue(.start)
            }
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {

        switch type {

        case .screen:

            guard let pixelBuffer = CMSampleBufferGetImageBuffer(buffer) else { return }
            let timeStamp = CMSampleBufferGetPresentationTimeStamp(buffer)

            Task { @MainActor [weak self] in
                                
                if let controller = self?.contentViewController as? ViewController {
                    
                    //self?.recorder.timestamp = timeStamp
                    controller.metalView.update(with: pixelBuffer, timeStamp: timeStamp)
                }
            }

        case .audio:

            Task { @MainActor [weak self] in

                self?.recorder.appendAudio(buffer: buffer)
            }

        default:
            break
        }
    }
}

extension WindowController: RecorderDelegate {

    func recorderDidStart() {

        app.updateStatusBarMenuIcon(recording: true)
    }

    func recorderDidStop() {

        app.updateStatusBarMenuIcon(recording: false)
    }
}
