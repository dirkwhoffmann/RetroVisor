// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import Carbon.HIToolbox

/* A system-wide keyboard shortcut. The action is called on the main thread, even
 * if another application is active. In contrast to global event monitors, hot keys
 * don't require any special permission. The Carbon function used here is still the
 * only official way to register them.
 */

@MainActor
final class HotKey: Loggable {

    nonisolated static let logging: Bool = false

    // Identifies the hot keys of this application ('RVsr')
    private static let signature: OSType = 0x52567372

    // All registered hot keys, sorted by their id
    private static var hotKeys: [UInt32: HotKey] = [:]
    private static var handlerInstalled = false

    private let action: () -> Void
    private var reference: EventHotKeyRef?

    // Registers a hot key. The key code denotes a position on the keyboard.
    @discardableResult
    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {

        self.action = action
        Self.installHandler()

        let id = UInt32(Self.hotKeys.count + 1)
        let status = RegisterEventHotKey(UInt32(keyCode),
                                         UInt32(modifiers),
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetEventDispatcherTarget(),
                                         0,
                                         &reference)
        if status != noErr {

            log("Failed to register the hot key (\(status))", .warning)
            return nil
        }
        Self.hotKeys[id] = self
    }

    private static func installHandler() {

        if handlerInstalled { return }
        handlerInstalled = true

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))

        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in

            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            if status != noErr { return status }

            let (signature, id) = (hotKeyID.signature, hotKeyID.id)

            // Carbon delivers events on the main thread
            return MainActor.assumeIsolated {

                guard signature == HotKey.signature, let hotKey = HotKey.hotKeys[id] else {
                    return OSStatus(eventNotHandledErr)
                }
                hotKey.action()
                return noErr
            }

        }, 1, &spec, nil, nil)
    }
}
