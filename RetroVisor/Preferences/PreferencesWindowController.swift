// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import Cocoa

class PreferencesWindowController: NSWindowController {

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func show() {
        
        self.showWindow(nil)
        self.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/* The settings window. It is a panel, because macOS doesn't show other windows
 * on top of applications in full screen mode. Apart from this, it behaves like
 * a standard window.
 */
class PreferencesPanel: NSPanel {

    // Indicates if the window appears in the spaces of other applications
    var joinsFullScreen: Bool = false {

        didSet {

            if joinsFullScreen == oldValue { return }

            // Take the window out while it joins or leaves the other spaces
            let wasVisible = isVisible
            if wasVisible { orderOut(nil) }

            if joinsFullScreen {
                styleMask.insert(.nonactivatingPanel)
                collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]
            } else {
                styleMask.remove(.nonactivatingPanel)
                collectionBehavior = []
            }

            if wasVisible { orderFrontRegardless() }
        }
    }

    override func awakeFromNib() {

        super.awakeFromNib()
        MainActor.assumeIsolated {
            hidesOnDeactivate = false
            isExcludedFromWindowsMenu = false
        }
    }

    override var canBecomeMain: Bool { return isVisible }

    override func close() {

        UserSettings.save()
        super.close()
    }

    // Panels close when the user hits the escape key. Standard windows don't.
    override func cancelOperation(_ sender: Any?) { }
}
