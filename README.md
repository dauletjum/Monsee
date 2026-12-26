<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/monsee-logo-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/monsee-logo.png">
    <img alt="Monsee" src="assets/monsee-logo-dark.png">
  </picture>
</p>

# Monsee 2.0 MVP

Monsee is a macOS application designed to make computers more accessible to people with visual impairments. It uses artificial intelligence to understand what is displayed on the screen, describe it aloud, and interact with the interface through spoken commands.

Instead of relying on visual elements to navigate a computer, users can simply ask Monsee what is on their screen, request information about a particular window, or tell it to perform an action. Whether it's reading a list of contacts, opening a browser, or clicking a specific element, Monsee turns everyday computer interactions into a conversation.

All screen captures and voice recordings are processed locally on the device, keeping this information on the user's computer.

## How It Works

Monsee combines computer vision, speech recognition, and text-to-speech technologies to understand and interact with the macOS interface.

When a user makes a request, Monsee captures the current screen and analyzes its contents. It can then provide a spoken description, answer questions about visible elements, or carry out the requested action using the actual mouse pointer.

Some of the things Monsee can do include:

- Describe the contents of the screen.
- Read and explain text displayed in windows, lists, and webpages.
- Open applications, browsers, and links.
- Locate and click visible interface elements.
- Select specific entries in a list using their position.
- Stop an action immediately when requested.

Responses are streamed as they are generated, so the first part of a description can be heard before the entire response is ready. If an action fails, Monsee explains what went wrong and provides an updated description of the screen.

## Getting Started

### Requirements

Before installing Monsee, make sure your system meets the following requirements:

- A Mac with Apple silicon.
- Apple Command Line Tools.
- Python 3.11 or later.
- [Ollama](https://ollama.com) with the `qwen3-vl:4b-instruct` model.

### Installation

Clone the repository and navigate to its directory:

```bash
git clone https://github.com/dauletjum/Monsee
cd Monsee
```

Download the required AI model and build the application:

```bash
ollama pull qwen3-vl:4b-instruct
make app
```

Once the build is complete, launch Monsee:

```bash
open app/build/Monsee.app
```

Monsee automatically starts its local helper process when launched. Its logs can be found at `~/Library/Logs/Monsee/brain.log`.

### Permissions

On the first launch, macOS will require you to grant Monsee access to several system features. Enable the following permissions in System Settings:

- Screen Recording
- Accessibility
- Microphone

After granting Screen Recording access, restart the application for the changes to take effect.

## Using Monsee

You can interact with Monsee either by holding the talk shortcut and speaking or by typing a request directly into its window. Both Russian and English are supported.

Here are a few examples of commands you can try:

- "Describe the screen."
- "What does this window say?"
- "Open Safari."
- "Click Search."
- "Select the third contact."

Monsee can also be interrupted at any time. Press Esc twice or use the stop control in the application window to stop the current operation.

## Safety and Privacy

Monsee Premium is on by default. Automatic GPT planning is off until you consent in Settings → Model. When enabled, local Qwen classifies planning requests. For complex tasks or recoverable failures, Codex receives only abstract action and object categories, constraints and a retry flag. GPT proposes a strategy. Qwen checks the current screen locally and executes through the usual safety checks. The original request, screen, voice and history are never attached. If GPT is unavailable, planning stays local. Switching off Premium clears automatic consent.

The separate Ask GPT button still asks before sending a general VoiceOver question. Both paths require a signed-in Codex CLI with a ChatGPT account. Plan limits apply.

Accessibility software often needs access to information that users would normally interact with visually. This makes privacy and control particularly important.

Monsee processes screen captures and voice recordings locally on the computer. It also treats text found on websites, documents, and other screen content as untrusted input.

Certain actions, including sending messages, deleting information, making payments, and entering passwords, require explicit user confirmation. Monsee will not perform these operations until the user approves them.

## Technical Overview

Monsee consists of a native macOS application and a local Python process that communicate through a socket connection.

The application is built using Swift, with ScreenCaptureKit handling screen capture. Apple Vision is used to recognize text, while Parakeet handles speech recognition. Spoken responses are generated using Piper, with Irina for Russian and Amy for English.

The project is organized as follows:

- `app/` – Native macOS application and Swift package.
- Python process – Local processing and communication with the application.

For more detailed technical information, see:

- [Build and Test](DEVELOPMENT.md)
- [Handoff Notes](HANDOFF.md)
- [Technical Specification](docs/monsee/SPEC.md)

To run the test suites:

```bash
make test-swift
make test-python
```

## License

Monsee is distributed under the MIT License. See [LICENSE](LICENSE) for details.

Monsee is based on [Freefall](https://github.com/walidboulanouar/freefall/tree/main).
