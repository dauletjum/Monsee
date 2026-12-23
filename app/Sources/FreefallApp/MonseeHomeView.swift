import FreefallClient
import FreefallCore
import SwiftUI

/// Monsee's main window: describe, talk, stop, last answer. No Freefall task chrome.
struct MonseeHomeView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var maximumHeight: CGFloat?
    @FocusState private var askFocused: Bool
    @State private var modelReady: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            statusLine
            describeButton
            actionRow
            if let answer = state.answer, !answer.isEmpty {
                answerBlock(answer)
            } else if let current = state.current {
                workingBlock(current)
            }
            askField
            footer
        }
        .padding(22)
        .frame(width: 400)
        .frame(maxHeight: maximumHeight)
        .background(P.surface)
        .onAppear(perform: refreshModel)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            MonseeMark(size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("Monsee").font(.system(size: 22, weight: .semibold)).foregroundStyle(P.ink)
                Text(modelLine).font(.system(size: 13)).foregroundStyle(P.ink2)
            }
            Spacer()
            Text(statusWord).font(.system(size: 13, weight: .medium)).foregroundStyle(P.ink2)
        }
        .padding(.bottom, 18)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Monsee, \(statusWord), \(modelLine)")
    }

    private var statusLine: some View {
        Group {
            if let note = state.brainNote, state.status != .connected {
                Text(note).font(.system(size: 14)).foregroundStyle(P.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 14)
            }
        }
    }

    private var describeButton: some View {
        Button {
            state.ask("Describe this screen")
        } label: {
            Text("Describe screen")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(RoundedRectangle(cornerRadius: 14).fill(P.canopy))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Speaks what is on the screen, starting with the app and its controls.")
        .padding(.bottom, 10)
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                state.listening ? state.stopListening() : state.startListening()
            } label: {
                Text(state.listening ? "Stop listening" : "Talk")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 12).fill(P.surfaceSunken))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.listening ? "Stop listening" : "Talk")

            Button {
                state.stop()
            } label: {
                Text("Stop")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(P.cutaway)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 12).stroke(P.cutaway, lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Emergency stop")
            .accessibilityHint("Stops speech, listening and the current task.")
        }
        .padding(.bottom, 18)
    }

    private func answerBlock(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.answerIsProblem ? "What happened" : "Last answer")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(P.ink3)
            Text(text)
                .font(.system(size: 16))
                .foregroundStyle(P.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.bottom, 16)
        .accessibilityElement(children: .combine)
    }

    private func workingBlock(_ task: TaskRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(statusWord).font(.system(size: 12, weight: .semibold)).foregroundStyle(P.ink3)
            Text(task.title).font(.system(size: 16)).foregroundStyle(P.ink).lineLimit(2)
        }
        .padding(.bottom, 16)
    }

    private var askField: some View {
        TextField("Ask a question", text: $state.draft)
            .textFieldStyle(.plain)
            .font(.system(size: 16))
            .foregroundStyle(P.ink)
            .focused($askFocused)
            .onSubmit { state.ask(state.draft) }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12).fill(P.surfaceSunken))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(askFocused ? P.canopy : P.hairline, lineWidth: askFocused ? 1.5 : 1))
            .padding(.bottom, 16)
            .accessibilityLabel("Ask a question")
    }

    private var footer: some View {
        HStack {
            Button("Settings", action: openSettings)
                .buttonStyle(.plain)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(P.ink2)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(P.ink2)
        }
    }

    private var statusWord: String {
        switch state.status {
        case .off: return "Not connected"
        case .connecting: return "Connecting"
        case .unreachable: return "Not reachable"
        case .connected:
            let label = state.menuBarActivity.displayLabel
            return label == .idle ? "Ready" : label.word
        }
    }

    private var modelLine: String {
        if modelReady == false { return "Local model is not ready" }
        if modelReady == true { return "Local model ready" }
        return "Checking local model"
    }

    private func refreshModel() {
        AppState.pulledOllamaModels(baseURL: MonseeApp.ollamaURL) { models in
            modelReady = models.contains(MonseeApp.model)
        }
    }
}
