# Development guide

[Back to MacLocker](../README.md) · [Installation and pairing](INSTALLATION.md)

## Architecture

```mermaid
flowchart LR
    iPhone["Parent Remote (iPhone)\nSwiftUI + Keychain"]
    Mac["Mac Companion\nSwiftUI + pairing"]
    Core["Policy engine\nrevision, timer, receipts"]
    Sim["Simulation\nno system effect"]
    Lab["Opt-in lab helper\nprivileged, local IPC"]
    Child["Disposable test account\nOpenDirectory policy"]
    iPhone <-->|Bonjour / TCP| Mac
    iPhone <-->|BLE GATT| Mac
    Mac --> Core
    Core --> Sim
    Core --> Lab
    Lab --> Child
```

The shared Swift package implements authenticated encryption, request correlation, bounded framing, durable deadlines, revision checks and duplicate mutation receipts. Wi-Fi uses Bonjour discovery and TCP. BLE uses GATT writes and notifications with the same framing and an authenticated reply. Wi-Fi-first fallback retries the same logical request, not a new mutation.

The Mac decides whether a restriction is active and when it expires. Pairing is a local invitation; each phone gets a unique key and can be revoked independently. The privileged lab helper has no network listener. It verifies the configured parent UID and disposable account identity, stores a bounded absolute deadline, modifies only its own authentication rule, and supports explicit recovery and restart cleanup.

The intended production graphical lock and fast-user-switching behavior are **not yet validated**. The separate physical-device test gate prevents a passing build or simulation from being represented as proof of enforcement.

## Build and test

Use the [source installation instructions](INSTALLATION.md#install-the-mac-companion) to generate the Xcode project. Schemes:

- `MacCompanion`: macOS SwiftUI app.
- `ParentRemote`: iOS SwiftUI app and its tests.
- `MacLockerPolicyLab`: experimental local helper executable.

On a Mac:

```bash
swift test
bash Scripts/verify.sh
```

The verification script runs the shared Swift tests, generates the Xcode project, builds both apps and the lab helper without signing, runs portable diagnostics tests, compiles the isolated Quartz probe, and runs iOS tests with fake links in an available iPhone Simulator. The macOS GitHub Actions workflow runs the same script. It does not install a daemon, lock an account, confirm Bluetooth hardware behavior, or establish actual Apple authentication enforcement.

## Physical-device experiments

See [Hardware verification](HARDWARE-TESTS.md). The read-only capability probe is `Scripts/experiment-probe.sh maclocker-test`; the separate Quartz experiment source is [SessionLockProbe.swift](../Experiments/SessionLockProbe.swift). Both are separate from the production enforcement path. No modification to actual account policy should be attempted before the independent recovery rehearsal.

## Product intent

The repository uses [Intent-Driven Development](https://github.com/DimonSmart/Intent-Driven-Development). Product requirements and acceptance criteria are maintained in [the intent index](../.idd/intent/INDEX.md), not duplicated as additional specifications here. The hardware checklist records operational evidence and unresolved feasibility.

[GitHub Actions](https://github.com/DimonSmart/MacLocker/actions) reports current automated evidence; the hardware checklist distinguishes physical observations from automated results.
