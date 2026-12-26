# MacLocker

**A local parental-control remote for a family Mac.**

Pause a child's screen time to finish homework, without relying on a cloud server or sharing the Mac administrator's password. One Mac companion, one iPhone remote. A single encrypted protocol works over the local network or Bluetooth LE.

> **Development / hardware-validation build.** Simulation is enabled by default and does not change macOS authentication. A separate opt-in, time-bounded lab helper is restricted to a disposable standard account named `maclocker-test`. It experiments with OpenDirectory authentication policies; it is **not yet a proven graphical session lock**. Do not apply it to a real child account until the physical acceptance tests pass.

## What is prepared

- Native SwiftUI settings and remote: select a local standard account, pair with QR, see the active connection, revoke paired phones, request a timed pause, extend or unlock.
- Wi-Fi (including Ethernet on the Mac): automatic Bonjour discovery, TCP frames and authenticated encrypted messages.
- Bluetooth LE alternative: GATT write / notify, shared frame format, automatic Wi-Fi-first fallback using the exact same request.
- Shared Swift package: authenticated encryption, command correlation, bounded length framing, durable deadlines, revision checks, duplicate-command receipts and deterministic simulation.
- Isolated administrative helper: local Unix domain socket, verifies parent UID and disposable child identity, absolute deadline, owner-scoped account policy, recovery and restart cleanup. The helper is not installed or started automatically.
- Physical-device experiment kit and documented evidence requirements.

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

The Mac, not the phone, decides whether a restriction is active and when it expires. Mutations use a revision, and retries carry the original request identity. Pairing is a local invitation; each phone has a unique key and can be revoked independently. The privileged helper has no network listener. The intended production session lock and its use through fast-user switching remain gated on physical validation.

## Build and run

Requirements: a Mac running macOS 13 or later, compatible Xcode with the iOS 16+ SDK/runtime installed, and [XcodeGen](https://github.com/yonaskolb/XcodeGen). For the phone, use a physical iPhone and your Apple developer signing team; simulation is also available on iOS Simulator.

```bash
git clone https://github.com/DimonSmart/MacLocker.git
cd MacLocker
brew install xcodegen
xcodegen generate
open MacLocker.xcodeproj
```

1. Select the **MacCompanion** scheme and run on My Mac in the parent's administrator session. Start in Simulation, select a standard local account (prefer the disposable account for the hardware test), and generate a temporary invitation.
2. Select **ParentRemote** and a simulator or physical iPhone. On a real iPhone, set your development team in Signing & Capabilities; change the bundle identifiers locally if Xcode says they are unavailable. Enable local-network, Bluetooth and camera permissions when prompted. The iPhone app also has Demo mode and manual paste pairing.
3. Scan the locally displayed invitation. Do not share screenshots of the QR or pairing text. Confirm status, request a timed pause, try extending and early unlock. This is safe in simulation because no macOS authentication or graphical session changes.
4. Only when the parent is present and the recovery rehearsal is complete, proceed to [real-device validation](docs/HARDWARE-TESTS.md).

### Automated checks

```bash
swift test
bash Scripts/verify.sh
```

The verification script runs the shared test suite, generates the Xcode project, builds both apps and the lab helper without signing, runs portable diagnostics tests, and runs iOS tests with fake links in an available iPhone Simulator. The macOS GitHub Actions workflow runs the same script. It does not install a daemon, lock an account, require Bluetooth hardware or test actual Apple authentication.

## Physical-device experiments

Start with the read-only capability probe (no sudo):

```bash
Scripts/experiment-probe.sh maclocker-test
```

The [hardware matrix](docs/HARDWARE-TESTS.md) covers QR, both transports, failover after lost responses, user switching, Touch ID, FileVault, GUI-session behavior, power/sleep, expiry, recovery, privilege boundaries and removal. It explains how to build and use the explicit disposable-account lab helper and how to rehearse recovery. The optional Quartz experiment in `Experiments/SessionLockProbe.swift` is separate from application code; its default mode is read-only.

Never test a real child account or administrator until the lab's recovery and authentication behavior are verified. No system policy or hardware scenario is claimed validated by a successful build or simulation.

## Product intent

This repo uses [Intent-Driven Development](https://github.com/DimonSmart/Intent-Driven-Development). The current intent and acceptance criteria are in [`.idd/intent/`](.idd/intent/INDEX.md). The real-device checklist is operational evidence, not a second product specification.

- IDD-0001: parental restriction and recovery
- IDD-0002: transport and secure pairing
- IDD-0003: architectural decision for Apple-native applications
- IDD-0004: active hardware feasibility spike

See [GitHub Actions](../../actions) for current build and automated test evidence. Physical scenarios need a connected Mac and iPhone.
