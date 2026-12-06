#if canImport(PhotosUI)
import AppKit
import Photos
import PhotosUI

/// Shows Photos' shared album creation sheet in a window and blocks until it finishes.
/// Returns the identifier Photos reports for the new album, or nil if the user cancelled.
@available(macOS 27, *)
@MainActor
func createSharedAlbum() throws -> String? {
    let app = NSApplication.shared
    // A command-line process has no Dock icon or menu bar by default, so it can't bring a window forward.
    app.setActivationPolicy(.regular)
    defer { app.setActivationPolicy(.accessory) }

    let controller = PHSharedAlbumCreationViewController(
        configuration: PHSharedAlbumCreationConfiguration(photoLibrary: .shared())
    )
    let delegate = SharedAlbumCreationDelegate()
    controller.delegate = delegate
    let window = NSWindow(contentViewController: controller)
    window.title = "New Shared Album"
    window.delegate = delegate
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate()
    app.run() // returns once the delegate stops the app
    window.delegate = nil
    window.close()

    if let error = delegate.error {
        throw error
    }
    return controller.creationResult?.albumIdentifier
}

@available(macOS 27, *)
// The delegate protocol isn't annotated @MainActor, but the view controller calls it on the main thread.
@MainActor
private final class SharedAlbumCreationDelegate: NSObject, @preconcurrency PHSharedAlbumCreationViewController.Delegate, NSWindowDelegate {
    var error: Error?

    func sharedAlbumCreationViewController(
        _ creationViewController: PHSharedAlbumCreationViewController, didCompleteWithError error: Error?
    ) {
        self.error = error
        stop()
    }

    // Closing the window without finishing counts as cancelling.
    func windowWillClose(_ notification: Notification) {
        stop()
    }

    private func stop() {
        NSApp.stop(nil)
        // stop(_:) only takes effect after the run loop handles another event, so post one.
        if let event = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0
        ) {
            NSApp.postEvent(event, atStart: true)
        }
    }
}
#endif
