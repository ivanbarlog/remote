# iOS app

SwiftUI app that renders the remote terminal with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) and talks to the
agent through `RemoteCore` in `swift/`, the same package the Mac agent uses.

## Build

```
make ios-project   # generates Remote.xcodeproj from project.yml (XcodeGen, pinned in mise.toml)
make ios-build     # builds for the iOS Simulator
make ios-test      # runs RemoteTests; IOS_SIMULATOR="iPhone 16" picks the simulator
```

`Remote.xcodeproj` is generated and not committed. Simulator builds are signed locally without a team, because an unsigned
app gets no Keychain access.

### Running on an iPhone

A free Apple ID (Personal Team) is enough. The app then expires after 7 days; run it from Xcode again to renew it.

1. Xcode, Settings, Accounts: add your Apple ID.
2. Connect the iPhone by cable, unlock it and tap Trust. Developer Mode only appears in Settings, Privacy & Security after
   the phone has been connected to Xcode.
3. `make ios-project`, open `ios/Remote.xcodeproj`, target Remote, Signing & Capabilities, pick your Personal Team. Xcode
   creates the signing certificate.
4. `make ios-signing` saves the team id to the gitignored `ios/Local.xcconfig` (or `make ios-signing TEAM=ABCDE12345`),
   so it survives `make ios-project`. Do not put it in `project.yml`.
5. Settings, Privacy & Security, Developer Mode: on, restart, confirm.
6. Run from Xcode, or `make ios-device DEVICE=<id from xcrun devicectl list devices>`.
7. The first launch is refused until you trust the developer: Settings, General, VPN & Device Management, your Apple ID,
   Trust.

### Driving the simulator without tapping

Debug builds on the simulator read two launch variables (they do not exist on a device or in a release build):

```
SIMCTL_CHILD_REMOTE_PAIR_URI='remote://pair?...' xcrun simctl launch booted sk.barlog.remote   # pair and open
SIMCTL_CHILD_REMOTE_OPEN_DEVICE=mac1 xcrun simctl launch booted sk.barlog.remote              # open a paired Mac
```

`SIMCTL_CHILD_REMOTE_SESSION` overrides the session id. Take screenshots with `xcrun simctl io booted screenshot out.png`.

## Use

1. On the Mac: `REMOTE_TOKEN=<agent token> remote-agent pair --device-id mac1 --session main --endpoint <iot endpoint>
   --authorizer remote-authorizer --pairing-url <PairingUrl output>`. It prints a `remote://pair?...` code, valid for
   5 minutes and one use. Show it as a QR code, for example with `qrencode -t ansiutf8 '<code>'`.
2. In the app: Pair, then scan the code (or paste it in the simulator, which has no camera). The app redeems its own IoT
   token and opens the session.
3. Later: `remote-agent run --device-id mac1 --session main ...` and tap the Mac in the list.

## Pieces

| File | Role |
| --- | --- |
| `DeviceStore.swift` | Paired Macs (JSON, file protection), IoT token and pending pairing secret (Keychain), phone Noise key (Keychain, user presence on devices) |
| `SessionController.swift` | `MqttTransport` + `SecureChannel` + `SessionLink`. Suspends in the background, resumes on return, replay covers the gap |
| `TerminalSurface.swift` | The only SwiftTerm code (ADR-005): feeds output, sends keys and size |
| `PairView.swift`, `QRScanner.swift` | QR scan or paste, token redeem through `HTTPPairingClient` |
| `SessionView.swift`, `DeviceListView.swift` | Screens |

## Mac menu bar app (RemoteMac)

`make mac-app` installs `remote-agent` to `~/.local/bin` (signed with your Apple Development certificate when there is
one, so the Keychain's "Always Allow" survives rebuilds) and `Remote for Mac.app` to `~/Applications`.

The app drives the CLI and owns no session itself:

- First run: a form for `remote-agent login` (device id, IoT endpoint, authorizer, pairing URL, agent token).
- Add folder: `service install --session <folder name> --cwd <folder>`, a launchd service with a tmux session started
  in that folder. It keeps running when the app quits.
- The QR code: `pair --session <folder> --json`, replaced 5 seconds before it expires, while the menu is open. It
  switches to "iPhone paired" when the allow list grows. Scanning a second folder's code on a paired iPhone only adds
  that session.
- Trash: `service uninstall --end`, which also ends the tmux session.

tmux is not bundled: the agent finds it on PATH, in Homebrew or in mise.
