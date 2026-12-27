import FreefallCore
import SwiftUI

struct MonseeModelStatus: View {
    var russian = false
    @ViewState private var ready: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Qwen3-VL 4B Instruct · Ollama").font(.headline)
            if let ready {
                Text(ready ? availableText : unavailableText)
                    .font(.callout)
                Button(russian ? "Проверить снова" : "Check again", action: refresh)
            } else {
                ProgressView(russian ? "Проверяю локальную модель…" : "Checking local model…").controlSize(.small)
            }
        }
        .onAppear(perform: refresh)
    }

    private var availableText: String {
        russian ? "Модель доступна на этом Mac" : "Available on this Mac"
    }

    private var unavailableText: String {
        russian ? "Откройте Ollama и проверьте, что модель Qwen установлена."
            : "Open Ollama and make sure Qwen is installed."
    }

    private func refresh() {
        ready = nil
        AppState.pulledOllamaModels(baseURL: MonseeApp.ollamaURL) { models in
            ready = models.contains(MonseeApp.model)
        }
    }
}
