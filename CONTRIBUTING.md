# Contributing to Monsee

Use macOS on Apple silicon for changes to the desktop app. See [DEVELOPMENT.md](DEVELOPMENT.md) for the signed build, local model setup and Mac checks.

- Run `make test-protocol` when changing events shared by the Swift app and Python service. Update the [schema](protocol/README.md) and its examples first.
- Run `make ci` for the Swift and Python tests, lint, dependency audit and repository checks. CI also builds the signed development app on macOS.
- Use synthetic frames and fake providers for automated tests. Keep real screenshots, recordings, prompts, credentials and build products outside Git.
- Preserve Stop, permission checks, secure-field masking and confirmation for sensitive actions.
- Confirm the license of new dependencies. Preserve the [MIT license and attribution](LICENSE) when modifying inherited components.

Changes to how the window receives keyboard input or speaks need a separate test on a Mac. Record what was actually tested in [HANDOFF.md](HANDOFF.md).
