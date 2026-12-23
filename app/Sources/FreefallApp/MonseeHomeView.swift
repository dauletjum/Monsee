import FreefallClient
import FreefallCore
import SwiftUI

/// Monsee's main window for a blind user: large spoken controls, no hidden status.
struct MonseeHomeView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var maximumHeight: CGFloat?
    @FocusState private var askFocused: Bool
    @State private var confirmation: BuddyModel.Confirm?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                actionRow
                describeButton
                if let confirmation { confirmationBlock(confirmation) }
                askField
                answerBlock
                speakToggle
                footer
            }
            .padding(22)
        }
        .frame(width: 420)
        .frame(maxHeight: maximumHeight)
        .background(P.surface)
        .onReceive(state.overlay.model.$confirm) { confirmation = $0 }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                MonseeMark(size: 28).accessibilityHidden(true)
                Text("Monsee").font(.system(size: 26, weight: .semibold)).foregroundStyle(P.ink)
            }
            Text(statusLine)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(P.ink)
                .accessibilityAddTraits(.isHeader)
            Text(modelLine)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(P.ink2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Monsee. \(statusLine). \(modelLine)")
        .onAppear { state.refreshModelStatus() }
    }

    private var speakToggle: some View {
        Button {
            state.voiceOn.toggle()
            state.speakNow(state.voiceOn ? state.spoken("Речь включена", "Speech on") : state.spoken("Речь выключена", "Speech off"))
        } label: {
            Text(state.voiceOn ? state.spoken("Речь включена", "Speech on") : state.spoken("Речь выключена", "Speech off"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(state.voiceOn ? .white : P.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(RoundedRectangle(cornerRadius: 12).fill(state.voiceOn ? P.canopy : P.surfaceSunken))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.spoken("Озвучивание ответов", "Spoken answers"))
        .accessibilityValue(state.voiceOn ? state.spoken("Включено", "On") : state.spoken("Выключено", "Off"))
        .accessibilityHint(state.spoken("Включает или выключает голос Monsee.", "Turns Monsee speech on or off."))
        .accessibilityAddTraits(state.voiceOn ? .isSelected : [])
    }

    private var describeButton: some View {
        Button {
            state.ask(state.spoken("Опиши экран", "Describe this screen"))
        } label: {
            Text(state.spoken("Опиши экран", "Describe screen"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(RoundedRectangle(cornerRadius: 14).fill(P.canopyDeep))
        }
        .buttonStyle(.plain)
        .accessibilityHint(state.spoken("Рассказывает, что сейчас на экране.", "Speaks what is on the screen."))
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                state.listening ? state.stopListening() : state.startListening()
            } label: {
                Text(state.listening ? state.spoken("Хватит слушать", "Stop listening") : state.spoken("Говорить", "Talk"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(RoundedRectangle(cornerRadius: 12).fill(P.surfaceSunken))
            }
            .buttonStyle(.plain)
            .accessibilityHint(state.listening
                ? state.spoken("Завершает запись и отправляет команду.", "Finishes recording and sends the request.")
                : state.spoken("Начинает запись. Нажмите снова, чтобы отправить команду.", "Starts recording. Activate it again to send the request."))

            Button {
                if state.label == .paused { state.resumeFromStop() } else { state.stop() }
            } label: {
                Text(state.label == .paused ? state.spoken("Продолжить", "Continue") : state.spoken("Стоп", "Stop"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(RoundedRectangle(cornerRadius: 12).fill(state.label == .paused ? P.canopy : P.cutaway))
            }
            .buttonStyle(.plain)
            .accessibilityHint(state.label == .paused
                ? state.spoken("Позволяет дать новую команду.", "Leaves pause so the next command can run.")
                : state.spoken("Прерывает речь, запись и текущую задачу.", "Stops speech, recording and the current task."))
        }
    }

    private func confirmationBlock(_ confirmation: BuddyModel.Confirm) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.spoken("Подтвердите действие", "Confirm the action"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(confirmation.summary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(state.spoken("Отмена", "Cancel")) {
                    if state.overlay.model.confirm?.id == confirmation.id { state.overlay.model.answerConfirm(false) }
                }
                Button(state.spoken("Подтвердить", "Confirm")) {
                    if state.overlay.model.confirm?.id == confirmation.id { state.overlay.model.answerConfirm(true) }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 12))
    }

    private var answerBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(state.answerIsProblem ? state.spoken("Что случилось", "What happened") : state.spoken("Последний ответ", "Last answer"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(P.ink2)
                .accessibilityAddTraits(.isHeader)
            Text(state.spokenAnswer ?? state.spoken("Ответа пока нет.", "No answer yet."))
                .font(.system(size: 17))
                .foregroundStyle(P.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Button(state.spoken("Повторить ответ", "Repeat answer")) { state.repeatLastAnswer() }
                .buttonStyle(.plain)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(P.ink)
                .disabled(state.spokenAnswer == nil)
                .accessibilityHint(state.spoken("Зачитывает последний ответ Monsee.", "Speaks the last Monsee answer again."))
        }
    }

    private var askField: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextField(state.spoken("Спроси или дай команду", "Ask a question or give a command"), text: $state.draft)
            .textFieldStyle(.plain)
            .font(.system(size: 17))
            .foregroundStyle(P.ink)
            .focused($askFocused)
            .onSubmit { state.ask(state.draft) }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 12).fill(P.surfaceSunken))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(askFocused ? P.canopy : P.hairline, lineWidth: askFocused ? 2 : 1))
            .accessibilityLabel(state.spoken("Спроси или дай команду", "Ask a question or give a command"))
            Button(state.spoken("Отправить", "Send")) { state.ask(state.draft) }
                .disabled(state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var footer: some View {
        HStack {
            Button(state.spoken("Настройки", "Settings"), action: openSettings)
                .buttonStyle(.plain)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(P.ink)
            Spacer()
            Button(state.spoken("Выйти", "Quit")) { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(P.ink)
        }
    }

    private var statusLine: String {
        if state.listening { return state.spoken("Слушаю", "Listening") }
        switch state.status {
        case .off: return state.spoken("Нет связи", "Not connected")
        case .connecting: return state.spoken("Подключаюсь", "Connecting")
        case .unreachable: return state.spoken("Нет связи", "Not reachable")
        case .connected:
            let label = state.menuBarActivity.displayLabel
            if label == .paused { return state.spoken("Остановлено. Можно снова говорить или описать экран.", "Stopped. Talk or describe to continue.") }
            if label == .idle { return state.spoken("Готов", "Ready") }
            if label == .thinking { return state.spoken("Смотрю", "Looking") }
            if label == .working { return state.spoken("Делаю", "Acting") }
            if label == .waiting { return state.spoken("Жду подтверждения", "Waiting for you") }
            if label == .error { return state.spoken("Ошибка", "Error") }
            if label == .done { return state.spoken("Готово", "Done") }
            return label.word
        }
    }

    private var modelLine: String {
        switch state.modelReady {
        case true: return state.spoken("Модель готова", "Model ready")
        case false: return state.spoken("Модель недоступна", "Model unavailable")
        case nil: return state.spoken("Проверяю модель", "Checking the model")
        }
    }
}
