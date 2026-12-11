# AbacusPad

An iPad app that runs the **Abacus.AI CLI** inside a local **Alpine Linux**
container, with a chat screen on top. Built on the open-source
[Swipterm](https://github.com/swipt-automation/Swipterm) project (GPLv3):
its ARM64 emulator, its Alpine rootfs support and its Ghostty terminal.

This is an unofficial fork. It is not made by or endorsed by the Swipterm
authors or by Abacus.AI.

## What it does

- A chat screen: type a message, the app runs `abacusai -p "<message>"` in the
  Alpine guest and shows the answer as a chat bubble.
- The full terminal is one tap away (terminal button in the top bar).
- "Install CLI in Alpine" installs Node.js and `@abacus-ai/cli` in the guest.
- The Abacus API key can be saved in the app and is passed to the CLI as
  `ABACUS_API_KEY`, so `/login` is not needed.

## Build an unsigned IPA

Push to `main`. GitHub Actions runs `.github/workflows/ipa.yml` on a macOS
runner and uploads `AbacusPad-unsigned-ipa` (a zip with
`AbacusPad-unsigned.ipa`).

To install: sign the IPA with AltStore, Sideloadly or TrollStore.
An unsigned IPA cannot be installed on a stock iPad without a signing tool.

## License

GPLv3, same as Swipterm. See `LICENSE`.
