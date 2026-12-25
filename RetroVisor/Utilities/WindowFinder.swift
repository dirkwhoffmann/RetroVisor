// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import AppKit

/* Finds the window of another application that lies below a given area.
 *
 * The information comes from the window server. Reading the position and the
 * size of a window requires no permission.
 */
@MainActor
enum WindowFinder {

    // Smaller windows are ignored (e.g., tooltips and badges)
    static let minSize = NSSize(width: 100, height: 100)

    // Only consider standard windows and windows that stay on top
    static let layers = [NSWindow.Level.normal.rawValue, NSWindow.Level.floating.rawValue]

    // A window of another application
    struct Candidate: Equatable {

        let id: CGWindowID
        let frame: NSRect
        let isOnScreen: Bool
    }

    // Translates an entry of the window server's list
    private static func candidate(_ info: [CFString: Any]) -> Candidate? {

        guard let primary = NSScreen.screens.first,
              let id = info[kCGWindowNumber] as? CGWindowID,
              let bounds = info[kCGWindowBounds] as? NSDictionary,
              var rect = CGRect(dictionaryRepresentation: bounds)
        else { return nil }

        // The window server puts the origin in the upper left corner
        rect.origin.y = primary.frame.maxY - rect.maxY
        return Candidate(id: id, frame: rect, isOnScreen: info[kCGWindowIsOnscreen] as? Bool ?? false)
    }

    // Returns all windows that can be snapped to from front to back
    static func candidates() -> [Candidate] {

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[CFString: Any]] ?? []

        return list.compactMap { info in

            guard let pid = info[kCGWindowOwnerPID] as? pid_t, pid != getpid(),
                  let layer = info[kCGWindowLayer] as? Int, layers.contains(layer),
                  let alpha = info[kCGWindowAlpha] as? Double, alpha > 0,
                  let window = candidate(info),
                  window.frame.width >= minSize.width, window.frame.height >= minSize.height
            else { return nil }

            return window
        }
    }

    // Returns the current state of a window or nil if the window is gone
    static func window(id: CGWindowID) -> Candidate? {

        // In contrast to CGWindowListCopyWindowInfo, this function also reports
        // windows that are hidden or minimized
        var value = UnsafeRawPointer(bitPattern: UInt(id))
        guard let ids = CFArrayCreate(nil, &value, 1, nil),
              let list = CGWindowListCreateDescriptionFromArray(ids) as? [[CFString: Any]]
        else { return nil }

        return list.first.flatMap(candidate)
    }

    /* Selects the window to snap to: the frontmost one below the center of the
     * area or, if there is none, the one with the largest overlap.
     */
    static func select(below area: NSRect, from candidates: [Candidate]) -> Candidate? {

        let center = NSPoint(x: area.midX, y: area.midY)
        if let hit = candidates.first(where: { $0.frame.contains(center) }) { return hit }

        func overlap(_ window: Candidate) -> CGFloat {

            let common = window.frame.intersection(area)
            return common.width * common.height
        }

        // In case of a tie, the frontmost window wins
        var best: Candidate?
        for window in candidates where overlap(window) > (best.map(overlap) ?? 0) { best = window }
        return best
    }

    static func window(below area: NSRect) -> Candidate? {

        return select(below: area, from: candidates())
    }
}
