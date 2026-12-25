// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import AppKit

class EffectWindow: TrackingWindow {

    // When the stream terminates, a large pause icon is drawn
    private var pauseOverlay: Overlay?

    // A short message that disappears on its own
    private var hint: Hint?

    // Set to true to display a REC icon in the upper right corner
    var onAir: Bool = false {

        didSet {
            if onAir != oldValue {

                log("onAir = \(onAir)")
                updateRecIcon()
            }
        }
    }

    func updateRecIcon() {

        // Without a title bar, accessing the accessories raises an exception
        if !styleMask.contains(.titled) { return }

        removeAccessory(ofType: IconBarViewController.self)
        if !onAir { return }

        let icons = [
            BarIcon(
                image: NSImage(named: "Recording")!,
                height: 20
            ) {
                self.log("Rec clicked")
            }
        ]

        let iconBar = IconBarViewController(icons: icons)
        addTitlebarAccessoryViewController(iconBar)
    }

    func showHint(_ text: String) {

        hideHint()
        hint = Hint(window: self, text: text)
    }

    func hideHint() {

        hint?.remove()
        hint = nil
    }

    func showPauseOverlay(image: NSImage, clickHandler: (() -> Void)? = nil) {

        pauseOverlay = Overlay(window: self, image: image) {
            clickHandler?()
        }
    }
}
