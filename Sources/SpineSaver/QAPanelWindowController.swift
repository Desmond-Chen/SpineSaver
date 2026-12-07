import AppKit
import Combine
import SwiftUI

/// QA-only host for the same `StatusView` the menu bar shows. The menu host
/// itself cannot be opened programmatically, so `SPINESAVER_QA_OPEN_PANEL=1`
/// presents the panel in a non-activating window instead. It never activates
/// the app and never touches the status item.
///
/// The settings and history entries are inert here: their controllers call
/// `NSApp.activate`, and a QA run must not take the user's focus.
@MainActor
final class QAPanelWindowController {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private let model: AppModel
    private var panel: NSPanel?
    private var editorCancellable: AnyCancellable?

    init(model: AppModel) {
        self.model = model
        editorCancellable = model.menuTimedPauseEditor.$isShown
            .dropFirst()
            .sink { [weak self] isShown in
                guard isShown else { return }
                self?.focusField(attempt: 0)
            }
    }

    func show() {
        if panel == nil { build() }
        guard let panel else { return }
        position(panel)
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func build() {
        let panel = Panel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false

        let root = StatusView(
            model: model,
            snoozeEditor: model.menuSnoozeEditor,
            timedPauseEditor: model.menuTimedPauseEditor,
            onOpenSettings: {},
            onOpenHistory: {}
        )
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        let hosting = NSHostingView(rootView: root)
        panel.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        if fitting.width > 0, fitting.height > 0 {
            panel.setContentSize(fitting)
        }
        self.panel = panel
    }

    private func position(_ panel: NSPanel) {
        guard let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: visible.minX + 24,
            y: max(visible.minY + 24, visible.maxY - size.height - 24)
        ))
    }

    private func focusField(attempt: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel else { return }
            panel.makeKey()
            if let field = panel.contentView?.firstEditableTextField() {
                panel.makeFirstResponder(field)
            } else if attempt == 0 {
                self.focusField(attempt: 1)
            }
        }
    }
}
