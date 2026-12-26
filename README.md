# MacLocker

**Make time for homework, not another argument about screen time.**

MacLocker is a local parental-control remote designed to give a child a short break from games on the family Mac. From an iPhone, a parent can choose a time limit, check the remaining time, extend a break or end it early.

No cloud account. No internet service. No Mac administrator password on the phone.

> [!IMPORTANT]
> **Development preview, not yet available on the App Store.** The current apps run in simulation by default. The experimental Mac helper is restricted to a disposable test account; reliable remote locking of an active macOS session has not yet been demonstrated. Do not use this preview to lock a real child's account.

## A break in three steps

1. **Connect.** Open MacLocker on the family Mac and scan its private pairing QR code with your iPhone.
2. **Choose a break.** Pick 5, 10, 15, 30, 45 or 60 minutes, or a custom duration up to two hours.
3. **Stay in control.** Check the countdown, extend the break or unlock early. The Mac owns the timer, so there is no need to keep the phone app open.

These controls are available to explore in the demo and simulation today. The goal for the production version is to pause access without closing open apps or documents, and without affecting the parent's account.

## Built for the family Mac

- **Local by design:** Wi-Fi or Ethernet on the same local network, with Bluetooth LE as an alternative. No external server.
- **Private pairing:** each phone gets its own encrypted access key; the Mac administrator can revoke it.
- **One simple remote:** native iPhone and Mac interfaces instead of a remote desktop or a screen-monitoring service.
- **Clear state:** distinguish Mac-confirmed status from a phone-side estimate or lost connection.

## Get started

MacLocker consists of two apps: the **Mac companion** (macOS 13+) and the **Parent Remote** (iOS 16+).

- [Install and set up the Mac companion](docs/INSTALLATION.md)
- [Pair an iPhone and try the safe demo](docs/INSTALLATION.md#pair-your-iphone)
- [Troubleshoot or recover access](docs/INSTALLATION.md#troubleshooting-and-recovery)

The preview currently requires Xcode to build the apps from source. An App Store release and prebuilt Mac installer are not available yet.

## For developers

[Build and test](docs/DEVELOPMENT.md) · [Architecture and design](docs/DEVELOPMENT.md#architecture) · [Physical-device validation](docs/HARDWARE-TESTS.md) · [Product intents](.idd/intent/INDEX.md) · [CI](https://github.com/DimonSmart/MacLocker/actions)
