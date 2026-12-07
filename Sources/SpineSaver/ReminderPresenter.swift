import AppKit
import Combine
import SwiftUI
import SpineSaverCore

/// Borderless panels refuse key status by default, which leaves any editable
/// field inside them unable to receive typing. Only that restriction is lifted
/// here; the presentation path still never activates the app.
private final class ReminderPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The presentation surface AppModel drives. The app runs the mini panel; a
/// headless QA entry substitutes a recorder that never builds a window.
@MainActor
protocol ReminderPresenting: AnyObject {
    var onStartRest: (() -> Void)? { get set }
    var onSnooze: ((ReminderPresenter.WorkPromptToken, Int) -> Bool)? { get set }
    var onResumeStart: ((ReminderPresenter.ResumePromptToken) -> Void)? { get set }
    var onResumeLater: ((ReminderPresenter.ResumePromptToken) -> Void)? { get set }
    var onPauseEndedStart: ((ReminderPresenter.PauseEndedPromptToken) -> Void)? { get set }
    var onPauseEndedStay: ((ReminderPresenter.PauseEndedPromptToken) -> Void)? { get set }

    func show(scene: ReminderScene, token: ReminderPresenter.WorkPromptToken)
    func showResume(token: ReminderPresenter.ResumePromptToken)
    func updateResumeToken(_ token: ReminderPresenter.ResumePromptToken)
    func showPauseEnded(token: ReminderPresenter.PauseEndedPromptToken)
    func updatePauseEndedToken(_ token: ReminderPresenter.PauseEndedPromptToken)
    func dismiss()
}

@MainActor
final class ReminderPresenter: ReminderPresenting {
    /// Identity a resume action carries back to AppModel: validated against
    /// the live session, current cycle generation and completion opportunity
    /// before any state change. Refreshed via updateResumeToken, which must
    /// never re-present the panel.
    struct ResumePromptToken: Equatable {
        let sessionID: String
        let generation: Int
        let opportunityID: Int
    }

    /// Identity a pause-ended action carries back to AppModel: the live
    /// session, the settled cycle generation and the expiry opportunity.
    struct PauseEndedPromptToken: Equatable {
        let sessionID: String
        let generation: Int
        let opportunityID: Int
    }

    /// Identity a work-reminder action (start rest / snooze) carries back to
    /// AppModel. Validated against the live session and the settled cycle
    /// generation before any state change, so a stale panel or notification
    /// cannot mutate a later cycle.
    struct WorkPromptToken: Equatable {
        let sessionID: String
        let generation: Int
    }

    var onStartRest: (() -> Void)?
    var onSnooze: ((WorkPromptToken, Int) -> Bool)?
    var onResumeStart: ((ResumePromptToken) -> Void)?
    var onResumeLater: ((ResumePromptToken) -> Void)?
    var onPauseEndedStart: ((PauseEndedPromptToken) -> Void)?
    var onPauseEndedStay: ((PauseEndedPromptToken) -> Void)?

    private enum ContentKind: Equatable {
        case workReminder(ReminderScene, WorkPromptToken)
        case resume(ResumePromptToken)
        case pauseEnded(PauseEndedPromptToken)
    }

    private var panel: NSPanel?
    private var displayedContent: ContentKind?
    /// Editor state for the work reminder currently bound to the panel.
    let snoozeEditor = SnoozeEditorModel()
    /// Watches the draft closing so the panel can hand the keyboard back.
    private var snoozeEditorCancellable: AnyCancellable?

    init() {
        // `@Published` publishes before storing, so the transition to a closed
        // draft arrives here while the panel is still key.
        snoozeEditorCancellable = snoozeEditor.$isShown
            .dropFirst()
            .sink { [weak self] isShown in
                guard !isShown else { return }
                self?.releaseKeyboardIfEditorClosed()
            }
    }

    func show(scene: ReminderScene, token: WorkPromptToken) {
        present(.workReminder(scene, token))
    }

    /// Presents the resume panel bound to `token`. Replaces any work reminder
    /// currently on screen; the two contents are mutually exclusive.
    func showResume(token: ResumePromptToken) {
        present(.resume(token))
    }

    /// Rebinds the displayed resume content and its action identity to
    /// `token`. Never orders the panel front or repositions it: an update
    /// while hidden stays hidden.
    func updateResumeToken(_ token: ResumePromptToken) {
        guard let panel, case let .resume(current)? = displayedContent, current != token else { return }
        panel.contentView = makeContentView(for: .resume(token))
        displayedContent = .resume(token)
    }

    /// Presents the pause-ended panel bound to `token`, replacing any other
    /// content; the three contents are mutually exclusive.
    func showPauseEnded(token: PauseEndedPromptToken) {
        present(.pauseEnded(token))
    }

    /// Same rule as updateResumeToken: rebind, never re-present.
    func updatePauseEndedToken(_ token: PauseEndedPromptToken) {
        guard let panel, case let .pauseEnded(current)? = displayedContent, current != token else { return }
        panel.contentView = makeContentView(for: .pauseEnded(token))
        displayedContent = .pauseEnded(token)
    }

    /// Hides only the currently displayed content; the content binding is
    /// kept, so a later token update still applies without showing anything.
    func dismiss() {
        panel?.orderOut(nil)
    }

    private func present(_ content: ContentKind) {
        if panel == nil {
            buildPanel()
        }
        if displayedContent != content {
            if case .workReminder = content {
                snoozeEditor.resetForPresentation()
            }
            panel?.contentView = makeContentView(for: content)
            displayedContent = content
        }
        positionPanel()
        panel?.orderFrontRegardless()
    }

    private func buildPanel() {
        let panel = ReminderPanel(
            contentRect: NSRect(x: 0, y: 0, width: ReminderLayout.width, height: ReminderLayout.height),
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

        self.panel = panel
    }

    private func makeContentView(for content: ContentKind) -> NSView? {
        switch content {
        case .workReminder(let scene, let token):
            let view = ReminderView(
                scene: scene,
                token: token,
                editor: snoozeEditor,
                onRest: { [weak self] in self?.onStartRest?() },
                onSnooze: { [weak self] minutes in
                    guard let self else { return false }
                    return self.onSnooze?(token, minutes) ?? false
                },
                onOpenCustom: { [weak self] in self?.openSnoozeEditor() },
                onClose: { [weak self] in self?.dismiss() }
            )
            return NSHostingView(rootView: view)
        case .resume(let token):
            let view = ResumePromptView(
                token: token,
                onStart: { [weak self] in self?.onResumeStart?($0) },
                onLater: { [weak self] in self?.onResumeLater?($0) }
            )
            return NSHostingView(rootView: view)
        case .pauseEnded(let token):
            let view = PauseEndedPromptView(
                token: token,
                onContinue: { [weak self] in self?.onPauseEndedStart?($0) },
                onStay: { [weak self] in self?.onPauseEndedStay?($0) }
            )
            return NSHostingView(rootView: view)
        }
    }

    /// Gives the custom snooze draft the keyboard when the user explicitly
    /// asks for it. Becoming key is not enough on its own: the field must also
    /// be made first responder, and only once SwiftUI has inserted it.
    private func openSnoozeEditor() {
        snoozeEditor.open()
        focusSnoozeField(attempt: 0)
    }

    private func focusSnoozeField(attempt: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.snoozeEditor.isShown, let panel = self.panel else { return }
            // `makeKey()` never activates the app, so the panel takes the
            // keyboard without pulling the user out of what they were typing in.
            panel.makeKey()
            if let field = self.firstEditableTextField(in: panel.contentView) {
                panel.makeFirstResponder(field)
            } else if attempt == 0 {
                // The hosting view can lag one main-queue turn behind the state.
                self.focusSnoozeField(attempt: 1)
            }
        }
    }

    /// Depth-first lookup of the draft field: AppKit offers no lookup by type,
    /// and SwiftUI nests its editable field inside hosting containers.
    private func firstEditableTextField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        for subview in view.subviews {
            if let field = firstEditableTextField(in: subview) { return field }
        }
        return nil
    }

    /// Hands the keyboard back to the app the user came from while keeping the
    /// reminder on screen. A panel that stayed key after the draft closed
    /// would swallow the next keystrokes and let Return start a rest.
    private func releaseKeyboardIfEditorClosed() {
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    private func positionPanel() {
        guard let panel else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let origin = NSPoint(
            x: max(visible.minX + ReminderLayout.screenMargin, visible.maxX - size.width - ReminderLayout.screenMargin),
            y: max(visible.minY + ReminderLayout.screenMargin, visible.maxY - size.height - ReminderLayout.screenMargin)
        )
        panel.setFrameOrigin(origin)
    }
}

struct ReminderView: View {
    let scene: ReminderScene
    let token: ReminderPresenter.WorkPromptToken
    @ObservedObject var editor: SnoozeEditorModel
    let onRest: () -> Void
    /// Submits a snooze for this reminder (minutes -> whether it was accepted).
    let onSnooze: (Int) -> Bool
    /// Opens the custom draft; the panel owner takes the keyboard for it.
    let onOpenCustom: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 26) {
                illustration
                VStack(alignment: .leading, spacing: 12) {
                    Text(scene.title)
                        .font(.system(size: 34, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(scene.detail)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("建议离开屏幕休息一会儿")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.quaternary.opacity(0.5), in: Capsule())
                }
                Spacer(minLength: 0)
            }

            Spacer(minLength: 0)

            if editor.isShown {
                VStack(alignment: .leading, spacing: 8) {
                    CustomSnoozeView(
                        editor: editor,
                        submit: { minutes in
                            let accepted = onSnooze(minutes)
                            if !accepted { editor.staleHint = "本轮提醒已变化，未推迟。" }
                            return accepted
                        }
                    )
                    Text(editor.staleHint ?? "自定义推迟 1–60 分钟，仅对本次生效。")
                        .font(.caption)
                        .foregroundStyle(editor.staleHint == nil ? Color.secondary : Color.orange)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Button("开始休息", action: onRest)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .keyboardShortcut(.defaultAction)
                        Button("5 分钟后提醒") { _ = onSnooze(5) }
                            .controlSize(.large)
                        Button("自定义…", action: onOpenCustom)
                            .controlSize(.large)
                        Spacer(minLength: 0)
                        Button("关闭", action: onClose)
                            .buttonStyle(.borderless)
                            .controlSize(.large)
                    }
                    if let staleHint = editor.staleHint {
                        Text(staleHint)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .padding(ReminderLayout.padding)
        .frame(width: ReminderLayout.width, height: ReminderLayout.height, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ReminderLayout.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ReminderLayout.cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(scene.accessibilityLabel)
    }

    private var illustration: some View {
        let symbol = SceneSymbolResolver.resolvedSymbol(
            for: scene,
            isAvailable: { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
        )
        return ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.30), Color.accentColor.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 1)
            Image(systemName: symbol)
                .font(.system(size: 66, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
        }
        .frame(width: 150, height: 150)
        .accessibilityHidden(true)
    }
}

struct ResumePromptView: View {
    let token: ReminderPresenter.ResumePromptToken
    let onStart: (ReminderPresenter.ResumePromptToken) -> Void
    let onLater: (ReminderPresenter.ResumePromptToken) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "cup.and.saucer.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                Text("休息倒计时已结束")
                    .font(.largeTitle.bold())
            }

            Text("本轮工作进度已停止累计。")
                .font(.title3)
                .foregroundStyle(.secondary)

            Text("点击“开始新一轮”恢复计时；暂时不想开始就选“稍后开始”，之后可随时从菜单栏开始新一轮。")
                .font(.body)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Button("开始新一轮", action: { onStart(token) })
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                Button("稍后开始", action: { onLater(token) })
                    .controlSize(.large)
                Spacer(minLength: 0)
            }
        }
        .padding(ReminderLayout.padding)
        .frame(width: ReminderLayout.width, height: ReminderLayout.height, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ReminderLayout.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ReminderLayout.cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("SpineSaver 恢复提示")
    }
}

struct PauseEndedPromptView: View {
    let token: ReminderPresenter.PauseEndedPromptToken
    let onContinue: (ReminderPresenter.PauseEndedPromptToken) -> Void
    let onStay: (ReminderPresenter.PauseEndedPromptToken) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "pause.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                Text(PauseEndedCopy.title)
                    .font(.largeTitle.bold())
            }

            Text(PauseEndedCopy.body)
                .font(.title3)
                .foregroundStyle(.secondary)

            Text("继续后从暂停前的进度接着累计；保持暂停不会开始计时。")
                .font(.body)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Button("继续计时", action: { onContinue(token) })
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                Button("保持暂停", action: { onStay(token) })
                    .controlSize(.large)
                Spacer(minLength: 0)
            }
        }
        .padding(ReminderLayout.padding)
        .frame(width: ReminderLayout.width, height: ReminderLayout.height, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ReminderLayout.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ReminderLayout.cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("SpineSaver 暂停结束提示")
    }
}
