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

    // Indicates if the window covers the entire screen
    var fillsScreen: Bool { return effectWindow?.fillsScreen ?? false }

    // Window properties to restore when the window no longer fills the screen
    private var restoreFrame: NSRect = .zero
    private var restoreFrozen: Bool = false

    // The window that is followed by the effect window
    private var followed: WindowFinder.Candidate?
    private var followTimer: Timer?

    // Distances between the edges of the effect window and the followed window
    private var followMargins = NSEdgeInsets()

    // The last frame set by the follow mode
    private var followFrame: NSRect = .zero

    // Number of timer events since the followed window has moved
    private var followIdle: Int = 0

    // Indicates if the window follows another window
    var isFollowing: Bool { return followed != nil }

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

        // Setup the window (panels hide by default if another app gets active)
        window.hidesOnDeactivate = false
        window.isExcludedFromWindowsMenu = false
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

        // Restore the settings from the last session
        UserSettings.load()

        // Launch the streamer
        streamer.enqueue(.start)

        // Get informed when the screen layout changes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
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

    func toggleFillScreen() {

        if fillsScreen {
            leaveFillScreen()
        } else if window?.isMiniaturized == false {
            enterFillScreen()
        }
    }

    // Covers the entire screen, even if another app is in full screen mode
    func enterFillScreen() {

        guard let window = effectWindow, !window.fillsScreen else { return }
        guard let screen = window.screen ?? NSScreen.main else { return }

        restoreFrame = window.frame
        restoreFrozen = isFrozen

        // Take the window out while it joins the spaces of other applications
        window.orderOut(nil)

        // Hide the Dock icon. Otherwise, macOS doesn't show the menu of the status
        // bar item while another app is in full screen mode.
        NSApp.setActivationPolicy(.accessory)

        window.fillsScreen = true
        window.ignoresMouseEvents = true
        window.removeAccessory(ofType: IconBarViewController.self)
        window.styleMask = [.borderless, .nonactivatingPanel]
        window.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]
        window.hasShadow = false
        updateBorder()

        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()

        // The window lets all clicks through. Tell the user how to get back.
        window.showHint("Press ⌃⌥⌘F to leave full screen mode")

        // Keep the settings accessible
        app.preferencesPanel?.joinsFullScreen = true
    }

    func leaveFillScreen() {

        guard let window = effectWindow, window.fillsScreen else { return }

        window.hideHint()
        window.orderOut(nil)

        // Bring back the Dock icon
        NSApp.setActivationPolicy(.regular)

        window.fillsScreen = false
        window.collectionBehavior = []
        window.hasShadow = true
        if restoreFrozen { freeze() } else { unfreeze() }
        window.updateRecIcon()

        window.setFrame(restoreFrame, display: true)
        window.orderFrontRegardless()
        app.preferencesPanel?.joinsFullScreen = false
    }

    // Lets the green button fill the screen instead of zooming the window
    private func connectZoomButton() {

        let button = window?.standardWindowButton(.zoomButton)
        button?.target = self
        button?.action = #selector(zoomButtonAction(_:))
    }

    @objc private func zoomButtonAction(_ sender: Any?) {

        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {

            window?.zoom(sender)

        } else {

            // Wait until the click has been processed, because the button disappears
            Task { enterFillScreen() }
        }
    }

    // Indicates if the window can be moved over another window
    var canSnap: Bool { return !fillsScreen && window?.isMiniaturized == false }

    // Covers the followed window or the window below the effect window (experimental)
    func snapToWindow() -> Bool {

        guard canSnap, let window = effectWindow else { return false }

        if let old = followed, let new = WindowFinder.window(id: old.id), new.isOnScreen {

            window.setFrame(new.frame, display: true)
            followed = new
            return true
        }

        guard let target = WindowFinder.window(below: window.frame) else { return false }
        window.setFrame(target.frame, display: true)
        return true
    }

    // Locks to the window below the effect window and follows it (experimental)
    func startFollowing() -> Bool {

        guard canSnap, let window = effectWindow else { return false }
        guard let target = WindowFinder.window(below: window.frame) else { return false }

        stopFollowing()
        followed = target
        measureMargins()

        // Check frequently to stay close to the window while it is dragged
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        followTimer = timer
        return true
    }

    func stopFollowing() {

        followTimer?.invalidate()
        followTimer = nil
        followed = nil
        followIdle = 0
    }

    // Records the current position relative to the followed window
    private func measureMargins() {

        guard let frame = effectWindow?.frame, let target = followed?.frame else { return }

        followMargins = NSEdgeInsets(top: target.maxY - frame.maxY, left: frame.minX - target.minX,
                                     bottom: frame.minY - target.minY, right: target.maxX - frame.maxX)
        followFrame = frame
    }

    // Adapts to the current position and size of the followed window
    private func follow() {

        guard let window = effectWindow, let old = followed else { return }

        // Finish up when the window has come to rest
        followIdle += 1
        if followIdle == 25 {

            updateOutputSize()
            streamer.updateRects()
            streamer.relaunchIfNeeded()
        }

        // From then on, check less often
        if followIdle > 25 && followIdle % 4 != 0 { return }

        // Pause while the effect window is somewhere else
        if !canSnap || !window.isOnActiveSpace { return }

        // Stop if the window has been closed
        guard let new = WindowFinder.window(id: old.id) else { stopFollowing(); return }

        // Pause while the window is hidden or minimized
        if !new.isOnScreen { return }

        if new.frame != old.frame {

            // Keep the new position if the user has moved or resized the effect window
            if window.frame != followFrame { measureMargins() }

            // Keep the distances to all edges, but don't get too small
            let margins = followMargins
            let width = max(new.frame.width - margins.left - margins.right, WindowFinder.minSize.width)
            let height = max(new.frame.height - margins.top - margins.bottom, WindowFinder.minSize.height)

            window.follow(NSRect(x: new.frame.minX + margins.left,
                                 y: new.frame.maxY - margins.top - height,
                                 width: width, height: height))

            followed = new
            followFrame = window.frame
            followIdle = 0
        }
    }

    @objc func screenParametersDidChange(_ notification: Notification) {

        guard let window = effectWindow, window.fillsScreen else { return }

        // Adapt to the new screen size
        if let screen = window.screen ?? NSScreen.main, window.frame != screen.frame {
            window.setFrame(screen.frame, display: true)
        }
    }

    // Draws a blue border around the window if it can be moved
    private func updateBorder() {

        guard let contentView = window?.contentView else { return }

        contentView.wantsLayer = true
        contentView.layer?.borderColor = NSColor.systemBlue.cgColor
        contentView.layer?.borderWidth = isFrozen ? 0 : 2
        contentView.layer?.cornerRadius = isFrozen ? 0 : NSWindow.cornerRadius
    }

    func freeze() {

        if fillsScreen { return }

        let window = self.window as! TrackingWindow

        window.ignoresMouseEvents = true
        window.styleMask = [.titled, .fullSizeContentView]

        Task { @MainActor [weak self] in

            // Wait one runloop cycle after styleMask change
            try? await Task.sleep(nanoseconds: 0)

            self?.updateBorder()
        }
    }

    func unfreeze() {

        if fillsScreen { return }

        let window = self.window as! TrackingWindow

        window.ignoresMouseEvents = false
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable,
                            .fullSizeContentView]
        connectZoomButton()

        Task { @MainActor [weak self] in

            // Wait one runloop cycle after styleMask change
            try? await Task.sleep(nanoseconds: 0)

            self?.updateBorder()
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

        // Don't cover the screen with a still image that can't be clicked
        leaveFillScreen()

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

    func recorderDidFail(error: Error) {

        // Don't block the video stream that has triggered this call
        Task { app.showRecorderAlert(error: error) }
    }
}
