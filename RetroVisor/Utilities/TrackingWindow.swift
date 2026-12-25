// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import AppKit

/* TrackingWindow is a subclass of NSWindow that enhances the standard window
 * behavior by providing a more responsive delegation interface and improved
 * tracking capabilities. Key Features:
 *
 * 1. High-Frequency Movement Tracking
 *
 *    Unlike the default NSWindowDelegate method windowDidMove, which is called
 *    infrequently, `TrackingWindow` leverages mouse dragging events to track
 *    the window's position in near real-time. This is particularly useful when
 *    precise or continuous position updates are required.
 *
 * 2. Extended Delegate Protocol
 *
 *    TrackingWindow supports an extended delegate interface with additional
 *    callbacks such as windowDidStartDrag, windowDidDrag, and windowDidStopDrag,
 *    enabling fine-grained control and updates during window interaction.
 *
 * 3. Coordinate Conversion Utilities
 *
 *    The class provides helper methods for converting points between screen
 *    coordinates, window coordinates, and content view coordinates. These methods
 *    are useful for tasks such as mapping mouse positions or aligning UI elements.
 *
 * 4. Full Screen Overlay
 *
 *    The window can cover an entire screen, including the full screen spaces of
 *    other applications. macOS grants this to panels, only. Apart from this mode,
 *    the class behaves like a standard window.
 */

@MainActor
protocol TrackingWindowDelegate {

    func windowDidStartDrag(_ window: TrackingWindow)
    func windowDidDrag(_ window: TrackingWindow, frame: NSRect)
    func windowDidStopDrag(_ window: TrackingWindow)
    func windowDidStartResize(_ window: TrackingWindow)
    func windowDidResize(_ window: TrackingWindow, frame: NSRect)
    func windowDidMove(_ window: TrackingWindow, frame: NSRect)
    func windowDidStopResize(_ window: TrackingWindow)
    func windowWasDoubleClicked(_ window: TrackingWindow)
    func windowDidChangeScreen(_ window: TrackingWindow)
    func windowDidChangeScale(_ window: TrackingWindow)
}

extension TrackingWindowDelegate {

    func windowDidStartDrag(_ window: TrackingWindow) {}
    func windowDidDrag(_ window: TrackingWindow, frame: NSRect) {}
    func windowDidStopDrag(_ window: TrackingWindow) {}
    func windowDidStartResize(_ window: TrackingWindow) {}
    func windowDidResize(_ window: TrackingWindow, frame: NSRect) {}
    func windowDidMove(_ window: TrackingWindow, frame: NSRect) {}
    func windowDidStopResize(_ window: TrackingWindow) {}
    func windowWasDoubleClicked(_ window: TrackingWindow) {}
    func windowDidChangeScreen(_ window: TrackingWindow) {}
    func windowDidChangeScale(_ window: TrackingWindow) {}
}

@MainActor
class TrackingWindow: NSPanel, Loggable {

    // The window delegate
    var trackingDelegate: TrackingWindowDelegate?

    // Enables window dragging by clicking anywhere inside the window
    var dragAnywhere: Bool = true

    // Indicates if the window covers the entire screen
    var fillsScreen: Bool = false

    // Enables debug output to the console
    nonisolated static let logging: Bool = false

    // The live-tracked window position (updated more frequently than `frame`)
    private var trackedFrame: NSRect = .zero

    var liveFrame: NSRect {

        var result = trackedFrame
        if let screen = self.screen, !fillsScreen {
            result.origin.y = min(result.origin.y, screen.visibleFrame.maxY - result.height)
        }
        return result
    }

    var screenCoordinates: CGRect {

        guard let screenFrame = screen?.frame else { return .zero }
        let windowFrame = liveFrame

        return CGRect(
            x: windowFrame.origin.x,
            y: screenFrame.height - windowFrame.origin.y - windowFrame.height,
            width: windowFrame.width,
            height: windowFrame.height
        )
    }

    // Indicates if a drag operation is ongoing
    private(set) var isDragging: Bool = false

    // Indicates if a resize operation is ongoing
    private(set) var isResizing: Bool = false

    // Remembers the mouse button state
    private(set) var leftMouseDown: Bool = false

    // Window position at the beginning of a drag or resize event
    private(set) var initialWindowOrigin: NSPoint?

    // Mouse position at the beginning of a drag or resize event
    private(set) var initialMouseLocationAbs : NSPoint?
    private(set) var initialMouseLocationRel : NSPoint?
    private(set) var initialMouseLocationNrm : NSPoint?

    // Timer to determine the end of a resize operation
    private var resizeDebounceTimer: Timer?


    //
    // Functions
    //

    override func awakeFromNib() {

        super.awakeFromNib()
        Task { @MainActor in

            delegate = self

            // Catch up on movements that happened before the delegate was set
            trackedFrame = frame
        }
    }

    override var canBecomeMain: Bool { !fillsScreen && isVisible }
    override var canBecomeKey: Bool { !fillsScreen && super.canBecomeKey }

    // By default, this function clicks the green button, which has a different purpose
    override func performZoom(_ sender: Any?) { zoom(sender) }

    // Panels close when the user hits the escape key. Standard windows don't.
    override func cancelOperation(_ sender: Any?) { }

    // Permits the window to cover the menu bar when it fills the screen
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {

        return fillsScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    
    private func recordLocations() {

        // Get the window origin
        initialWindowOrigin = frame.origin

        // Get mouse location in screen coordinates
        initialMouseLocationAbs = NSEvent.mouseLocation

        // Convert to window coordinates with the origin at the bottom-left
        initialMouseLocationRel = self.convertPoint(fromScreen: initialMouseLocationAbs!)

        // Normalize the coordinate
        initialMouseLocationNrm = NSPoint(x: initialMouseLocationRel!.x / frame.width,
                                          y: initialMouseLocationRel!.y / frame.height)

    }

    /* Checks if the system resizes the window when it is dragged at this point.
     * There is no official way to find out. The values have been measured: The
     * system uses a small stripe along the edges and a triangle in the corners.
     */
    private func isOnBorder(_ point: NSPoint) -> Bool {

        if !styleMask.contains(.resizable) { return false }

        let dx = min(point.x, frame.width - point.x)
        let dy = min(point.y, frame.height - point.y)
        return dx < 4 || dy < 4 || dx + dy < 22
    }

    override func sendEvent(_ event: NSEvent) {

        super.sendEvent(event)

        switch event.type {

        case .leftMouseDown:

            leftMouseDown = true

            if event.clickCount == 2 {

               log("windowWasDoubleClicked(\(self))")
                trackingDelegate?.windowWasDoubleClicked(self)

            } else if isOnBorder(event.locationInWindow) {

                // Leave this click to the system, which resizes the window
                leftMouseDown = false

            } else {

                // Record the window's origin and the mouse coordinate
                recordLocations()

                // Perform a drag operation in 'dragAnywhere' mode
                if (dragAnywhere) { self.performDrag(with: event) }
            }

        case .leftMouseDragged:

            if !leftMouseDown { break }

            if !isDragging {

                isDragging = true
                log("windowDidStartDrag(\(self))")
                trackingDelegate?.windowDidStartDrag(self)
            }

            if let initialLocation = initialMouseLocationAbs,
               let initialOrigin = initialWindowOrigin {

                // Determine the new origin
                let location = NSEvent.mouseLocation
                var newOrigin = NSPoint(x: initialOrigin.x + location.x - initialLocation.x,
                                        y: initialOrigin.y + location.y - initialLocation.y)

                // Snap to pixel grid (optional)
                newOrigin.x = floor(newOrigin.x) // round?
                newOrigin.y = floor(newOrigin.y) // round?

                if newOrigin != trackedFrame.origin {

                    trackedFrame = NSRect(origin: newOrigin, size: self.frame.size)
                    log("windowDidDrag(\(self), frame: \(liveFrame))")
                    trackingDelegate?.windowDidDrag(self, frame: liveFrame)
                }
            }

        case .leftMouseUp:

            leftMouseDown = false

            if isDragging {

                isDragging = false
                log("windowDidStopDrag(\(self))")
                trackingDelegate?.windowDidStopDrag(self)
            }

        default:
            break;
        }
    }

    // Moves the window without reporting a resize operation
    func follow(_ frameRect: NSRect) {

        super.setFrame(frameRect, display: true)
        trackedFrame = frame
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {

        super.setFrame(frameRect, display: flag)

        // Called frequently during live resizing
        if !isResizing {

            isResizing = true
            log("windowDidStartResize(\(self))")
            trackingDelegate?.windowDidStartResize(self)
        }

        // Reset timer to detect resize end
        resizeDebounceTimer?.invalidate()
        resizeDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
            
            Task { @MainActor in
                
                guard let self = self else { return }
                
                self.isResizing = false
                self.log("windowDidStopResize(\(self))")
                self.trackingDelegate?.windowDidStopResize(self)
            }
        }

        if (isResizing) {

            recordLocations()
            trackedFrame = frame
        }
    }
}

extension TrackingWindow : NSWindowDelegate {

    func windowDidResize(_ notification: Notification) {

        trackedFrame = frame
        log("windowDidResize(\(self))")
        trackingDelegate?.windowDidResize(self, frame: trackedFrame)
    }

    func windowDidMove(_ notification: Notification) {

        trackedFrame = frame
        log("windowDidMove(\(self))")
        trackingDelegate?.windowDidMove(self, frame: trackedFrame)
    }

    func windowDidChangeScreen(_ notification: Notification) {

        trackedFrame = frame
        log("windowDidChangeScreen(\(self))")
        trackingDelegate?.windowDidChangeScreen(self)
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {

        // Ignore color space changes
        let key = NSWindow.oldScaleFactorUserInfoKey
        if notification.userInfo?[key] as? CGFloat == backingScaleFactor { return }

        trackedFrame = frame
        log("windowDidChangeScale(\(self))")
        trackingDelegate?.windowDidChangeScale(self)
    }
}
