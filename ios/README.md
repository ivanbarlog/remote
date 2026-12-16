# iOS app

SwiftUI app that renders the remote terminal with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) and talks to the
agent through `RemoteCore` in `swift/`, the same package the Mac agent uses.

## Build

```
make ios-project   # generates Remote.xcodeproj from project.yml (XcodeGen, pinned in mise.toml)
make ios-build     # builds for the iOS Simulator
make ios-test      # runs RemoteTests; IOS_SIMULATOR="iPhone 16" picks the simulator
```

`Remote.xcodeproj` is generated and not committed. To run on a phone, set `DEVELOPMENT_TEAM` in `project.yml` (setting the
team in Xcode is lost on the next `make ios-project`). Simulator builds are signed locally without a team, because an unsigned
app gets no Keychain access.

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
