# Contributing to Eaty

Build and test on macOS with Swift 6 or later. Keep changes focused and describe how to verify visible behavior.

```sh
swift test
bash -n scripts/build-app.sh
verify_dir="$(mktemp -d)"
./scripts/build-app.sh release "$verify_dir"
```

The last command builds and verifies a signed app bundle in a temporary directory. GitHub Actions runs the same tests and packaging check on macOS. Storage tests use temporary directories.

For a bug report, include your macOS version, the Eaty version or commit, the steps to reproduce, and the expected and observed behavior. For capture and paste issues, include the target app and relevant permission state. Remove personal text and screenshots from examples before sharing them.

### Measuring queue performance

Run `EATY_BENCH=1 swift test -c release --filter queueWorkload` on an idle Mac.
Each of three rounds formats 100 Markdown cards 20 times, selects and reads
200 cards, and appends 10 cards to a temporary store seeded with 1,000 notes.
Compare the median time per operation group on the same machine. The first
round includes cold text formatting. The benchmark leaves the user's store
and clipboard untouched.

For a panel check, alternate 12 image-only cards (1920 × 1080) with 12 text
cards. Move focus through the list twice, checking that images appear at
the correct aspect ratio and scrolling stays stable. Compare process CPU
time over the same actions and resident memory after the last scroll.
