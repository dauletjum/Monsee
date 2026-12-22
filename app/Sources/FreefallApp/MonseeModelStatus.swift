import FreefallCore
import SwiftUI

struct MonseeModelStatus: View {
    @State private var ready: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Qwen3-VL 4B Instruct · Ollama").font(.headline)
            if let ready {
                Text(ready ? "Available on this Mac" : "Start Ollama and run `ollama pull qwen3-vl:4b-instruct`.")
                    .font(.callout)
                Button("Check again", action: refresh)
            } else {
                ProgressView("Checking local model…").controlSize(.small)
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        ready = nil
        AppState.pulledOllamaModels(baseURL: MonseeApp.ollamaURL) { models in
            ready = models.contains(MonseeApp.model)
        }
    }
}
