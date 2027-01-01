import CGtk
import Foundation
import agtermCore

@MainActor
struct PaneWash {
    let widget: OpaquePointer
    let provider: OpaquePointer
}

@MainActor
extension PaneWash {
    init() {
        widget = OpaquePointer(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))
        provider = OpaquePointer(gtk_css_provider_new())
        gtk_widget_set_hexpand(W(widget), 1)
        gtk_widget_set_vexpand(W(widget), 1)
        gtk_widget_set_can_target(W(widget), 0)
        gtk_widget_set_focusable(W(widget), 0)
        gtk_style_context_add_provider(gtk_widget_get_style_context(W(widget)), provider, 651)
        g_object_unref(RAW(provider))
    }
}

@MainActor
extension AppController {
    static func paneSurfaceOpacities(
        isSplit: Bool, splitFocused: Bool, dimmed: Double, backdropActive: Bool
    ) -> (left: Double, right: Double) {
        guard !backdropActive else { return (1, 1) }
        return (isSplit && splitFocused ? dimmed : 1.0,
                isSplit && !splitFocused ? dimmed : 1.0)
    }

    static func paneOverlayWashOpacity(
        isSplit: Bool, splitFocused: Bool, pane: OverlayPane,
        scaledMuteOpacity: Double, backdropActive: Bool
    ) -> Double {
        guard isSplit, !backdropActive else { return 0 }
        let inactive = pane == .left ? splitFocused : !splitFocused
        return inactive ? scaledMuteOpacity : 0
    }

    static func scaledMuteOpacity(_ muteOpacity: Double, renderedWindowOpacity: Double) -> Double {
        min(1, max(0, muteOpacity)) * min(1, max(0, renderedWindowOpacity))
    }

    static func paneOverlayWashColor(fixedBackground: String?, themeBackground: String?) -> String {
        guard let fixedBackground, WatermarkConfig.isValidColorHex(fixedBackground) else {
            return themeBackground ?? "#000000"
        }
        return fixedBackground.hasPrefix("#") ? fixedBackground : "#" + fixedBackground
    }

    func renderedWindowOpacity(_ override: Double? = nil) -> Double {
        let value = override ?? pendingBackgroundOpacity ?? linuxSettingsStore().load().backgroundOpacity ?? 1
        return min(1, max(0, value))
    }

    func updatePaneDim(_ s: Session, windowOpacity: Double? = nil) {
        let strength = linuxSettingsStore().load().inactivePaneMuteStrength ?? AppSettings.defaultInactivePaneMuteStrength
        let rawMuteOpacity = AppSettings.muteOpacity(strength: strength)
        let windowOpacity = renderedWindowOpacity(windowOpacity)
        let muteOpacity = Self.scaledMuteOpacity(rawMuteOpacity, renderedWindowOpacity: windowOpacity)
        let dimmed = 1.0 - muteOpacity
        let backdropActive = s.id == presentedSession?.id && dimsPresentedSession
        let opacities = Self.paneSurfaceOpacities(
            isSplit: s.isSplit, splitFocused: s.splitFocused,
            dimmed: dimmed, backdropActive: backdropActive)
        for (host, focused) in [(primaryPaneHosts[s.id], s.isSplit && !s.splitFocused),
                                (splitPaneHosts[s.id], s.isSplit && s.splitFocused)] {
            guard let host else { continue }
            if focused {
                gtk_widget_add_css_class(W(host), "agterm-pane-focused")
            } else {
                gtk_widget_remove_css_class(W(host), "agterm-pane-focused")
            }
        }
        if let main = surfaces[s.id] { gtk_widget_set_opacity(W(main.rootWidget), opacities.left) }
        if let split = splitSurfaces[s.id] { gtk_widget_set_opacity(W(split.rootWidget), opacities.right) }
        for pane in OverlayPane.allCases {
            guard let wash = shownPaneWash(s, pane: pane) else { continue }
            updatePaneOverlayWashColor(s, pane: pane, provider: wash.provider)
            gtk_widget_set_opacity(W(wash.widget), Self.paneOverlayWashOpacity(
                isSplit: s.isSplit, splitFocused: s.splitFocused, pane: pane,
                scaledMuteOpacity: muteOpacity, backdropActive: backdropActive))
        }
    }

    private func shownPaneWash(_ session: Session, pane: OverlayPane) -> PaneWash? {
        if let page = session.paneOverlay(pane)?.html {
            return LinuxHtmlOverlayRegistry.shared.existing(page.id)?.wash
        }
        guard let widget = paneOverlayWash(session.id, pane: pane),
              let provider = paneOverlayWashProvider(session.id, pane: pane) else { return nil }
        return PaneWash(widget: widget, provider: provider)
    }

    private func updatePaneOverlayWashColor(_ session: Session, pane: OverlayPane, provider: OpaquePointer) {
        let color = Self.paneOverlayWashColor(
            fixedBackground: session.paneOverlay(pane)?.backgroundColor,
            themeBackground: GhosttyApp.shared.currentThemeBackgroundHex)
        "* { background-color: \(color); }".withCString {
            gtk_css_provider_load_from_string(cast(provider), $0)
        }
    }

    /// A HUD adds no wash, matching upstream.
    func updateCoverDimming(windowOpacity: Double? = nil) {
        let strength = linuxSettingsStore().load().inactivePaneMuteStrength
            ?? AppSettings.defaultInactivePaneMuteStrength
        let muteOpacity = Self.scaledMuteOpacity(
            AppSettings.muteOpacity(strength: strength),
            renderedWindowOpacity: renderedWindowOpacity(windowOpacity))
        let dimmed = 1.0 - muteOpacity
        gtk_widget_set_opacity(W(sidebarBox), quickFramePresented ? dimmed : 1.0)
        if let dashboardHost = dashboardRuntime.host {
            gtk_widget_set_opacity(W(dashboardHost), quickFramePresented ? dimmed : 1.0)
        }
        let floatingOpacity = Self.floatingFrameOpacity(quickVisible: quickFramePresented, dimmed: dimmed)
        for frame in floatingOverlayFrames.values { gtk_widget_set_opacity(W(frame), floatingOpacity) }
        guard let stack = presentedSession.flatMap({ sessionStacks[$0.id] }), !dashboard.isOpen else { return }
        gtk_widget_set_opacity(W(stack), dimsPresentedSession ? dimmed : 1.0)
    }

    private var dimsPresentedSession: Bool {
        !dashboard.isOpen && (quickFramePresented || floatingCoverShown)
    }

    static func floatingFrameOpacity(quickVisible: Bool, dimmed: Double) -> Double {
        quickVisible ? dimmed : 1
    }

    func updateAllPaneDimming(windowOpacity: Double? = nil) {
        for workspace in store.workspaces {
            for session in workspace.sessions { updatePaneDim(session, windowOpacity: windowOpacity) }
        }
        updateCoverDimming(windowOpacity: windowOpacity)
    }
}
