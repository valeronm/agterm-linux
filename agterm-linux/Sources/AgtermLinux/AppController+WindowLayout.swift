import CGtk
import Foundation
import agtermCore

struct SettledLayout {
    struct Size: Equatable {
        let width: Int32
        let height: Int32

        init(of widget: OpaquePointer) {
            width = gtk_widget_get_width(W(widget))
            height = gtk_widget_get_height(W(widget))
        }
    }

    let sessionID: UUID
    /// Nil while one pane has the whole page.
    var splitExtent: Int32?
    var overlayHost: Size?
}

@MainActor
extension AppController {
    /// GtkWidget has no signal for its size. A resize requested from the frame clock's layout phase, once GTK's own
    /// handler has returned, is laid out before the same frame is painted; one requested during an allocation can be lost.
    func installWindowLayoutTracking() {
        connect(window, "realize", unsafeBitCast(onWindowRealized as @convention(c)
            (OpaquePointer?, gpointer?) -> Void, to: GCallback.self))
    }

    /// Runs on every layout pass, so it must be cheap when nothing changed.
    func windowDidLayOut() {
        sidebarRuntime.panel.fitHeight(self)
        for (id, surface) in terminalAskSurfaces {
            if let session = store.session(withID: id) { layoutTerminalAsk(surface, for: session) }
        }
        // Cleared under a zoom, so the first layout after it reapplies the split ratio and overlay size even at unchanged sizes.
        guard terminalZoom.target == nil, let session = presentedSession else {
            settledLayout = nil
            return
        }
        var layout = SettledLayout(sessionID: session.id)
        if session.isSplit, let paned = sessionPanes[session.id] { layout.splitExtent = splitExtent(session, paned: paned) }
        layout.overlayHost = floatingOverlayFrames[session.id].flatMap { gtk_widget_get_parent(W($0)) }
            .map { SettledLayout.Size(of: OpaquePointer($0)) }
        let previous = settledLayout?.sessionID == session.id ? settledLayout : nil
        settledLayout = layout
        if let extent = layout.splitExtent, extent != previous?.splitExtent { keepSplitRatio(session, extent: extent) }
        if layout.overlayHost != previous?.overlayHost { refreshFloatingOverlay(session.id) }
    }

    func splitExtent(_ session: Session, paned: OpaquePointer) -> Int32 {
        session.splitAxis == .topBottom ? gtk_widget_get_height(W(paned)) : gtk_widget_get_width(W(paned))
    }

    func panedPosition(_ ratio: Double, session id: UUID, extent: Int32) -> Int32 {
        Int32((panedFraction(ratio, session: id) * Double(extent)).rounded())
    }

    /// GtkPaned scales its divider from the last whole pixel, so the error grows with every resize.
    private func keepSplitRatio(_ session: Session, extent: Int32) {
        guard extent > 0, let paned = sessionPanes[session.id], let ratio = session.splitRatio,
              !zoomPendingRatioRestore.contains(session.id) else { return }
        // `splitRatio` is not updated for a divider dragged past the saved range.
        let drawn = Double(gtk_paned_get_position(paned)) / Double(extent)
        guard drawn > AppStore.splitRatioMin, drawn < AppStore.splitRatioMax else { return }
        gtk_paned_set_position(paned, panedPosition(ratio, session: session.id, extent: extent))
    }
}

private let onWindowRealized: @MainActor @convention(c) (OpaquePointer?, gpointer?) -> Void = { window, _ in
    guard let window, let clock = gtk_widget_get_frame_clock(W(window)) else { return }
    "layout".withCString {
        _ = g_signal_connect_object(RAW(clock), $0, unsafeBitCast(onFrameLayout as @convention(c)
            (OpaquePointer?, OpaquePointer?) -> Void, to: GCallback.self), GOBJ(window), GConnectFlags(rawValue: 1))   // G_CONNECT_AFTER
    }
}

private let onFrameLayout: @MainActor @convention(c) (OpaquePointer?, OpaquePointer?) -> Void = { _, window in
    MainActor.assumeIsolated { controllerForWidget(window)?.windowDidLayOut() }
}
