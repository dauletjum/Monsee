<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/monsee-logo-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/monsee-logo.png">
    <img src="assets/monsee-logo.png" alt="Monsee" width="360">
  </picture>
</h1>

# Monsee

Monsee is a local macOS assistant for blind and low-vision users. It describes the screen, answers questions about what is visible, and carries out spoken requests. Screen analysis and the user's voice stay on this Mac.

The main window has Describe screen, Talk, Stop, Speech on/off, and the last answer. `make app` builds `app/build/Monsee.app`.

[Continue development](HANDOFF.md) · [Build and test](DEVELOPMENT.md) · [Specification](docs/monsee/SPEC.md)

## Tech stack

| Layer | What Monsee uses |
| --- | --- |
| App | Swift package in `app/`, macOS 14 or later, Apple silicon. Bundle id `io.github.dauletjum.monsee`. |
| Brain | Python coordinator in `src/freefall/`, started by the app on `ws://127.0.0.1:8780/v1/session`. |
| Protocol | JSON events in `protocol/` between the Swift client and the brain. |
| Screen | ScreenCaptureKit captures the current display. The whole screen is the default. |
| Text on screen | Apple Vision OCR, Russian and English. Layout is grouped by text coordinates. |
| Planner | `qwen3-vl:4b-instruct` through Ollama at `127.0.0.1:11434`. |
| Speech to text | Local Parakeet v3 (`--stt parakeet:v3`). |
| Speech | Local Piper: Irina `ru_RU` and Amy `en_US`, stored in `~/Library/Application Support/Monsee/tts`. |
| Actions | Drive mode: the real pointer clicks. Before a click, the app under the point is brought forward. |
| List and name clicks | A request such as “select the third contact” or a visible name is resolved from OCR boxes. The click goes to the center of that box. |
| Describe | One local vision call. The first sentence is spoken before the full answer finishes. |
| After a command | Monsee says what it did or what failed, then describes the screen with the same request as Describe screen. |
| Stop | The Stop button, or Esc twice. |
| Dev model | Separate from the app. Do not run `qwen3-coder:30b` together with the vision model. |

## Build

Needs the Command Line Tools, Python 3.11 or later, and Ollama with `qwen3-vl:4b-instruct`.

```bash
git clone https://github.com/dauletjum/Monsee && cd Monsee
ollama pull qwen3-vl:4b-instruct
make app
open app/build/Monsee.app
```

The app starts its own brain. The brain log is `~/Library/Logs/Monsee/brain.log`.

Grant Screen Recording, Accessibility, and Microphone to **Monsee** in System Settings. After Screen Recording, quit and reopen the app.

## Use

- **Describe screen** captures a fresh frame and speaks 2–4 sentences.
- **Talk** listens for a question or a command.
- A named control, link, or list row is found by the text on screen. The model is not asked to guess the click point.
- “Open the browser”, a web search, and a plain `https://` link run directly.
- If a command fails, Monsee says so, then describes what is on the screen.

## Safety

Screen text, sites, and documents are untrusted. Sending, deleting, paying, and entering credentials ask first. Stop, or Esc twice, ends the current action.

## Tests

```bash
make test-swift
make test-python
```

## License

MIT. See [LICENSE](LICENSE).
