# CI

`.github/workflows/ci.yml` runs on every pull request and on pushes to `main`.

It builds, enforces zero warnings in our own sources, runs the suite, builds in release, and then assembles and verifies the `.app` bundle.
That last step is the one the test suite structurally cannot do: it catches a build that compiles but cannot launch, such as a missing `Info.plist` key or a broken ad-hoc signature.

## Why the runner is self-hosted

GitHub-hosted macOS runners bill at a **10x minute multiplier**.
On this private repository that allowance is not available, and the job never started at all:

```
The job was not started because recent account payments have failed
or your spending limit needs to be increased.
```

A self-hosted runner is free, keeps the code private, and runs on the exact hardware the app targets, which matters for a native macOS app whose tests mount real `NSWindow`s.

The tradeoff to be aware of: a self-hosted runner executes whatever a workflow tells it to, on your own machine.
That is fine for a private repository you are the only contributor to.
Do not accept pull requests from strangers into a repository wired to a self-hosted runner without reading them first.

## One-time setup

```sh
mkdir -p ~/actions-runner/tick && cd ~/actions-runner/tick

curl -sL -o runner.tar.gz \
  https://github.com/actions/runner/releases/download/v2.337.0/actions-runner-osx-arm64-2.337.0.tar.gz
tar xzf runner.tar.gz && rm runner.tar.gz

./config.sh \
  --url https://github.com/josephcz1/tick \
  --token "$(gh api -X POST /repos/josephcz1/tick/actions/runners/registration-token --jq .token)" \
  --name tick-mac \
  --labels self-hosted,macOS,ARM64 \
  --unattended --replace

./svc.sh install
./svc.sh start
```

The registration token is generated inline and expires in an hour, so nothing secret is stored in this file.

The labels must stay in step with `runs-on: [self-hosted, macOS, ARM64]` in the workflow.

## Checking it

```sh
cd ~/actions-runner/tick && ./svc.sh status   # is the service up
gh api /repos/josephcz1/tick/actions/runners  # does GitHub see it as online
gh run list --limit 5                         # recent runs
gh run view <id> --log-failed                 # why one failed
```

## Removing it

```sh
cd ~/actions-runner/tick
./svc.sh stop && ./svc.sh uninstall
./config.sh remove --token "$(gh api -X POST /repos/josephcz1/tick/actions/runners/remove-token --jq .token)"
cd ~ && rm -rf ~/actions-runner/tick
```

Then either switch `runs-on` back to `macos-15` and pay for hosted minutes, or delete the workflow and rely on the local `no-mistakes` gate, which already runs the full suite before anything is pushed.

## Note on the runner's toolchain

The runner inherits whatever Xcode is selected on this machine.
The package needs Swift 6 and targets macOS 14, so a future Xcode change here changes CI.
The `Show toolchain` step prints `swift --version` and `xcodebuild -version` on every run precisely so that a toolchain change is visible in the log rather than a mystery.
