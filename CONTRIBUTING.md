# Contributing to ring

Thanks for helping improve `ring`. Keep changes small, direct, and grounded in observable behavior on macOS.

## Design principles

- **SIP-on is required.** Never depend on disabling System Integrity Protection, injecting code into Dock/WindowServer, or bypassing macOS security boundaries.
- **Keep the core pure Swift.** Layout, tree invariants, config parsing, policy, and IPC live in pure Swift targets (`RingModel`, `RingTree`, `RingRender`, `RingLang`, `RingPolicy`, `RingIPC`) with no AppKit or SkyLight imports so they test fast and deterministically without touching a screen.
- **Degrade cleanly.** Private SkyLight capabilities are probed at runtime (`RNCapabilities`). If a macOS update changes or removes a private symbol, `ring` must fall back cleanly instead of crashing.
- **Optimize for readability.** Prefer small, targeted diffs, plain loops and `if` statements, and clear domain names over speculative abstractions or single-caller wrappers. Validate inputs at system boundaries (CLI, config, IPC, AX/SkyLight); trust internal types inside.

## Getting started

1. Fork or clone the repository and branch off `main`:

   ```sh
   git fetch origin --prune
   git checkout -b fix/short-description origin/main
   ```

2. Build and run the headless test suite:

   ```sh
   just build
   just test
   ```

   Without `just`:

   ```sh
   swift build
   swift test --skip RingPrivateTests --skip RingAXTests --skip RingInputLiveTests
   ```

3. See [docs/development.md](docs/development.md) for architecture details, local signing, and live desktop testing.

## Testing requirements

- **Headless suite (`just test`)** must pass on every PR. Most window manager behavior can and should be tested deterministically in `RingAppTests` using `Harness` and `FakeDesktop`.
- **Regression tests:** every bug fix should include a test that fails before the fix and passes after.
- **Tree changes:** if you modify `RingModel` or `RingTree`, also run the randomized tree invariant soak test:

  ```sh
  just soak 200
  ```

- **macOS integration changes:** if you touch `RingPrivate`, `RingAX`, `RingInput`, or `RingOverlay`, run the relevant live suite on an unlocked macOS 15+ machine with Accessibility granted to your terminal and no other tiling window manager running:

  ```sh
  just test-live
  ```

## Commit messages and pull requests

Use [Conventional Commits](https://www.conventionalcommits.org/) with a lowercase type, an area scope (`spaces`, `overlay`, `windows`, `tree`, `ipc`, `lang`, `input`, `menu`, `agent`, `docs`), and a concise title (at most ~72 characters) describing the **resulting behavior**:

```text
fix(windows): a window goes into macOS full screen and back to its place
feat(menu): add live border customizer with color selectors
perf(ipc): stream tree JSON directly into a byte buffer
```

For non-trivial commits, add a short prose body (wrapped at ~72 columns) stating what was wrong or missing and what happens now.

In pull requests:

- Open with one or two sentences describing the user-visible problem or goal.
- Summarize the concrete fix.
- List the exact tests you ran and their results, and note anything that could not be verified locally (for example, multi-monitor or live AX paths).
- Do not commit build outputs (`build/`, `dist/`), local benchmark scratch files, or machine-specific paths.
