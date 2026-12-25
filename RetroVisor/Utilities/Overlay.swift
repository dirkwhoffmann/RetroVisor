// -----------------------------------------------------------------------------
// This file is part of RetroVisor
//
// Copyright (C) Dirk W. Hoffmann. www.dirkwhoffmann.de
// Licensed under the GNU General Public License v3
//
// See https://www.gnu.org for license information
// -----------------------------------------------------------------------------

import AppKit

/* The Overlay class allows the client to superimpose a window with a large,
 * clickable icon. It is used to display the large pause icon shown when the
 * capture stream ends or is terminated.
 */
@MainActor
final class Overlay {

    private weak var window: NSWindow?
    private var overlayContainer: NSView?
    private var clickHandler: (() -> Void)?

    init(window: NSWindow, image: NSImage, clickHandler: (() -> Void)? = nil) {

        self.window = window
        self.clickHandler = clickHandler

        showOverlay(image: image)
    }

    convenience init(window: NSWindow, iconName: String, clickHandler: (() -> Void)? = nil) {

        let image = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)!
        self.init(window: window, image: image, clickHandler: clickHandler)
    }

    private func showOverlay(image: NSImage) {

        guard let contentView = window?.contentView else { return }

        // Full-size semi-transparent background container
        let container = NSView(frame: contentView.bounds)
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor

        // Icon
        let imageView = ClickableImageView()
        imageView.image = image
        imageView.contentTintColor = .white.withAlphaComponent(0.6)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.clickHandler = { [weak self] in
            self?.removeOverlay()
            self?.clickHandler?()
        }

        container.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        // Resize icon dynamically when window resizes
        imageView.sizeUpdateHandler = { [weak imageView, weak container] in
            guard let container = container else { return }
            let minSide = min(container.bounds.width, container.bounds.height)
            imageView?.symbolConfiguration = .init(pointSize: minSide / 2, weight: .regular)
        }
        imageView.sizeUpdateHandler?()

        contentView.addSubview(container, positioned: .above, relativeTo: nil)
        overlayContainer = container
    }

    private func removeOverlay() {

        overlayContainer?.removeFromSuperview()
        overlayContainer = nil
    }
}

/* The Hint class superimposes a window with a short message that disappears on
 * its own.
 */
@MainActor
final class Hint {

    private let view = NSView()

    init(window: NSWindow, text: String, seconds: Double = 3.0) {

        guard let contentView = window.contentView else { return }

        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        view.layer?.cornerRadius = 12
        view.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 20, weight: .medium)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(label)
        contentView.addSubview(view, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            view.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])

        Task { [weak self] in

            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let view = self?.view else { return }

            await NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.5
                view.animator().alphaValue = 0
            }
            self?.remove()
        }
    }

    func remove() {

        view.removeFromSuperview()
    }
}

private final class ClickableImageView: NSImageView {

    var clickHandler: (() -> Void)?
    var sizeUpdateHandler: (() -> Void)?

    override func layout() {

        super.layout()
        sizeUpdateHandler?()
    }

    override func mouseDown(with event: NSEvent) {

        clickHandler?()
    }
}
