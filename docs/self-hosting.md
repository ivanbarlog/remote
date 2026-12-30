# Self-hosting remote

Everything runs in your own AWS account: an IoT Core authorizer, a DynamoDB table of token hashes, and a small
pairing Lambda. Terminal traffic is end-to-end encrypted between your Mac and your iPhone; AWS only relays it.

## What you need

- A Mac with Xcode, [mise](https://mise.jdx.dev) and tmux (`brew install tmux`, or `mise install` in this repo).
- An iPhone and an Apple ID. A free Apple ID works; apps built with it stop opening after 7 days until you run them
  from Xcode again.
- An AWS account, and credentials for it in your shell (`aws configure`, `aws sso login`, or `AWS_PROFILE`). The
  first run bootstraps CDK, which creates IAM roles, so use an administrator or a role that may run CDK.

## Cost

Typical personal use is about 1.5 million IoT messages a month, roughly $2 at Frankfurt prices ($1.20 per million
messages). Connection time, Lambda and DynamoDB add well under a cent. `remote-agent stats` shows this Mac's own
counts and an estimate; the AWS bill is about twice its "billed" column, because IoT charges for the publish and the
delivery.

## Install

```sh
git clone https://github.com/ivanbarlog/remote && cd remote
mise install                     # bun, xcodegen, tmux at the pinned versions
cd infra && bun install && cd ..
make mac-app                     # remote-agent to ~/.local/bin, "Remote for Mac" to ~/Applications
cd infra && bun run setup        # deploys the stack and logs this Mac in
```

`bun run setup` options:

| Option | Default |
|---|---|
| `--device ID` | the Mac's name, for example `Ivans-MacBook-Pro` |
| `--region REGION` | `AWS_REGION`, else `eu-central-1` |
| `--agent PATH` | `~/.local/bin/remote-agent` |
| `--new-token` | keep the existing login; with this flag a new agent token replaces it |

It is safe to run again. The agent token goes from DynamoDB straight into the Keychain and is never printed. macOS
asks once whether `remote-agent` may use it: choose **Always Allow**.

## The iPhone app

Until the app is on TestFlight, build it yourself:

1. Xcode, Settings, Accounts: add your Apple ID.
2. Connect the iPhone by cable, unlock it and tap Trust.
3. `make ios-project`, open `ios/Remote.xcodeproj`, select the **Remote** target, **Signing & Capabilities**, and pick
   your Personal Team.
4. `make ios-signing` saves your team id to the gitignored `ios/Local.xcconfig`.
5. On the iPhone: Settings, Privacy & Security, Developer Mode, on (it restarts).
6. `make ios-device DEVICE=<id from xcrun devicectl list devices>`, or press Run in Xcode.
7. On the iPhone: Settings, General, VPN & Device Management, your Apple ID, **Trust**, then **Verify App**. If it
   says an internet connection is required although you have one, restart the iPhone and verify again.

## First session

1. Click the Remote icon in the menu bar, **Add folder…**, and pick a folder. Its terminal session starts at once and
   keeps running when the app quits.
2. In the iPhone app tap the QR icon and scan the code. Face ID unlocks the phone's key.
3. More folders: add them on the Mac and scan their codes. A paired iPhone only adds the session.

## Cost and traffic alerts

The pairing URL and the authorizer can be called by anyone, so a flood of requests costs you money. Set an email address
and deploy again to get a monthly budget (USD 10, alert at 80 percent of actual spend) and an alarm on the invocations of
each function:

```sh
REMOTE_ALERT_EMAIL=you@example.com bun run setup
```

Confirm the subscription email from AWS. Without `REMOTE_ALERT_EMAIL` the stack creates no budget and no alarms. Setup
asks before it applies a deploy that widens IAM permissions, so keep the terminal open while it runs.

`bun run setup --new-token` also revokes the earlier agent tokens of that device.

## Removing it

```sh
remote-agent service uninstall --device-id <ID> --session <session> --end   # per folder, or use the trash icon
cd infra && REMOTE_REGION=<region> bun x cdk destroy remote
```

The CDK bootstrap stack (`CDKToolkit`) stays; delete it in CloudFormation if nothing else uses CDK in that region.
