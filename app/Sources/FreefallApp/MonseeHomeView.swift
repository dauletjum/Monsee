import FreefallClient
import FreefallCore
import SwiftUI

/// Monsee's main window for a blind user: large spoken controls, no hidden status.
struct MonseeHomeView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var maximumHeight: CGFloat?
    @FocusState private var askFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            speakToggle
            describeButton
            actionRow
            answerBlock
            askField
            footer
        }
        .padding(22)
        .frame(width: 420)
        .frame(maxHeight: maximumHeight)
        .background(P.surface)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                MonseeMark(size: 28)
                Text("Monsee").font(.system(size: 26, weight: .semibold)).foregroundStyle(P.ink)
            }
            Text(statusLine)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(P.ink)
                .accessibilityAddTraits(.isHeader)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Monsee. \(statusLine)")
    }

    private var speakToggle: some View {
        Button {
            state.voiceOn.toggle()
            state.speakNow(state.voiceOn ? "Speech on" : "Speech off")
        } label: {
            Text(state.voiceOn ? "Speech on" : "Speech off")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(state.voiceOn ? .white : P.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(RoundedRectangle(cornerRadius: 12).fill(state.voiceOn ? P.canopy : P.surfaceSunken))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.voiceOn ? "Speech on" : "Speech off")
        .accessibilityHint("Turns spoken answers on or off.")
        .accessibilityAddTraits(state.voiceOn ? .isSelected : [])
    }

    private var describeButton: some View {
        Button {
            state.ask("Describe this screen")
        } label: {
            Text("Describe screen")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(RoundedRectangle(cornerRadius: 14).fill(P.canopyDeep))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Speaks what is on the screen.")
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                state.listening ? state.stopListening() : state.startListening()
            } label: {
                Text(state.listening ? "Stop listening" : "Talk")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(RoundedRectangle(cornerRadius: 12).fill(P.surfaceSunken))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.listening ? "Stop listening" : "Talk")

            Button {
                state.stop()
            } label: {
                Text("Stop")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(RoundedRectangle(cornerRadius: 12).fill(P.cutaway))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Emergency stop")
            .accessibilityHint("Stops speech, listening and the current task.")
        }
    }

    private var answerBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(state.answerIsProblem ? "What happened" : "Last answer")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(P.ink2)
            Text(state.spokenAnswer ?? "No answer yet.")
                .font(.system(size: 17))
                .foregroundStyle(P.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private var askField: some View {
        TextField("Ask a question or give a command", text: $state.draft)
            .textFieldStyle(.plain)
            .font(.system(size: 17))
            .foregroundStyle(P.ink)
            .focused($askFocused)
            .onSubmit { state.ask(state.draft) }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 12).fill(P.surfaceSunken))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(askFocused ? P.canopy : P.hairline, lineWidth: askFocused ? 2 : 1))
            .accessibilityLabel("Ask a question or give a command")
    }

    private var footer: some View {
        HStack {
            Button("Settings", action: openSettings)
                .buttonStyle(.plain)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(P.ink)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(P.ink)
        }
    }

    private var statusLine: String {
        if state.listening { return "Listening" }
        switch state.status {
        case .off: return "Not connected"
        case .connecting: return "Connecting"
        case .unreachable: return "Not reachable"
        case .connected:
            let label = state.menuBarActivity.displayLabel
            if label == .paused { return "Stopped. Talk or describe to continue." }
            return label == .idle ? "Ready" : label.word
        }
    }
}
