import Combine
import SwiftUI
import SpineSaverCore

/// View-local state for the one-off pause-duration draft. Nothing here is
/// persisted: the panel never remembers the last entry and writes no
/// Preferences key.
@MainActor
final class TimedPauseEditorModel: ObservableObject {
    @Published var isShown = false
    @Published var draft = ""
    @Published var invalidMessage: String?

    func open() {
        draft = ""
        invalidMessage = nil
        isShown = true
    }

    func close() {
        draft = ""
        invalidMessage = nil
        isShown = false
    }

    /// An opened draft survives a live hold, whose editor is always on screen;
    /// it closes only when neither the entry nor the editor is available.
    func closeIfIneligible(_ controls: TimedPausePanel.Controls) {
        guard !controls.entry, !controls.editor else { return }
        close()
    }
}

struct TimedPauseEditorView: View {
    @ObservedObject var editor: TimedPauseEditorModel
    let submit: (Int) -> Bool
    let showsCancel: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(TimedPausePanel.presets, id: \.self) { minutes in
                    Button("\(minutes) \(TimedPausePanel.minutesUnit)") {
                        if submit(minutes) { editor.close() }
                    }
                }
            }
            HStack(spacing: 10) {
                TextField(TimedPausePanel.customPlaceholder, text: $editor.draft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                    .onSubmit(submitDraft)
                Text(TimedPausePanel.minutesUnit)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if showsCancel {
                    Button("取消", action: editor.close)
                        .keyboardShortcut(.cancelAction)
                }
                Button("确定", action: submitDraft)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            if let invalidMessage = editor.invalidMessage {
                Text(invalidMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func submitDraft() {
        guard let minutes = TimedPausePanel.parseCustomMinutes(editor.draft) else {
            editor.invalidMessage = TimedPausePanel.invalidMessage
            return
        }
        if submit(minutes) { editor.close() }
    }
}
