<img src="assets/icon.svg" width="64" height="64" alt="Stash icon">

# Stash

Stash is a local-first macOS scratchpad. Capture the text or screenshot you want to come back to, then reuse it from a floating panel. Keep longer-lived items in Shelf.

## Build and run

Install Xcode or its command-line tools with Swift 6 or later. The app targets macOS 14 or later.

```sh
./scripts/build-app.sh release
open "$HOME/Applications/Stash.app"
```

The build script accepts an optional destination as its second argument. It uses an available Apple signing identity or falls back to ad hoc signing for local use.

## Use Stash

- Press left and right **Shift** together to capture selected text or a draft from a focused editor. With no suitable text, Stash opens a screenshot for annotation. Press **⌘↩** to save it directly to the list.
- Double-tap **Right Shift** to show or hide the panel. Right-click the menu bar icon and choose **Settings…** to customize either global shortcut.
- Click a Stash card to select it, **⌘-click** to add or remove a card, or **Shift-click** to select a range. Press **⌘K** for actions including copy, insert, complete, and delete. Insert pastes into the focused input. When Stash can't identify an editable target, it keeps the selected cards and copies their content to the clipboard.
- Switch between **Stash** and **Shelf** with the centered tabs or **⌘1** and **⌘2**. Press **Tab** to focus the tabs, then **←** or **→** to switch and **↓** to enter the list. Press **⌘K** for contextual actions or **⌘Z** to undo a recent change.

## Permissions and storage

Accessibility access lets Stash inspect selections and focused inputs and paste content. Screen Recording access enables screenshot capture. macOS may also ask for Input Monitoring for the default Shift gestures.

Stash stores notes and Shelf items in `~/Library/Application Support/Stash/stash.json`, maintains a Markdown export in `stash.md`, and saves screenshots in `shots/`.

## Development

Run `swift test` to check local storage and undo behavior. See [CONTRIBUTING.md](CONTRIBUTING.md) for build checks and issue reporting.

Screen capture and annotation code were adapted from [T3Shot](https://github.com/iamludamn/t3shot).

## License

[MIT License](LICENSE).
