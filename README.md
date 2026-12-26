<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/monsee-logo-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/monsee-logo.png">
    <img alt="Monsee" src="assets/monsee-logo-dark.png">
  </picture>
</p>

# Monsee

Monsee helps blind and low-vision users understand and control their Mac by voice. Ask it to describe the screen, read a list, open an app or select a contact. You can speak or type in English or Russian.

**Press Esc twice or choose Stop to interrupt Monsee.** Review the target before confirming sensitive actions such as sending a message or moving a file.

## Get started

Use macOS 14 or later on Apple silicon. Install Xcode Command Line Tools with Swift 6, [uv](https://docs.astral.sh/uv/) or Python 3.12–3.13, and [Ollama](https://ollama.com/). Start Ollama before building.

The default branch contains the original Monsee release. For the **[Monsee 2.0 preview](https://github.com/dauletjum/Monsee/tree/work/monsee-hybrid-brain)** with photo questions and optional GPT planning, run the following in Terminal.

```bash
git clone --branch work/monsee-hybrid-brain https://github.com/dauletjum/Monsee.git Monsee2
cd Monsee2
ollama pull qwen3-vl:4b-instruct
make app
open app/build/Monsee.app
```

The preview has its own settings and macOS permissions. Quit the original app first so the two versions don’t compete for shortcuts or the USB controller.

In **System Settings → Privacy & Security**, grant Screen Recording for screen descriptions, Accessibility for control, and Microphone for voice commands. Restart Monsee after granting screen access. Complete the local speech model setup in **Settings → Voice**.

## Try it

Hold the Talk shortcut shown in the main window, or type a request.

- **“What’s in this photo?”** Monsee uses the visible image to describe the scene.
- **“Select the third contact.”** Monsee locates the row using text recognition and targets its center.
- **“Что изменилось на экране?”** Monsee compares visible text with the previous check.

An optional Arduino Uno controller supports four commands over USB. S4 describes the screen, S8 records a command, S12 repeats the answer and S16 stops the current task.

## Local processing and Premium

After setup, core features work offline. Qwen3-VL 4B runs through Ollama, Parakeet v3 recognizes speech and Piper reads replies aloud. Screen images and voice recordings stay on your Mac.

In the preview, **Premium is on by default. Automatic GPT planning requires separate consent** in Settings → Model. Both GPT features use Codex CLI signed in with a ChatGPT account. Plan limits apply.

- **Automatic planning** lets GPT suggest a strategy for complex tasks or when a local approach fails. For “Compare the latest messages,” GPT receives categories such as *locate*, *compare*, *message* and *latest*, plus a retry flag. Monsee keeps the original request, names, message contents and conversation history on your Mac. Qwen checks the screen locally and Monsee handles the actions. If GPT is unavailable, planning continues locally.
- **Ask GPT** shows a general VoiceOver question for you to approve before sending. Monsee reads the advice aloud.

Switching off Premium clears consent for automatic planning.

[Build and test guide](DEVELOPMENT.md) · [MIT license](LICENSE)
