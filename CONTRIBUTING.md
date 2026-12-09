# Contributing to Stash

Build and test on macOS with Swift 6 or later. Keep changes focused and describe how to verify visible behavior.

```sh
swift test
bash -n scripts/build-app.sh
verify_dir="$(mktemp -d)"
./scripts/build-app.sh release "$verify_dir"
```

The last command builds and verifies a signed app bundle in a temporary directory. GitHub Actions runs the same tests and packaging check on macOS. Storage tests use temporary directories.

For a bug report, include your macOS version, the Stash version or commit, the steps to reproduce, and the expected and observed behavior. For capture and paste issues, include the target app and relevant permission state. Remove personal text and screenshots from examples before sharing them.
