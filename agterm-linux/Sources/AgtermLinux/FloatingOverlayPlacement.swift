import CGtk
import agtermCore

@MainActor
extension AppController {
    func floatingOverlayHost(for session: Session, pane: OverlayPane?) -> OpaquePointer {
        switch pane {
        case .left: return primaryPaneHosts[session.id] ?? deck
        case .right: return splitPaneHosts[session.id] ?? deck
        case nil: return deck
        }
    }

    func removeFloatingOverlayFrame(_ frame: OpaquePointer) {
        guard let parent = gtk_widget_get_parent(W(frame)) else { return }
        gtk_overlay_remove_overlay(OpaquePointer(parent), W(frame))
    }

    func placeFloatingOverlayFrame(_ frame: OpaquePointer, for session: Session) -> OpaquePointer {
        let host = floatingOverlayHost(for: session, pane: session.hudTargetPane)
        if let parent = gtk_widget_get_parent(W(frame)) {
            // A live GtkGLArea must stay under its original host. syncOverlay recreates the HUD
            // surface when its target pane changes, before this geometry path runs.
            return OpaquePointer(parent)
        }
        gtk_overlay_add_overlay(host, W(frame))
        return host
    }

    /// False for a HUD.
    var floatingCoverShown: Bool {
        guard let session = presentedSession, session.overlaySizePercent != nil else { return false }
        return Self.floatingOverlayVisible(
            sessionID: session.id, activeID: session.id,
            overlayActive: session.coverOverlayVisible, zoomTarget: terminalZoom.target)
    }

    /// The deck page stays a pointer target: hover and drops still have to reach the covered session.
    func absorbPressesBesideFloatingOverlay(on stack: OpaquePointer) {
        let events = gtk_event_controller_legacy_new()
        gtk_event_controller_set_propagation_phase(events, GTK_PHASE_CAPTURE)
        connect(events, "event", unsafeBitCast(onCoveredPageEvent as @convention(c)
            (OpaquePointer?, OpaquePointer?, gpointer?) -> gboolean, to: GCallback.self))
        gtk_widget_add_controller(W(stack), events)
    }
}

private let onCoveredPageEvent: @MainActor @convention(c) (OpaquePointer?, OpaquePointer?, gpointer?) -> gboolean = { events, event, _ in
    // Releases pass, or a press made before the overlay opened would never end.
    guard [GDK_BUTTON_PRESS, GDK_TOUCH_BEGIN, GDK_SCROLL].contains(gdk_event_get_event_type(event)) else { return 0 }
    return controllerForEventController(events)?.floatingCoverShown == true ? 1 : 0
}
