# Building, Local Signing, and Contributing

[Back to README](../README.md) · [简体中文 README](../README.zh-CN.md)

## Requirements

- macOS 27 or later on Apple silicon (arm64).
- Xcode with the macOS 27 SDK.
- [Homebrew](https://brew.sh/) for XcodeGen.

## Build and test from source

```sh
git clone https://github.com/ump45nose/MacView.git
cd MacView
brew install xcodegen
make build
```

The Debug app is built under `build/DerivedData/Build/Products/Debug/MacView.app`. Launch it with `make run`.

Run the test suite:

```sh
make test
```

## Local signing and installation

Development builds and Debug self-tests remain ad-hoc signed. Rebuilding them may cause macOS to ask for network-volume access again.

For a stable local installation identity, create the local self-signed certificate once, then build and install a fresh local package:

```sh
scripts/setup-signing.sh
scripts/install.sh local --build
```

The first command may request Keychain authorization. The local installation channel reuses the same `MacView Local Development` identity across builds so network-volume permissions persist across reinstalls, separate from the ad-hoc public distribution channel.

You can also package builds directly with:

- `scripts/package.sh --local` — locally signed build
- `scripts/package.sh --adhoc` — ad-hoc public release archive

## Contributing & privacy checks

Keep personal paths, network addresses, and credentials out of the repository. Optional local network test settings are described in [Fixtures/environment.example.json](../Fixtures/environment.example.json).

Run the generic privacy check before submitting changes:

```sh
scripts/privacy-check --staged --generic-only
```

CI checks generic privacy rules. OCR of changed screenshots runs only in the local pre-push hook, because Vision text recognition is unavailable on GitHub's macOS runners. If you maintain a private, nonempty exact-pattern file at `~/.config/macview/privacy-patterns.txt`, install the repository's pre-push hook:

```sh
scripts/install-hooks.sh
```

The hook checks the history root and outgoing commits and requires the private pattern file. Contributors without that file should use `--generic-only` explicitly for local checks.

## Plugins and scripts

See [Examples/Plugins](../Examples/Plugins/) for working plugin examples (command, remote source, HTML/JavaScript panel, and external image filter) and [PluginSupport/python](../PluginSupport/python/) for the Python helper module.
