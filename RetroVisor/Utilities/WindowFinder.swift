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

    // Returns the frames of all candidates from front to back
    static func candidates() -> [NSRect] {

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]

        guard let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[CFString: Any]]
        else { return [] }

        // Only consider standard windows and windows that stay on top
        let layers = [NSWindow.Level.normal.rawValue, NSWindow.Level.floating.rawValue]

        return list.compactMap { info in

            guard let pid = info[kCGWindowOwnerPID] as? pid_t, pid != getpid(),
                  let layer = info[kCGWindowLayer] as? Int, layers.contains(layer),
                  let alpha = info[kCGWindowAlpha] as? Double, alpha > 0,
                  let bounds = info[kCGWindowBounds] as? NSDictionary,
                  var rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width >= minSize.width, rect.height >= minSize.height
            else { return nil }

            // The window server puts the origin in the upper left corner
            rect.origin.y = primary.frame.maxY - rect.maxY
            return rect
        }
    }

    /* Selects the window to snap to: the frontmost one below the center of the
     * area or, if there is none, the one with the largest overlap.
     */
    static func select(below area: NSRect, from candidates: [NSRect]) -> NSRect? {

        let center = NSPoint(x: area.midX, y: area.midY)
        if let hit = candidates.first(where: { $0.contains(center) }) { return hit }

        func overlap(_ rect: NSRect) -> CGFloat {

            let common = rect.intersection(area)
            return common.width * common.height
        }

        // In case of a tie, the frontmost window wins
        var best: NSRect?
        for rect in candidates where overlap(rect) > (best.map(overlap) ?? 0) { best = rect }
        return best
    }

    static func window(below area: NSRect) -> NSRect? {

        return select(below: area, from: candidates())
    }
}
