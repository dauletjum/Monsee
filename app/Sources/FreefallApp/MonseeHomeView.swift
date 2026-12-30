import FreefallClient
import FreefallCore
import SwiftUI

/// The voice command window. Its controls also work with the keyboard and VoiceOver.
struct MonseeHomeView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var maximumHeight: CGFloat?
    private enum Control: Hashable {
        case advice, talk, stop, describe, cancel, confirm, command, send, repeatAnswer, speech, settings, quit
    }

    @FocusState private var focus: Control?
    @ViewState private var confirmation: BuddyModel.Confirm?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let confirmation { confirmationBlock(confirmation) }
                VStack(alignment: .leading, spacing: 12) {
                    askField
                    if let speech = state.speechPreview ?? state.recognizedSpeech {
                        recognizedSpeech(speech, final: state.speechPreview == nil)
                    }
                    actionRow
                    Text(shortcutHint)
                        .font(.callout)
                        .foregroundStyle(muted)
                }
                .padding(14)
                .background(card, in: RoundedRectangle(cornerRadius: 8))
                answerBlock
                footer
            }
            .padding(20)
        }
        .frame(width: 428)
        .frame(maxHeight: maximumHeight)
        .background(canvas)
        .preferredColorScheme(.dark)
        .defaultFocus($focus, .command)
        .task {
            if confirmation == nil { focus = .command }
        }
        .onReceive(state.overlay.model.$confirm) { next in
            let previous = confirmation
            confirmation = next
            if let next, next.id != previous?.id {
                focus = .cancel
            } else if next == nil, focus == .cancel || focus == .confirm {
                focus = .command
            }
        }
    }

    private let canvas = Color(nsColor: NSColor(hex: 0x111922))
    private let card = Color(nsColor: NSColor(hex: 0x17212B))
    private let controlFill = Color(nsColor: NSColor(hex: 0x212D38))
    private let muted = Color(nsColor: NSColor(hex: 0xB5BEC7))
    private let accent = Color(nsColor: NSColor(hex: 0x9BBCB6))
    private let alert = Color(nsColor: NSColor(hex: 0xE0ACA8))

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            MonseeMark(size: 50, cornerRadius: 6)
            VStack(alignment: .leading, spacing: 4) {
                Text("Monsee")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text(modelLine)
                    .font(.callout)
                    .foregroundStyle(muted)
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                Circle().fill(state.status == .connected ? accent : alert)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(statusLine)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Monsee. \(statusLine). \(modelLine)")
        .onAppear { state.refreshModelStatus() }
    }

    private func keyboardButton<Label: View>(
        _ control: Control,
        enabled: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action, label: label)
            .focusable(enabled)
            .focused($focus, equals: control)
            .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                guard enabled, focus == control else { return .ignored }
                action()
                return .handled
            }
            .disabled(!enabled)
    }

    private var speakToggle: some View {
        keyboardButton(.speech) {
            state.voiceOn.toggle()
            if state.voiceOn { state.speakNow(state.spoken("Речь включена", "Speech on")) }
        } label: {
            Image(systemName: state.voiceOn ? "speaker.wave.2.fill" : "speaker.slash")
                .frame(width: 30, height: 30)
                .background(card, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.spoken("Озвучивание ответов", "Spoken answers"))
        .accessibilityValue(state.voiceOn ? state.spoken("Включено", "On") : state.spoken("Выключено", "Off"))
        .accessibilityAddTraits(state.voiceOn ? .isSelected : [])
        .help(state.spoken("Озвучивание ответов", "Spoken answers"))
    }

    private var actionRow: some View {
        HStack(spacing: 6) {
            keyboardButton(.talk) {
                state.listening ? state.stopListening() : state.startListening()
            } label: {
                actionLabel(state.listening ? state.spoken("Готово", "Finish") : state.spoken("Говорить", "Talk"),
                            icon: state.listening ? "stop.circle" : "mic.fill", foreground: canvas, fill: accent)
            }
            .buttonStyle(.plain)
            .accessibilityHint(state.spoken("Начинает или завершает запись команды.", "Starts or finishes recording the request."))

            keyboardButton(.describe) {
                state.ask(state.spoken("Опиши экран", "Describe this screen"))
            } label: {
                actionLabel(state.spoken("Опиши экран", "Describe screen"), icon: "eye", foreground: .white, fill: controlFill)
            }
            .buttonStyle(.plain)

            keyboardButton(.stop) {
                if state.label == .paused { state.resumeFromStop() } else { state.stop() }
            } label: {
                let paused = state.label == .paused
                actionLabel(paused ? state.spoken("Продолжить", "Continue") : state.spoken("Стоп", "Stop"),
                            icon: paused ? "play.fill" : "stop.fill", foreground: paused ? accent : alert,
                            fill: controlFill)
            }
            .buttonStyle(.plain)
            .accessibilityHint(state.spoken("Останавливает речь, запись и задачу или снимает паузу.", "Stops speech, recording and the task, or resumes from pause."))
        }
    }

    private func actionLabel(_ text: String, icon: String, foreground: Color, fill: Color) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: icon)
                .frame(width: 17)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 42)
        .background(fill, in: RoundedRectangle(cornerRadius: 5))
    }

    private func confirmationBlock(_ confirmation: BuddyModel.Confirm) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.spoken("Подтвердите действие", "Confirm the action"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(confirmation.summary).fixedSize(horizontal: false, vertical: true)
            HStack {
                keyboardButton(.cancel) {
                    if state.overlay.model.confirm?.id == confirmation.id { state.overlay.model.answerConfirm(false) }
                } label: {
                    Text(state.spoken("Отмена", "Cancel"))
                }
                keyboardButton(.confirm) {
                    if state.overlay.model.confirm?.id == confirmation.id { state.overlay.model.answerConfirm(true) }
                } label: {
                    Text(state.spoken("Подтвердить", "Confirm"))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card, in: RoundedRectangle(cornerRadius: 8))
    }

    private var answerBlock: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(state.answerIsProblem ? state.spoken("Что случилось", "What happened") : state.spoken("Последний ответ", "Last answer"))
                    .font(.headline)
                    .foregroundStyle(state.answerIsProblem ? alert : muted)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if state.spokenAnswer != nil {
                    keyboardButton(.repeatAnswer) { state.repeatLastAnswer() } label: {
                        Label(state.spoken("Повторить", "Repeat"), systemImage: "arrow.counterclockwise")
                            .font(.callout)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(accent)
                    .accessibilityLabel(state.spoken("Повторить ответ", "Repeat answer"))
                }
            }
            if let answer = state.spokenAnswer {
                Text(answer).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else {
                Text(state.spoken("Ответ появится здесь.", "Answers appear here."))
                    .foregroundStyle(muted)
            }
            if state.premiumEnabled && state.answerIsProblem && !state.describing && confirmation == nil {
                keyboardButton(.advice, enabled: !state.requestingAdvice) { state.offerAdvice() } label: {
                    Label(state.spoken("Совет GPT", "Ask GPT"), systemImage: "sparkle")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(card, in: RoundedRectangle(cornerRadius: 8))
    }

    private var askField: some View {
        let prompt = state.spoken("Спроси или дай команду", "Ask a question or give a command")
        let ready = !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                if state.draft.isEmpty {
                    Text(prompt).foregroundStyle(muted)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextField("", text: $state.draft)
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .focused($focus, equals: .command)
                    .onSubmit { state.ask(state.draft) }
                    .accessibilityLabel(prompt)
            }
            keyboardButton(.send, enabled: ready) {
                state.ask(state.draft)
                focus = .command
            } label: {
                Image(systemName: "arrow.up").font(.headline)
                    .foregroundStyle(ready ? canvas : muted)
                    .frame(width: 32, height: 32)
                    .background(ready ? accent : controlFill, in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.spoken("Отправить", "Send"))
        }
        .padding(.leading, 12)
        .padding([.vertical, .trailing], 5)
        .background(canvas, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focus == .command ? accent : muted.opacity(0.32)))
    }

    private func recognizedSpeech(_ speech: String, final: Bool) -> some View {
        let title = final ? state.spoken("Распознано", "Recognized speech")
            : state.spoken("Распознаю", "Transcribing")
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(muted)
            Text(verbatim: speech)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            keyboardButton(.settings, action: openSettings) {
                Label(state.spoken("Настройки", "Settings"), systemImage: "gearshape")
            }
            .buttonStyle(.plain)
            Spacer()
            speakToggle
            keyboardButton(.quit) { NSApp.terminate(nil) } label: {
                Image(systemName: "power").frame(width: 30, height: 30)
                    .background(card, in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.spoken("Выйти", "Quit"))
            .help(state.spoken("Выйти из Monsee", "Quit Monsee"))
        }
        .foregroundStyle(muted)
    }

    private var shortcutHint: String {
        let talk = state.companion.talk.display
        return state.spoken("Удерживайте \(talk), чтобы говорить · Esc дважды — стоп",
                            "Hold \(talk) to talk · Escape twice to stop")
    }

    private var statusLine: String {
        if state.listening { return state.spoken("Слушаю", "Listening") }
        if state.label == .thinking, let status = state.planningStatus { return status }
        switch state.status {
        case .off: return state.spoken("Нет связи", "Not connected")
        case .connecting: return state.spoken("Подключаюсь", "Connecting")
        case .unreachable: return state.spoken("Нет связи", "Not reachable")
        case .connected:
            let label = state.menuBarActivity.displayLabel
            if label == .paused { return state.spoken("На паузе", "Paused") }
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
