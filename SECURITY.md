# Security

Report vulnerabilities privately to the repository maintainers. Include the version, a minimal reproduction and synthetic data where possible.

Monsee's desktop app uses a local service over loopback. The screen, speech and original command stay on the Mac. With automatic planning enabled separately in settings, GPT receives task categories from a fixed vocabulary. The local app checks the resulting plan before acting.

- Monsee requires macOS grants for microphone, screen recording and Accessibility. Review them under **Settings → Privacy**.
- Press Escape twice or choose **Stop** to cancel the current task. Sensitive actions require confirmation.
- Secure fields are masked before capture. If the focused field cannot be checked safely, Monsee withholds the frame.
- Diagnostic logs can contain local context. Review them before sharing.
