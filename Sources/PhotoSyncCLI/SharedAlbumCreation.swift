#if canImport(PhotosUI)
import AppKit
import Photos
import PhotosUI

/// Shows Photos' shared album creation sheet in a window and waits until it finishes.
/// Returns the identifier Photos reports for the new album, or nil if the user cancelled.
@available(macOS 27, *)
@MainActor
func createSharedAlbum() async throws -> String? {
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
    app.finishLaunching()
    app.activate()
    // Not app.run(): this runs as a main-actor job, and while one is running the main dispatch
    // queue can't drain, so PhotosUI's main-queue work never runs and the window stays blank.
    // Handling one event at a time and yielding between them gives the main queue its turns.
    while !delegate.finished {
        if let event = app.nextEvent(matching: .any, until: .now.addingTimeInterval(0.05), inMode: .default, dequeue: true) {
            app.sendEvent(event)
        }
        await Task.yield()
    }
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
    var finished = false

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
        finished = true
    }
}
#endif
