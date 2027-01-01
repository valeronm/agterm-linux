import CGtk
import CWebKit
import Foundation
import agtermCore

/// Laid out like the Mac's `SidebarPanelView`.
@MainActor
final class LinuxSidebarPanel {
    private nonisolated static let inset: Int32 = 6

    nonisolated static let css = """
        .agterm-sidebar-panel { border-top: 1px solid alpha(@window_fg_color, 0.1); }
        .agterm-sidebar-panel-handle { min-height: 8px; margin-top: -4px; }
        button.agterm-sidebar-panel-header, button.agterm-sidebar-panel-header:hover {
            background: none; box-shadow: none; border-radius: 0; min-height: 0; padding: 5px 10px 4px; }
        .agterm-sidebar-panel-header > box { color: alpha(@window_fg_color, 0.6); }
        .agterm-sidebar-panel-header > box > label {
            font-size: \(LinuxFontScale.cssPoints(11))pt; font-weight: 600; text-transform: uppercase; }
        .agterm-sidebar-panel-header > box > image { -gtk-icon-size: 14px; }
        .agterm-sidebar-panel-page { background-color: alpha(@window_fg_color, 0.05); border-radius: \(inset)px; }
        """

    private struct Drag {
        let page: UUID
        let shown: Int
        let pointerY: Double
        var height: Int?
    }

    let root = OpaquePointer(gtk_overlay_new())
    private let header = OpaquePointer(gtk_button_new())!
    private let arrow = OpaquePointer(gtk_image_new())
    private let title = OpaquePointer(gtk_label_new(nil))
    private let handle = OpaquePointer(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))
    /// A minimum height here would raise the window's.
    private let slot = OpaquePointer(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))
    private let card = OpaquePointer(gtk_overlay_new())
    fileprivate private(set) var pageHeight = 0
    private var drag: Drag?

    init() {
        let column = OpaquePointer(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))
        gtk_widget_add_css_class(W(column), "agterm-sidebar-panel")
        let row = OpaquePointer(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6))
        gtk_label_set_ellipsize(title, PANGO_ELLIPSIZE_END)
        gtk_box_append(cast(row), W(arrow))
        gtk_box_append(cast(row), W(title))
        gtk_button_set_child(BUTTON(header), W(row))
        gtk_button_set_has_frame(BUTTON(header), 0)
        gtk_widget_set_focusable(W(header), 0)
        gtk_widget_add_css_class(W(header), "agterm-sidebar-panel-header")
        connect(header, "clicked", unsafeBitCast(onPanelHeaderClicked, to: GCallback.self))
        let menuClick = gtk_gesture_click_new()
        gtk_gesture_single_set_button(menuClick, 3)
        connect(menuClick, "pressed", unsafeBitCast(onPanelHeaderMenu, to: GCallback.self))
        gtk_widget_add_controller(W(header), menuClick)

        gtk_widget_set_overflow(W(slot), GTK_OVERFLOW_HIDDEN)
        gtk_widget_set_layout_manager(W(slot), gtk_custom_layout_new(nil, measurePanelSlot, allocatePanelSlot))
        gtk_widget_add_css_class(W(card), "agterm-sidebar-panel-page")
        gtk_widget_set_overflow(W(card), GTK_OVERFLOW_HIDDEN)
        for margin in [gtk_widget_set_margin_start, gtk_widget_set_margin_end, gtk_widget_set_margin_bottom] {
            margin(W(card), Self.inset)
        }
        gtk_box_append(cast(slot), W(card))

        gtk_widget_set_valign(W(handle), GTK_ALIGN_START)
        gtk_widget_add_css_class(W(handle), "agterm-sidebar-panel-handle")
        gtk_widget_set_cursor_from_name(W(handle), "ns-resize")
        let resize = gtk_gesture_drag_new()
        connect(resize, "drag-begin", unsafeBitCast(onPanelDragBegin, to: GCallback.self))
        connect(resize, "drag-update", unsafeBitCast(onPanelDragUpdate, to: GCallback.self))
        connect(resize, "drag-end", unsafeBitCast(onPanelDragEnd, to: GCallback.self))
        gtk_widget_add_controller(W(handle), resize)

        gtk_box_append(cast(column), W(header))
        gtk_box_append(cast(column), W(slot))
        gtk_overlay_set_child(root, W(column))
        gtk_overlay_add_overlay(root, W(handle))
        gtk_widget_set_visible(W(root), 0)
    }

    func sync(_ controller: AppController) {
        let panel = controller.store.sidebarPanel
        if drag?.page != panel?.overlay.id || panel?.collapsed == true { drag = nil }
        guard let panel else {
            gtk_widget_set_visible(W(root), 0)
            return
        }
        let page = LinuxHtmlOverlayRegistry.shared.page(for: panel.overlay, controller: controller, backgroundColor: nil)
        if gtk_widget_get_parent(W(page.root)) == nil {
            gtk_widget_set_can_focus(W(page.webView), 0)
            gtk_overlay_add_overlay(card, W(page.root))
        }
        gtk_image_set_from_icon_name(arrow, AppController.disclosureIconName(expanded: !panel.collapsed))
        setAccessibleState(header, GTK_ACCESSIBLE_STATE_EXPANDED, !panel.collapsed)
        fitHeight(controller)
        gtk_widget_set_visible(W(root), 1)
        gtk_widget_set_visible(W(slot), panel.collapsed ? 0 : 1)
        gtk_widget_set_visible(W(handle), panel.collapsed ? 0 : 1)
        page.setOnScreen(!panel.collapsed)
    }

    func showTitle(_ panel: SidebarPanel) { gtk_label_set_text(title, panel.title) }

    /// Runs on every layout pass.
    func fitHeight(_ controller: AppController) {
        guard let panel = controller.store.sidebarPanel, !panel.collapsed else { return }
        let wanted = Double(drag?.height ?? panel.height)
        let height = Int(SidebarPanel.shownHeight(wanted, room: room(controller) ?? roomBeforeLayout(controller)))
        guard height != pageHeight else { return }
        pageHeight = height
        gtk_widget_queue_resize(W(slot))
    }

    /// The session list and `slot` share whatever the bars leave, so their sum holds while either one is resized.
    private func room(_ controller: AppController) -> Double? {
        let list = gtk_widget_get_height(W(controller.sidebarScroller))
        guard list > 0 else { return nil }
        return Double(list + gtk_widget_get_height(W(slot))) - SidebarPanel.minListHeight
    }

    /// Before the first layout the list has no height; the layout pass that gives it one fits the page again.
    private func roomBeforeLayout(_ controller: AppController) -> Double {
        var height: Int32 = 0
        gtk_window_get_default_size(WIN(controller.windowPointer), nil, &height)
        return Double(height)
    }

    fileprivate func showMenu(_ controller: AppController, x: Double, y: Double) {
        let heldSearchEntry = controller.searchEntryCaptureSurvives(controller.contextMenuPopover)
        controller.dismissContextMenu(refocus: false)
        let menu = LinuxMenu()
        menu.item("Reload") { [weak controller] in _ = controller?.reloadSidebarPanel(window: nil) }
        menu.item("Close") { [weak controller] in _ = controller?.closeSidebarPanel(window: nil) }
        controller.presentContextMenu(menu, on: header, x: x, y: y, keepingCapture: heldSearchEntry)
    }

    fileprivate func beginDrag(_ controller: AppController, pointerY: Double) {
        guard let panel = controller.store.sidebarPanel else { return }
        drag = Drag(page: panel.overlay.id, shown: pageHeight, pointerY: pointerY)
    }

    fileprivate func moveDrag(_ controller: AppController, pointerY: Double) {
        guard let drag, let room = room(controller),
              let height = SidebarPanel.draggedHeight(from: Double(drag.shown), rise: drag.pointerY - pointerY, room: room) else { return }
        self.drag?.height = height
        fitHeight(controller)
    }

    fileprivate func endDrag(_ controller: AppController) {
        guard let drag else { return }
        self.drag = nil
        if let height = drag.height, height != drag.shown { _ = controller.store.setSidebarPanelHeight(height) }
        fitHeight(controller)
    }
}

private let measurePanelSlot: GtkCustomMeasureFunc = { slot, orientation, _, minimum, natural, _, _ in
    minimum?.pointee = 0
    natural?.pointee = 0
    guard orientation == GTK_ORIENTATION_VERTICAL, let slot else { return }
    let address = Int(bitPattern: slot)
    natural?.pointee = MainActor.assumeIsolated {
        Int32(controllerForWidget(OpaquePointer(bitPattern: address))?.sidebarRuntime.panel.pageHeight ?? 0)
    }
}

private let allocatePanelSlot: GtkCustomAllocateFunc = { slot, width, height, _ in
    guard let card = gtk_widget_get_first_child(slot) else { return }
    var minimum: Int32 = 0
    gtk_widget_measure(card, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, nil, nil, nil)
    // WebKitGTK never draws a page whose first layout is 0 px tall.
    gtk_widget_allocate(card, max(width, minimum), max(height, gtk_widget_get_margin_bottom(card) + 1), -1, nil)
}

private let onPanelHeaderClicked: @MainActor @convention(c) (OpaquePointer?, gpointer?) -> Void = { header, _ in
    guard let controller = controllerForWidget(header), let panel = controller.store.sidebarPanel else { return }
    _ = controller.setSidebarPanelCollapsed(!panel.collapsed, window: nil)
}

private let onPanelHeaderMenu: @MainActor @convention(c) (OpaquePointer?, Int32, Double, Double, gpointer?) -> Void = { gesture, _, x, y, _ in
    guard let gesture, let controller = controllerForEventController(gesture) else { return }
    gtk_gesture_set_state(gesture, GTK_EVENT_SEQUENCE_CLAIMED)
    controller.sidebarRuntime.panel.showMenu(controller, x: x, y: y)
}

/// The handle moves with the panel, so a pointer position in the handle's coordinates would feed back into the drag.
@MainActor
private func panelPointerY(_ gesture: OpaquePointer, _ controller: AppController) -> Double? {
    var x = 0.0, y = 0.0
    guard let handle = gtk_event_controller_get_widget(gesture),
          gtk_gesture_get_point(gesture, gtk_gesture_single_get_current_sequence(gesture), &x, &y) != 0 else { return nil }
    var local = graphene_point_t(x: Float(x), y: Float(y)), inWindow = graphene_point_t()
    guard gtk_widget_compute_point(handle, W(controller.windowPointer), &local, &inWindow) != 0 else { return nil }
    return Double(inWindow.y)
}

private let onPanelDragBegin: @MainActor @convention(c) (OpaquePointer?, Double, Double, gpointer?) -> Void = { gesture, _, _, _ in
    guard let gesture, let controller = controllerForEventController(gesture),
          let y = panelPointerY(gesture, controller) else { return }
    gtk_gesture_set_state(gesture, GTK_EVENT_SEQUENCE_CLAIMED)
    controller.sidebarRuntime.panel.beginDrag(controller, pointerY: y)
}

private let onPanelDragUpdate: @MainActor @convention(c) (OpaquePointer?, Double, Double, gpointer?) -> Void = { gesture, _, _, _ in
    guard let gesture, let controller = controllerForEventController(gesture),
          let y = panelPointerY(gesture, controller) else { return }
    controller.sidebarRuntime.panel.moveDrag(controller, pointerY: y)
}

private let onPanelDragEnd: @MainActor @convention(c) (OpaquePointer?, Double, Double, gpointer?) -> Void = { gesture, _, _, _ in
    guard let controller = controllerForEventController(gesture) else { return }
    controller.sidebarRuntime.panel.endDrag(controller)
}

extension AppController {
    func openSidebarPanel(_ options: ControlSidebarPanelOpenOptions, window: String?) -> ControlResponse {
        let controllers = options.allWindows ? Array(gWindows.values) : [self]
        var result = ControlResult()
        for controller in controllers {
            let page = HtmlOverlay(source: .file(path: options.html, grantRoot: options.cwd), javascript: options.javascript, chromeless: true)
            controller.store.openSidebarPanel(SidebarPanel(overlay: page, height: options.height))
            controller.sidebarRuntime.panel.sync(controller)
            if !options.allWindows { result.pageID = page.id.uuidString }
        }
        if options.allWindows { result.text = "opened in \(controllers.count) window(s)" }
        return ControlResponse(ok: true, result: result)
    }

    func closeSidebarPanel(window: String?) -> ControlResponse {
        guard store.closeSidebarPanel() else { return err(AppStore.noSidebarPanel) }
        sidebarRuntime.panel.sync(self)
        return ok()
    }

    func reloadSidebarPanel(window: String?) -> ControlResponse {
        guard store.sidebarPanel != nil else { return err(AppStore.noSidebarPanel) }
        if let failure = store.reloadSidebarPanel() { return err(failure.message) }
        sidebarRuntime.panel.sync(self)
        return ok()
    }

    func setSidebarPanelCollapsed(_ collapsed: Bool, window: String?) -> ControlResponse {
        guard store.setSidebarPanelCollapsed(collapsed) else { return err(AppStore.noSidebarPanel) }
        sidebarRuntime.panel.sync(self)
        return ok()
    }

    func setSidebarPanelHeight(_ height: Int, window: String?) -> ControlResponse {
        guard store.setSidebarPanelHeight(height) else { return err(AppStore.noSidebarPanel) }
        sidebarRuntime.panel.sync(self)
        return ok()
    }
}
