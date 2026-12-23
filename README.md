<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/monsee-logo-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/monsee-logo.png">
    <img src="assets/monsee-logo.png" alt="Monsee" width="360">
  </picture>
</h1>

# Monsee

Monsee is a Mac app for people who cannot rely on sight. It looks at the screen, says what is there, and can carry out a spoken request.

Ask it to describe a window, read a list, open the browser, or click a name you can see. It answers out loud. The picture of the screen and the recording of your voice stay on this computer.

## What it does

You talk to Monsee, or type a request. It reads the current screen and replies in a few sentences. If you ask it to act, it moves the real pointer and clicks.

A few things it is built for:

- Describe what is on the screen.
- Answer a question about a window, a list, or a page.
- Open an app, the browser, or a link.
- Click a visible name, or a numbered row in a list.
- Stop at once.

The first sentence of a description starts before the whole answer is ready. If a command fails, Monsee says what went wrong and then describes the screen again.

## Install

You need a Mac with Apple silicon, the Command Line Tools, Python 3.11 or later, and [Ollama](https://ollama.com) with `qwen3-vl:4b-instruct`.

```bash
git clone https://github.com/dauletjum/Monsee && cd Monsee
ollama pull qwen3-vl:4b-instruct
make app
open app/build/Monsee.app
```

Monsee starts its own local helper. The log is `~/Library/Logs/Monsee/brain.log`.

In System Settings, allow Screen Recording, Accessibility, and Microphone for **Monsee**. After Screen Recording, quit the app and open it again.

## Use

Hold the talk shortcut, or type in the window. Speak in Russian or English.

Useful requests:

- “Describe the screen.”
- “What does this window say?”
- “Open Safari.”
- “Click Search.”
- “Select the third contact.”

Stop with Esc twice, or with the stop control in the window.

## Safety

Text on the screen, on websites, and in documents is not trusted. Sending, deleting, paying, and typing a password ask first. Nothing in those cases happens until you confirm.

## For developers

The Mac app is a Swift package in `app/`. A Python process on this Mac talks to it over a local socket. Screen capture uses ScreenCaptureKit. Text is read with Apple Vision. Speech recognition is Parakeet. Spoken replies use Piper, with Irina for Russian and Amy for English.

More detail: [build and test](DEVELOPMENT.md), [handoff notes](HANDOFF.md), [specification](docs/monsee/SPEC.md).

```bash
make test-swift
make test-python
```

## License

MIT. See [LICENSE](LICENSE).
