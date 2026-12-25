// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import Cocoa
import Carbon.HIToolbox

@MainActor
var app: AppDelegate { NSApp.delegate as! AppDelegate }

@main @MainActor
class AppDelegate: NSObject, NSApplicationDelegate {

    // Gateway to ScreenCaptureKit
    var streamer = Streamer()

    // Gateway to AVAssetWriter
    var recorder = Recorder()

    // Menu bar status item
    var statusItem: NSStatusItem?

    var windowController: WindowController? {
        return NSApplication.shared.windows.lazy.compactMap { $0.windowController as? WindowController }.first
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {

        windowController?.leaveFillScreen()
        windowController?.unfreeze()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {

        windowController?.unfreeze()
    }

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        
        Task {

            if await Streamer.canRecord {

                showEffectWindow()

            } else {

                showPermissionWindow()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {

        // Entering or leaving full screen mode takes the effect window out briefly
        guard let window = windowController?.window else { return true }
        return !window.isVisible && !window.isMiniaturized
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {

        UserSettings.save()

        // Complete the video file first if a recording is in progress
        let wait = recorder.finish { NSApp.reply(toApplicationShouldTerminate: true) }
        return wait ? .terminateLater : .terminateNow
    }

    func showRecorderAlert(error: Error) {

        let alert = NSAlert()
        alert.messageText = "The recording has failed"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")

        // Show the alert on top of other applications in full screen mode
        if windowController?.fillsScreen == true {
            alert.window.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]
        }
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func showEffectWindow() {

        let sb = NSStoryboard(name: "Main", bundle: nil)
        if let wc = sb.instantiateController(withIdentifier: "EffectWindow") as? NSWindowController {
            createStatusBarMenu()
            registerHotKeys()
            wc.window?.setContentSize(NSSize(width: 800, height: 600))
            wc.window?.center()
            wc.showWindow(self)
        }
    }

    func registerHotKeys() {

        // Control-Option-Command-F toggles full screen mode (also shown in the menu)
        HotKey(keyCode: kVK_ANSI_F, modifiers: controlKey | optionKey | cmdKey) { [weak self] in
            self?.windowController?.toggleFillScreen()
        }
    }

    func showPermissionWindow() {

        let sb = NSStoryboard(name: "Main", bundle: nil)
        if let wc = sb.instantiateController(withIdentifier: "PermissionWindow") as? NSWindowController {
            wc.showWindow(self)
        }
    }

    // The settings window if it is open
    var preferencesPanel: PreferencesPanel? {
        return NSApp.windows.lazy.compactMap { $0 as? PreferencesPanel }.first { $0.isVisible || $0.isMiniaturized }
    }

    @IBAction func showPreferencesWindow(_ sender: Any?) {

        // Reuse the window if it is already open
        if let panel = preferencesPanel {

            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let storyboard = NSStoryboard(name: "Main", bundle: nil)
        if let wc = storyboard.instantiateController(withIdentifier: "PreferencesWindowController") as? NSWindowController {

            wc.window?.level = .floating
            (wc.window as? PreferencesPanel)?.joinsFullScreen = windowController?.fillsScreen == true
            wc.showWindow(self)
            wc.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

extension Bundle {

    var appName: String {
        object(forInfoDictionaryKey: "CFBundleName") as? String ?? "App"
    }
}
