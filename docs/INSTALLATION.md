# Install and set up MacLocker

[Back to MacLocker](../README.md)

> **Development preview:** Start in Simulation. The demo and simulated restrictions do not change macOS authentication or lock the screen. App Store distribution and a prebuilt Mac installer are not available yet. Do not enable experimental policy on a real child's account.

## What you need

- A Mac running macOS 13 or later and a local parent administrator account.
- A compatible Xcode installation with macOS and iOS 16+ SDK/runtime support.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), which creates the Xcode project from the checked-in definition.
- An iPhone running iOS 16 or later for real local-network/BLE tests. An iPhone Simulator can run the app's demo and some virtual tests, but does not establish Bluetooth or camera behavior on hardware.
- An Apple development signing team to install a build on a physical iPhone. The experimental helper and background registration also require appropriate signing and system approval; do not work around those requirements.

## Install the Mac companion

Until signed installers are distributed, build directly from source. Open Terminal in the parent's administrator session:

```bash
git clone https://github.com/DimonSmart/MacLocker.git
cd MacLocker
brew install xcodegen
xcodegen generate
open MacLocker.xcodeproj
```

This assumes the source is on the repository's default branch. To try an open preview branch before it is merged, clone that branch explicitly with `git clone --branch <branch-name> https://github.com/DimonSmart/MacLocker.git` instead.

1. In Xcode, select the **MacCompanion** scheme and **My Mac** destination.
2. Build and run (Command-R). If Signing & Capabilities requests a team, select your development team.
3. For a repeatable local setup, locate the built `MacLocker.app` under Xcode's Products, and copy it to Applications as the parent administrator if desired. For a hardware lab, keep the app and helper in a trusted, administrator-controlled location, not a child-writable shared folder.
4. Open MacLocker in the **parent's** administrator session. Grant Local Network/Bluetooth access if macOS requests it. Never run the network host application as root.

No privileged helper is registered automatically at this stage.

### Choose an account

1. In **Account setup**, choose **Demo child** or a listed local standard account. Select **Simulation**, then **Apply**.
2. For testing actual local account selection, create a separate, disposable local standard account named `maclocker-test` in System Settings → Users & Groups. Keep a known, working administrator account and don't grant the disposable account administrator access.
3. Check **Current restriction**. It must visibly say that simulation does not lock the real Mac.
4. Check **Local transports**. Wi-Fi and Bluetooth may become available independently. The account and transport availability depend on the current macOS session and OS permissions.

Keep MacLocker running in the parent session while using the remote. The app can continue after its window is closed; **Quit** stops its network and BLE hosts. **Open at login** is an optional setting for launching in the parent's login session. It does not guarantee reachability after switching users, sleep or restart; those cases are [hardware validation tasks](HARDWARE-TESTS.md).

## Install the iPhone remote

Until the App Store release, run the iPhone application from the same Xcode project:

1. Connect the iPhone to the Mac and follow normal Xcode device setup and signing prompts. If Xcode says the bundle identifiers cannot be provisioned, choose identifiers available to your development team in your local project configuration.
2. Select the **ParentRemote** scheme and your device, then build and run (Command-R).
3. Grant camera access for QR scanning, Local Network for Bonjour/Wi-Fi, and Bluetooth access when prompted. The app can also accept a pairing code pasted into its pairing sheet.
4. If you only want to explore the interface, choose **Explore demo**. Demo mode requires no Mac connection or privileges.

Do not bypass OS signing or privacy prompts.

## Pair your iPhone

Put both devices on the same local network for Wi-Fi discovery. The Mac can be connected by Ethernet. Bluetooth can be used as an alternative when enabled on both devices; hardware compatibility and operation through user switching are still being validated.

1. On the Mac, open **Pairing & access** and click **Generate pairing QR**.
2. On the iPhone, choose **Pair a Mac** and scan the displayed private QR code. The invitation expires after five minutes and can be claimed once. Treat it as a secret: don't send it in messages, publish screenshots or paste it into logs.
3. Wait for the Mac-confirmed status. Confirm the intended account and the **SIMULATION** indicator. If the phone has not confirmed status, refresh it before sending a command.
4. Try a short simulated restriction, extend it, or choose **Unlock**. The Mac maintains an authoritative deadline; an offline phone shows estimates, not proof that the account is restricted or available.

If pairing fails, cancel any old invitation and generate a new one. A previously used invitation should not enroll a new phone.

To revoke a device, click **Revoke** next to it in the Mac's **Authorized phones** section. Forgetting the Mac on the iPhone removes the local key only; revoke access on the Mac as well if the phone is lost or replaced. Revocation does not end an active restriction.

## Optional hardware lab

This is **not normal installation**. The privileged helper experiments with a short OpenDirectory authentication policy on the disposable standard account `maclocker-test` only (maximum 120 seconds). It is not a verified mechanism for silently locking an existing graphical session or blocking all alternative unlock paths.

Do not use it with a real child account. Follow the mandatory safeguards, build instructions, recovery rehearsal and manually observed tests in [Physical-device verification](HARDWARE-TESTS.md). No helper registration, root commands or system policy changes are necessary for Simulation.

## Troubleshooting and recovery

| Symptom | What to do |
| --- | --- |
| iPhone cannot discover the Mac | Ensure the companion is open, not quit, and Local Network permission is granted on both devices. Check they share a network, rather than an isolated guest network. |
| Bluetooth unavailable | Enable Bluetooth and grant its privacy permission on both devices. Keep the Mac and iPhone nearby. If available, try Wi-Fi instead. |
| QR expired or not accepted | Generate a new private invitation on the Mac. Scan it immediately, or paste a code obtained securely. |
| Phone shows an uncertain/offline state | Refresh status. Do not repeatedly start a new timer if the last command's result is unconfirmed. |
| No real locking in simulation | This is intentional. Demo/Simulation are not system enforcement. |
| Phone lost | Revoke its access locally in the Mac app and generate a fresh invitation only for an authorized replacement. |

### Remove the preview safely

In Simulation, unlock or let the timer finish, revoke paired phones, turn off **Open at login** if enabled, quit the Mac app and remove the development app bundle. Remove the iPhone app normally.

If the opt-in lab helper was ever used, **recover before quitting or removing the helper/app**. From the separate administrator session, use the exact trusted helper executable built for the lab, not an arbitrary download:

```bash
POLICY="/absolute/trusted/build/path/MacLockerPolicy"
sudo "$POLICY" recover
sudo "$POLICY" status
```

Recovery works without the phone, network, BLE or a running helper daemon. It removes the MacLocker-owned lab rule and disarms the lab. Verify that status reports no active deadline or owned policy, and that the disposable account can authenticate normally. If a helper was started in a separate Terminal, stop it only after successful recovery. If the experimental service was explicitly registered, disable it in System Settings → General → Login Items (use the normal corresponding ServiceManagement unregistration flow when available). Do not assume deleting a bundle unregisters its background service; the lab's installed-service removal is itself a [required acceptance test](HARDWARE-TESTS.md#release-decision-gates).

If recovery fails or a non-test account is affected, keep the administrator session, executable and root state intact. Follow the [hardware recovery safeguards](HARDWARE-TESTS.md#immediate-stop-conditions); never clear all directory policies, change passwords, disable FileVault or remove the recovery executable as a workaround.
