import AppKit
import SwiftUI
import SpineSaverCore

struct MenuBarLabel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Text(model.menuLabel)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .accessibilityLabel(model.menuAccessibilityLabel)
    }
}

struct StatusView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var snoozeEditor: SnoozeEditorModel
    @ObservedObject var timedPauseEditor: TimedPauseEditorModel
    let onOpenSettings: () -> Void
    let onOpenHistory: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.statusTitle)
                    .font(.headline)
                Spacer()
                Text(model.menuLabel)
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                    .accessibilityLabel(model.menuAccessibilityLabel)
            }

            ProgressView(value: Double(model.percent), total: 100)
                .tint(model.isDue ? .orange : .accentColor)

            Text(TimedPausePanel.progressText(percent: model.percent))
                .font(.system(.callout, design: .monospaced))
                .accessibilityLabel(TimedPausePanel.progressText(percent: model.percent))

            Text(model.detailText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let warning = model.reminderChannelWarning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let warning = model.historyWarning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            actions

            Divider()

            HStack {
                Button("统计…", action: onOpenHistory)
                Button("设置…", action: onOpenSettings)
                Spacer()
                Button("退出 SpineSaver") {
                    NSApp.terminate(nil)
                }
            }
            .font(.caption)
        }
        .padding(14)
        .frame(width: 330, alignment: .leading)
    }

    private var controls: TimedPausePanel.Controls {
        TimedPausePanel.controls(
            phase: model.cycle.phase,
            awaitingNextCycle: model.isAwaitingNextCycle,
            holdRemaining: model.holdRemaining
        )
    }

    private var panelAccessibilityLabel: String {
        TimedPausePanel.accessibilityLabel(
            phase: model.cycle.phase,
            percent: model.percent,
            restRemaining: model.restRemaining,
            awaitingNextCycle: model.isAwaitingNextCycle,
            holdRemaining: model.holdRemaining
        )
    }

    @ViewBuilder
    private var actions: some View {
        if model.isResting {
            HStack(spacing: 8) {
                Button("已休息，继续") { model.finishRest() }
                    .buttonStyle(.borderedProminent)
                Button("取消休息") { model.cancelRest() }
            }
        } else if model.isPaused {
            pausedActions
        } else if model.isDue {
            VStack(alignment: .leading, spacing: 8) {
                if snoozeEditor.isShown {
                    CustomSnoozeView(
                        editor: snoozeEditor,
                        submit: submitCustomSnooze
                    )
                    Text(snoozeEditor.staleHint ?? "自定义推迟 1–60 分钟，仅对本次生效。")
                        .font(.caption)
                        .foregroundStyle(snoozeEditor.staleHint == nil ? Color.secondary : Color.orange)
                } else {
                    HStack(spacing: 8) {
                        Button("开始休息") { model.startRest() }
                            .buttonStyle(.borderedProminent)
                        Button("5 分钟后提醒") { model.snooze(minutes: 5, sourceToken: model.workPromptToken) }
                        Button("自定义…", action: openCustomSnooze)
                    }
                    if let staleHint = snoozeEditor.staleHint {
                        Text(staleHint)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            HStack(spacing: 8) {
                Button("暂停计时") { model.pause() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                if controls.entry {
                    entryButton
                }
            }
        } else {
            HStack(spacing: 8) {
                Button("现在开始休息") { model.startRest() }
                Button("暂停计时") { model.pause() }
                if controls.entry {
                    entryButton
                }
            }
        }
    }

    @ViewBuilder
    private var pausedActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let remaining = controls.holdRemainingText {
                Text("\(TimedPausePanel.holdCountdownTitle) \(remaining)")
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                    .accessibilityLabel(panelAccessibilityLabel)
            }
            HStack(spacing: 8) {
                if controls.startNextCycle {
                    Button(TimedPausePanel.startNextCycleTitle) { model.resume() }
                        .buttonStyle(.borderedProminent)
                }
                if controls.resume {
                    Button(TimedPausePanel.continueTitle) { model.resume() }
                        .buttonStyle(.borderedProminent)
                }
                if controls.startRest {
                    Button(TimedPausePanel.startRestTitle) { model.startRest() }
                }
                if controls.stayPaused {
                    Button(TimedPausePanel.stayPausedTitle) { model.cancelTimedPause() }
                }
                if controls.entry, !timedPauseEditor.isShown {
                    entryButton
                }
            }
            if controls.editor || (controls.entry && timedPauseEditor.isShown) {
                TimedPauseEditorView(
                    editor: timedPauseEditor,
                    submit: submitTimedPause,
                    showsCancel: controls.entry
                )
            }
        }
    }

    private var entryButton: some View {
        Button(TimedPausePanel.entryTitle, action: timedPauseEditor.open)
    }

    func openCustomSnooze() {
        snoozeEditor.open(sourceToken: model.workPromptToken)
    }

    func submitCustomSnooze(_ minutes: Int) -> Bool {
        guard let sourceToken = snoozeEditor.sourceToken else { return false }
        let accepted = model.snooze(minutes: minutes, sourceToken: sourceToken)
        snoozeEditor.staleHint = accepted ? nil : "本轮提醒已变化，未推迟。"
        return accepted
    }

    func submitTimedPause(_ minutes: Int) -> Bool {
        model.startTimedPause(minutes: minutes)
    }
}
