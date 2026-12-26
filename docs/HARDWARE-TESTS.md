# MacLocker: real-device verification

**State:** these procedures are prepared, not executed on Apple hardware. A passing Swift unit test or iOS Simulator run does not establish that a macOS account is prevented from unlocking, or that BLE survives fast user switching. Record each result against the OS build and application commit.

## Why a separate experiment is necessary

- **Directory policy is not a GUI session lock.** The public [OpenDirectory ODRecord API](https://developer.apple.com/documentation/opendirectory/odrecord) supports reading, adding and removing account policies and checking credentials. The [OpenDirectory C API](https://developer.apple.com/documentation/opendirectory/opendirectory-functions) exposes `ODRecordAuthenticationAllowed`. These are directory/authentication mechanisms, not a documented guarantee that an already logged-in graphical user is sent to the Lock Screen or that the Lock Screen rejects every local authentication route. A fresh password login, password unlock, Touch ID, watch unlock and fast user switching must be tested separately. The manual [Lock Screen](https://support.apple.com/en-am/guide/mac-help/mh11784/27/mac/27) and [fast user switching](https://support.apple.com/guide/mac-help/switch-quickly-between-users-mchlp2439/mac) operations are suitable for controlled tests. Do not equate a successful directory API return with effective restriction.
- **The foreground console is only one of several sessions.** Apple's [SCDynamicStoreCopyConsoleUser](https://developer.apple.com/documentation/systemconfiguration/scdynamicstorecopyconsoleuser(_:_:_:)) documents that it does not enumerate switched-out sessions. Never blindly lock the console if it belongs to the administrator or another user. An active process/session agent is not sufficient proof that the screen was locked.
- **Daemon registration is not permission to control a GUI or use Bluetooth.** Apple's [ServiceManagement](https://developer.apple.com/documentation/servicemanagement) and [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice) describe user-session agents separately from system daemons. Registration is subject to approval. Verify the signed application/service's actual status and separately verify each operation in the intended process context. Apple's [helper installer sample](https://developer.apple.com/documentation/servicemanagement/updating-your-app-package-installer-to-use-the-new-service-management-api) covers embedded helpers and system settings authorization.
- **BLE support does not promise unattended reachability.** [CBPeripheralManager](https://developer.apple.com/documentation/corebluetooth/cbperipheralmanager) provides GATT service publication and advertising. [CBCentralManager](https://developer.apple.com/documentation/corebluetooth/cbcentralmanager) discovers and connects. Apple's [BLE data-transfer example](https://developer.apple.com/documentation/corebluetooth/transferring-data-between-bluetooth-low-energy-devices) illustrates flow control and chunking. The [background execution guidance](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html) applies to iOS; do not extend its guarantees to a macOS launch daemon or a switched-out GUI session. macOS Bluetooth privacy authorization, radio state, app lifecycle, MTU and notifications all need tests in the real Mac process. Wi-Fi can work through Ethernet on the Mac; [Bonjour](https://developer.apple.com/bonjour/) and [Network.framework](https://developer.apple.com/documentation/network) provide service discovery and connections. iPhone apps must declare their local-network usage/Bonjour services and receive the system's permission ([Apple Technote TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)).
- **FileVault is a separate startup boundary.** Apple's [FileVault deployment overview](https://support.apple.com/guide/deployment/intro-to-filevault-dep82064ec40/web) explains boot authentication. The Mac app cannot operate before the encrypted system is available. The [Touch ID guide](https://support.apple.com/guide/mac-help/use-touch-id-mchl16fbf90a/mac) describes separate unlocking and switching capabilities. Do not change FileVault users, Secure Token, passwords or recovery configuration to make the experiment pass. Treat preboot as an explicit limitation, not a failed remote-command transport.

## Safeguards and test setup (mandatory)

1. Start on a spare Mac or a development/test system. Install macOS 13+ and a compatible Xcode; use a real iPhone (iOS 16+). Prepare the repository and build as described in [Installation](INSTALLATION.md). Linux and Simulator cover only compile-independent/unit/UI mock scenarios.
2. In System Settings → Users & Groups, create a **new disposable local Standard account with short name `maclocker-test`**. Do not reuse the child's regular account. Do not grant the test account administrator rights. Use an arbitrary test password, keep it local and do not enter it into MacLocker or paste it into logs. Do not configure cloud/iCloud accounts or real game saves in this account.
3. Keep a separate known local administrator session signed in. Verify its credentials and that you can switch to it. Save any work in all sessions. The default experiment must not target an administrator or the main account. Make sure physical keyboard access is available.
4. Check the Mac prerequisites **without sudo**:

   ```sh
   Scripts/experiment-probe.sh maclocker-test
   ```

   The script only reports coarse information. It never writes directory attributes, modifies service state, changes network/radio settings or prints keys. A successful result means only that the disposable account and a separate administrator exist. `unknown` is not a pass. It must not be used as automatic authorization to apply policy. The script itself has portable mocked checks (`Scripts/experiment-probe-test.sh`); those are not physical-device results.
5. Keep the explicit local recovery command and its tested executable path at hand. **Rehearse recovery on an empty state first**, before applying any test restriction. A local recovery path independent of Wi-Fi, Bluetooth, iPhone and the child session is a hard prerequisite. Test expiration in seconds before using minute presets. Never remove the helper while its restriction is active. Never change passwords, erase account attributes or clear all account policies to undo a test.
6. Run the Mac app and iPhone app in the simulated policy mode first. Test discovery and both transports without modifying any system account. Proceed to policy experiments only after the simulation, account checks, and recovery rehearsal succeed. Real policy mode is experimental and must remain opt-in until the acceptance gates at the end of this document are met.
7. On both devices, grant Local Network / Bluetooth / camera permissions through the OS prompt when exercising those features. Denying a permission should produce a useful status, not cause an account lock. Do not run network/Bluetooth code as root just to avoid a permission prompt.
8. Record Mac model class (Intel or Apple silicon), OS version/build, iPhone OS, commit, scheme and build settings, actual selected mode, whether FileVault is enabled, whether Touch ID is available, network topology, and each experiment's observations. Avoid personally identifiable names, device identifiers, passwords, shared encryption keys, QR contents, access tokens and unredacted logs. Use the test account only.

### Immediate stop conditions

Stop the policy experiment and use local recovery if anything affects a non-test account, if an existing policy is overwritten, if a policy does not expire, if the recovery command fails, or if an operation shows success without a verified effective state. Keep the administrator session available. If recovery does not report success, leave the helper and state intact and investigate from the administrator session. Do not run broad directory-reset commands. Do not turn off FileVault or weaken system security. Do not run a real-account trial as a workaround.

## Phase A — simulator, policy disabled

| ID | Procedure | Required observation |
| --- | --- | --- |
| A01 | Launch Mac settings, select a permitted test account. Launch iPhone app on a physical iPhone or Simulator for UI only. | Clear simulated-mode indication and visible account; no real restriction. |
| A02 | Pair by QR camera, then separately pair by paste in a fresh test installation if supported. | Parent can establish a paired session; QR/paste content is not logged. Secret and identity are stored securely, not displayed in status/debug output. |
| A03 | Present expired, malformed and previously consumed pairing material; try unpaired phone. | Rejection without mutating restriction state; no disclosure of paired account/key data. A pairing QR is a credential, not ordinary public metadata. |
| A04 | Use 5/10/15/30/45/60-minute chips and custom value. Attempt zero, negative, >120 minutes and overflow-sized durations via a test harness if available. | Correct status, validation on both sides, no command changes state for invalid values. |
| A05 | Lock, extend once, unlock, refresh. Compare Mac deadline/revision with iPhone. | Mac is authoritative; one accepted mutation per command, matching deadline and revision. Unlock doesn't restart a previous timer. |
| A06 | Close iPhone app mid-timer; reopen after expiry. | Status reconciles with Mac; no dependence on iPhone timer/background mode. |
| A07 | Deny camera, Local Network, Bluetooth separately. Then restore permission in Settings. | Clear reason/fallback; camera denial permits alternative pairing; no silent or false success. |
| A08 | Restart Mac companion with simulated restriction active. | State restored and naturally expires, or explicit error if state cannot be restored; no false timer extension. |
| A09 | Tamper one encrypted packet byte or use wrong pairing key, malformed/truncated/oversize frame. | Rejected before mutation; no crash, bounded memory, no unauthenticated status data. |
| A10 | On Mac revoke phone. Send new status and mutation from the old phone on both channels. | Revocation applies to both transports; re-pair is required, old credentials remain invalid across restart. Existing timer follows defined policy, never extended by revoked client. |

## Phase B — Wi-Fi, BLE and failover, still simulated policy

Use the phone Settings app (not just Control Center, which may only disconnect temporarily) to disable Wi-Fi/Bluetooth where indicated. Keep the Mac connected to power. Before each row issue a known baseline status and record the revision and deadline. Turn radios back on after the test. Do not capture decrypted app logs containing pairing material or cryptographic data.

| ID | Procedure | Required observation |
| --- | --- | --- |
| B01 | Both radios available, common local network. | Bonjour discovery and authenticated Wi-Fi preference; no manual IP. |
| B02 | Mac on Ethernet, Wi-Fi off, phone on same router Wi-Fi. | Wi-Fi/LAN transport still works, provided router allows peer traffic. |
| B03 | Turn phone Wi-Fi off in Settings; leave Bluetooth on; verify BLE selected. | BLE discovery, subscription, chunked command and response; lock/extend/unlock work. |
| B04 | While BLE connected, send status repeatedly and perform commands in rapid succession. | Frame boundaries preserved, response matched to correct request; retries do not duplicate actions. Observe actual MTU if app exposes it. |
| B05 | Turn Bluetooth off; restore Wi-Fi. | Wi-Fi reconnects; existing deadline is unchanged. |
| B06 | Both radios/channel access unavailable. | Offline indication, last-known status distinguished from live status, no claim of lock/unlock success. Mac timer continues. |
| B07 | Phone on guest network with client isolation (separate lab router setup), BLE available. | mDNS/LAN failure degrades; authenticated BLE works if in range. No WAN/cloud requirement. |
| B08 | Wi-Fi preferred; issue an extension, and disconnect the first channel **after Mac applies it but before phone receives response** if a deterministic debug fault is available. | Phone retries the same logical request ID over BLE; Mac returns the original result, deadline extends once. Observe revision increment once. |
| B09 | Reverse B08 (start BLE, then LAN available). | Same invariant. If deterministic response-drop is not implemented, record B08/B09 as unverified, not passed based on arbitrary radio toggling. |
| B10 | Send same ID/same payload again; then same ID/different duration. Send a new ID with stale revision. | Exact replay is idempotent; conflicting payload is rejected; stale revision does not mutate state. Use an automated protocol test if the GUI cannot create these requests. |
| B11 | Restart companion and replay an already committed request; retry an old command outside its accepted lifetime. | Durable idempotency/replay window semantics hold after restart; request cannot silently restart a restriction. |
| B12 | On phone, stay foreground, background/lock, then return foreground. | No assume-always-connected UI; status refreshed on return. Mac's enforcement/timer is independent of iOS background restrictions. |
| B13 | With child account logged in, switch from parent to disposable user while connected via Wi-Fi; then repeat BLE-only. | Record whether parent process still advertises, receives, and responds. Test both a command and a fresh discovery from the phone; cached discoveries are not sufficient. |
| B14 | Lock disposable user's screen manually; repeat B13 on both channels. | Verify actual reachability while locked, latency, recovery after screen wakes. If BLE fails, classify configuration as Wi-Fi-only rather than claim BLE support while locked. |
| B15 | Move out of BLE range and return, without Wi-Fi. | Controlled timeout, offline state followed by reconnect; no growing buffers or runaway retries. |
| B16 | Pair two authorized phones if supported; issue conflicting operations concurrently. | One authoritative order and revision conflict handling. If only one phone supported, verify second pairing/replacement is explicit and revokes old access. |

### Lost-response experiment: evidence to collect

Start with a visible simulated deadline `D`, revision `R`. Extend by exactly 60 seconds with a fresh request ID. The server-side test hook, if available, drops its first response after committing the change. Trigger fallback and capture only non-secret ID/revision/result diagnostics (shortened ID is sufficient). A pass requires `deadline = D + 60 seconds`, `revision = R + 1`, including after refresh and transport change. A second increment or a retry with a different logical ID is a failure. A manually switched radio without proof of a committed-but-unacknowledged command is not this test.

## Phase C — controlled OpenDirectory/GUI experiment

Use the *experimental* helper for the dedicated disposable account only; never use the live child account during this phase. Start with all application channels simulated. The experimental helper deliberately uses a short deadline (not the full 120-minute product maximum). The `MacLockerPolicy` executable is the Xcode helper product (or bundled under `MacLocker.app/Contents/MacOS/MacLockerPolicy` if built that way). This is a manually started lab helper, not an installed production daemon. Obtain its absolute executable path from Xcode (see [Installation](INSTALLATION.md#install-the-mac-companion)). Keep it unchanged and in an administrator-controlled build directory, not in a child-writable folder. Never run a binary from an untrusted/writable shared directory with sudo.

From the separate parent administrator session, set `POLICY` to that absolute trusted path. Verify the parent account and recovery before running a short test:

```sh
POLICY="/absolute/trusted/build/path/MacLockerPolicy"
sudo "$POLICY" configure "$(id -un)" maclocker-test
sudo "$POLICY" status
sudo "$POLICY" recover
sudo "$POLICY" status
# Recovery deliberately disarms the lab. Re-arm the same test configuration after confirming recovery:
sudo "$POLICY" configure "$(id -un)" maclocker-test
# In a separate parent Terminal, set the same POLICY path and keep this foreground service running:
POLICY="/absolute/trusted/build/path/MacLockerPolicy"
sudo "$POLICY" serve
# In the first Terminal, check status, then only when ready for the controlled trial:
sudo "$POLICY" status
sudo "$POLICY" apply 30
sudo "$POLICY" status
# Emergency recovery works directly, even if serve is not running:
sudo "$POLICY" recover
sudo "$POLICY" status
```

Do not execute the block blindly as one script. The recovery rehearsal and manual authentication observations below are deliberate gates. The helper only accepts the dedicated disposable standard account and a 1–120 second lab restriction, and `apply` requires the foreground `serve` process. Stop `serve` only after recovery has succeeded; the local administrative recovery must work even when transport and daemon are unavailable.

1. Configure the helper with the disposable account and the separate local admin; verify standard account and recovery path. Query status. Run recovery, then status again; no owned active policy should remain. If recovery fails, stop here. After successful recovery, re-run configure for the same disposable account to explicitly arm the lab before starting serve; recovery disarms it.
2. From the disposable user's normal GUI session, open TextEdit, type an unsaved *dummy* document, then switch to the parent. Verify baseline password login/unlock of test account. Record only the outcome, not the password. Return to parent. If baseline unlock is already prohibited by system policy, stop rather than modify it.
3. Apply a **short** restriction (5–120 seconds only; start with 30). Record status and deadline; verify the parent is unaffected. Test a new child password login from the user selection screen. Avoid repeated failed attempts (account lockout policy may be separate). Wait for expiry, then test successful login.
4. Repeat while an existing child GUI session is active, entering the Lock Screen manually (Control-Command-Q). Verify that the blocked state prevents password unlock, record what happens after expiry, and confirm the dummy unsaved document survives. This does **not** prove remote GUI locking. If a separate remote session lock capability is available, test it as a different case and verify that it locks the child screen without logging the child out. If unavailable, record that immediate remote screen lock is unimplemented/unsupported.
5. Repeat with fast user switching, Touch ID (only if already configured on the disposable account), and Apple Watch unlock (only if already configured). Verify alternative paths are denied while restricted, and parent access remains normal. Skip unavailable mechanisms explicitly. A directory `authenticationAllowed()` denial/error by itself is not a pass.
6. While a short restriction is active, attempt the local recovery from the parent, verify owned restriction is removed and the child can log in again. Compare existing non-MacLocker policies with their baseline through the helper's safe diagnostics when supported. Do not export unredacted directory dumps or change existing policies.
7. After policy recovery is proven, repeat through the app with real experimental mode only if that wiring exists, and record command acceptance, actual application, visible Lock Screen, all authentication routes, exact restoration, and preservation of open apps. A simulated response must never be shown as system-verified enforcement.

| ID | Failure-sensitive observation | Required for supported configuration |
| --- | --- | --- |
| C01 | Standard vs administrator, current operator, nonexistent user, renamed/recreated account | Only authorized stable account identity can be targeted; all other cases fail safely. |
| C02 | Directory auth check and new login | Owned policy denies authentication only until deadline; unowned policies untouched. |
| C03 | Existing session, manually locked, password unlock | No password unlock while restricted; normal unlock after expiration; apps remain open. |
| C04 | Existing session active during a remote Lock command | Immediate lock (not logout) of child only if supported and implemented. Otherwise explicit unsupported outcome; don't claim product meets immediate-lock requirement. |
| C05 | Touch ID, Apple Watch and fast switching | No usable bypass while restricted; parent/other accounts unaffected. Unsupported path marked as blocker. |
| C06 | Manual recovery during restriction | Removes only product-owned rule; access restored without changing password, Secure Token or other account policies. |
| C07 | Kill/restart policy helper while restricted, with parent ready to recover | Deadline is self-expiring or securely restored independently of process; never indefinite. Reconcile actual state after restart. |
| C08 | Existing third-party account policy | Adding and removing MacLocker rule preserves unrelated policy; if account has unsupported baseline policies, reject instead of replacing them. |
| C09 | Child quits normal GUI session agent (if any) | Cannot erase privileged policy state; any lack of screen-lock enforcement is reported honestly. |
| C10 | Child attempts to reconfigure daemon or revoke test account identity without admin | Protected settings and local endpoint inaccessible to the child; no privilege escalation. |

### Optional isolated session-lock candidate experiment (no account policy)

`Experiments/SessionLockProbe.swift` uses public [Quartz event posting](https://developer.apple.com/documentation/coregraphics/cgevent/post(tap:)), [permission preflight](https://developer.apple.com/documentation/coregraphics/cgpreflightposteventaccess()) and [Accessibility trust](https://developer.apple.com/documentation/applicationservices/1460720-axisprocesstrusted) APIs. Apple's documented [Control-Command-Q shortcut](https://support.apple.com/en-us/102650) invokes the Lock Screen when typed normally. Synthetic events may be restricted or handled differently; a permission check is not a proof of lock behavior. The probe is excluded from product targets, asks for no permissions, and is read-only unless explicitly invoked with `--try-lock`.

On the disposable account, with **no active directory policy**, save all work and compile from a checkout readable by that account:

```sh
PROBE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/maclocker-session-probe.XXXXXX")
xcrun swiftc Experiments/SessionLockProbe.swift -o "$PROBE_DIR/SessionLockProbe"
"$PROBE_DIR/SessionLockProbe"
```

Record the three booleans. If the event posting permission is absent, do not grant it broadly or run as root. If you choose to test a separately approved development binary, use the normal System Settings privacy controls for that executable, then re-run read-only mode. Only after confirming the independent admin session works and all work is saved, optionally run `"$PROBE_DIR/SessionLockProbe" --try-lock` interactively **inside the active `maclocker-test` GUI session**, answer its explicit confirmation and do not switch sessions during the test. The guard checks local UID, console identity, standard membership and event-posting permission; the code sends at most one shortcut, without any directory mutation. Verify visually whether the Lock Screen appears, whether the normal password unlock succeeds, and whether the dummy application stays open. Repeat read-only mode after switching back to the administrator (its disposable-console check must be false). Remove any experiment-only permission and binary when finished. Do not combine this candidate with a real-account restriction or treat it as a product lock API. If it succeeds locally, a future user-session agent would still require explicit TCC approval, authenticated IPC, correct session identity and separate remote/FUS/lockscreen tests.

## Phase D — system lifecycle and safety

First run the equivalent tests in simulated mode. For policy mode, use only a spare Mac, the existing FileVault configuration and short restrictions after Phase C recovery passes. Never grant/remediate FileVault credentials or change device security in this experiment.

| ID | Procedure | Required observation |
| --- | --- | --- |
| D01 | Sleep before expiry, wake before expiry. | Remaining time accounts for sleep, no reset, actual restriction still applied when eligible. Transport may be unavailable while asleep. |
| D02 | Sleep past expiry. | On wake, restriction removed/effectively expired before reporting available. |
| D03 | Reboot on spare Mac while active, with parent at keyboard. | Record behavior before and after OS startup/unlock separately. No promise at FileVault preboot; after boot, policy restores only if valid and not past deadline. No indefinite lock. |
| D04 | Boot with FileVault already on; test parent boot access and disposable account only if already eligible. | Explicitly document where restriction starts/stops, and whether preboot permits target account. Parent access preserved. No changes to FileVault recovery settings. |
| D05 | Restart companion/policy service and iPhone while active, then unlock locally. | Persistent authoritative state and successful offline recovery. |
| D06 | Disable network and BLE during active restriction. | Deadline and account policy unchanged; parent can still recover locally. |
| D07 | Check host clock changes in simulator/injected-clock tests; verify real sleep/reboot without modifying system clock. | Backward wall-clock changes cannot create an indefinite restriction; forward jumps handled safely. Record product behavior rather than change real clock/security settings. |
| D08 | Install/uninstall flow and SMAppService approval/rejection on the signed development build. | Rejected approval never reports ready. Uninstall first recovers/clears any owned rule, unregisters service, leaves unrelated policy and account unchanged. Never forcibly remove installed files during active restriction. |
| D09 | Revoke/lost phone while active; continue through local recovery and fresh pairing. | Phone cannot regain access via either transport. Parent recovery works with all radios off. |
| D10 | Test account deleted/recreated or promoted (only disposable account, after all active restrictions cleared). | New stable identity/administrator status fails closed for future commands; configuration must be reviewed by parent. |
| D11 | Review logs and app storage after pairing, revoke, restart, timeout and errors. | No raw credentials, QR payloads or keys in logs; no world-readable shared key files. Administrative state not writable by the test user. |

## Evidence worksheet

Use one row per actual run. Repeat C02–C06 and B13–B14 on each supported macOS major version and at least one Apple silicon Mac. Intel is a separate supported/untested configuration until measured. Do not record `PASS` solely from a unit test when the row requires hardware.

| ID | Commit / OS build | Mode and channel | Baseline revision/deadline | Observed result / elapsed | PASS / FAIL / BLOCKED / NOT RUN | Recovery confirmed |
| --- | --- | --- | --- | --- | --- | --- |
| A01–A10 | — | — | — | — | NOT RUN | — |
| B01–B16 | — | — | — | — | NOT RUN | — |
| C01–C10 | — | — | — | — | NOT RUN | — |
| D01–D11 | — | — | — | — | NOT RUN | — |

## Release decision gates

1. **Transport pilot only:** simulation A01–A10 and B01–B16 applicable cases pass; label transport availability by actual OS/user-session configuration. No real account effects.
2. **Policy PoC:** C01–C10 applicable cases and local recovery pass on a disposable account. If directory policy blocks new login but not an existing session/alternative unlock, it is not sufficient for the product.
3. **Real parental workload:** C04 (remote immediate lock), C03/C05 (password and alternative authentication paths), C06 (local recovery), D01–D11 in the intended setup pass. A missing public mechanism for reliable immediate GUI session lock or alternative-auth denial is a blocker, not permission to substitute a screen overlay or forced logout. If only Wi-Fi survives user switch, offer Wi-Fi only in the supported configuration and label BLE experimental.
4. **Safe deployment:** use stable signed application identity, approved background services, exact authenticated local IPC boundaries, bounded timers/replay handling, durable state, documented uninstall and tested emergency recovery. Only then consider the actual child's account, with normal administrator access retained and informed parent consent.

Keep limitations visible in UI and README. In particular, running code on Linux or compiling on GitHub macOS runners does not make the real-device rows pass.
