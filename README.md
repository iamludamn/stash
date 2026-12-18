<img src="assets/icon.svg" width="64" height="64" alt="Eaty icon">

# Eaty

**Eat It Up.**

Eaty is a local-first macOS scratchpad. Use **Later** for text, prompts and screenshots you’ll use soon. Save text in **Keep** for longer-term reference.

## Build and run

Install Xcode or its command-line tools with Swift 6 or later. The app targets macOS 14 or later.

```sh
./scripts/build-app.sh release
open "$HOME/Applications/Eaty.app"
```

When upgrading from Stash, quit the old app before opening Eaty. Both builds use the same notes, shortcuts and history.

The build script accepts an optional destination as its second argument. It uses an available Apple signing identity or falls back to ad hoc signing for local use.

## Product website

Open [site/index.html](site/index.html) directly in a browser. The page, demo and launch film work offline. Keep the files in `site/` together when copying it. The demo uses sample content and never sends anything to another app.

## Shortcut settings

Press **⌘,** while Eaty has focus, or right-click the Eaty face in the panel or menu bar and choose **Settings…**. You can also open **Settings…** from the actions menu when no card is selected.

- **Anywhere** changes Smart Capture, Start / Stop Recording and Show / Hide Eaty. A custom shortcut replaces the corresponding Shift gesture.
- **In Eaty** changes Actions, Hold to preview, Edit, Delete, Open Later and Open Keep. These shortcuts work only in the panel. Hold the assigned preview shortcut and release it to close the preview.

Click a shortcut and press a combination that includes **⌘**, **⌃** or **⌥**. Changes take effect immediately. Press **Esc** to cancel or use the reset arrow to restore one default. If a combination conflicts with another binding, the previous shortcut stays active.

## Use Eaty

The examples below use the default shortcuts.

- Tap both **Shift** keys to capture selected text or a draft from a focused editor. Keep the keys pressed together for less than **0.45 seconds**. Only the overlap counts, and capture runs once both keys are up. With no suitable text, Eaty opens a screenshot for annotation. Press **⌘↩** to save it directly to the list.
- Hold both **Shift** keys together for **0.8 seconds** to record the screen under the pointer without audio. A progress ring appears before recording starts. Releasing while the ring fills cancels the recording gesture. The menu bar shows the elapsed time. To stop, release both keys and hold them again for **0.8 seconds**, or click the stop icon. While recording, tapping both keys never triggers Smart Capture. Eaty saves the MOV file in **Movies/Eaty** and opens a preview.
- Move the pointer over the recording to play, pause or scrub. Type an optional prompt and press **⌘Return** to save a card in Later. **Esc** closes the preview without adding a card and leaves the movie on disk. **复制视频** copies the movie file without closing the preview.
- Use the play button on a video card to replay it and edit the prompt. Copying or pasting the card inserts the prompt and the movie’s local path as text. Keep the original file in place so the card can find it.
- Double-tap **Right Shift** to show or hide the panel. The composer is focused when the shortcut opens Eaty.
- Use **↑** or **↓** to move the raised focus row without changing any checkmarks. **⌘Return** checks or unchecks that row. To pick the last and third-to-last cards from the composer, press **↑**, **⌘Return**, **↑**, **↑**, **⌘Return**.
- With no checks, **Return**, **⌘C** and **⌘⌫** use the focused card. With one check, they use the checked card even after focus moves. Clicking a card's body uses just that card.
- Select multiple cards and press **Return** or click the footer to paste a numbered list in top-to-bottom order. Each card gets one number, including pictures with or without captions. With no editable input, Eaty copies the list and keeps the cards. **⌘K → Copy as Numbered List** copies without removing cards. **⌘C** copies without list numbers.
- **For T3 Code**, focus the conversation input before opening Eaty. Select the cards and press **Return in Eaty**. Keep the input focused until the paste finishes. Eaty sends the text and each image in separate steps. In the text, `[Image 2]` refers to the second image in this batch. Manual **⌘V** in T3 may receive only the first image, even when the clipboard contains several.
- For a single image without a caption, **Return** moves the card to **Recently Removed** after sending the paste to a focused input, even when the app cannot report attachments. “Sent image” means the paste shortcut was sent. Check the attachment before sending your message. For captioned images and batches, Eaty keeps the cards if the editor cannot verify the text and attachments. Cards edited while pasting are also kept. **⌘Z** restores a removed batch together.
- Right-click an image card and choose **Copy Image**, or press **⌘C** during image preview, to copy just the picture without its caption. Copying keeps the card in **Later**.
- In **Later**, paste an image with **⌘V**. Add an optional caption and press **Return** to save the card, or click the thumbnail to remove the image. Each card accepts one image. Pasting a captioned card copied from Eaty appends its caption to your draft. **⌘Z** undoes image changes until you submit the card.
- Hold **Space** on a focused card to preview it. Screenshots open large in the center of the panel’s display. Text stays in the panel. While holding **Space**, browse with **↑** and **↓**. Release **Space** or press **Esc** to return to the original selection and focus.
- Choose **Move to Keep** in **⌘K** to save text for reference. For screenshots, **Copy Caption to Keep** copies the caption and leaves the image in **Later**. In **Keep**, check the square beside an item to mark it as done, or choose **Move to Later** to bring the text back.
- A checkmark in a circle shows a single selection. When you select multiple cards, the circles show their copy order from top to bottom. Click a circle to toggle selection, or **Shift-click** to select a range. Press **⌘K** for actions on the selection.
- Hold **⌘** alone for 0.4 seconds in the focused panel to see available shortcuts. Release it to hide the hints. **⌘K** lists shortcuts beside the corresponding actions.
- **⌘E** and **⌘K → Edit** edit the focused row in **Later** or **Keep**, preserving your checks. From an empty composer they edit the last visible row. With a draft, press **↑** from its first line to focus the list first. **Return** saves an edit and **Esc** cancels it. **⌘A** selects all visible cards in **Later**. Text fields keep their normal editing shortcuts.
- **⌘⌫** deletes the selection or the focused item in **Keep** and advances to the next row, falling back to the previous row at the end. Holding the keys deletes only once. **⌘Z** restores the whole batch.
- **Esc** cancels the current edit, closes the preview or action menu, or clears checkmarks while keeping focus. Press it again with no active layer to dismiss the panel.
- Click the clock in **Later** or choose **Recently Removed** from **⌘K** to recover one of the last 20 deleted or pasted-and-removed cards, even after restarting. Choose a card and press **Return** to restore it to the end of **Later**. This leaves the external app unchanged.
- Use **⌘↑** or **⌘↓** to move and add cards to the selection. Reversing direction retraces those steps and removes cards added along the way. **⌘Return** toggles the focused card without moving focus, so you can skip cards as you go. **Shift–↑** and **Shift–↓** select a range. **⌘C** or **Copy** in the action menu copies the selected cards together and keeps them in **Later**. Editors that accept rich text attachments can paste the text and images together. Plain-text fields receive the text.
- Switch between **Later** and **Keep** with **←** and **→**, the tabs at the top, or **⌘1** and **⌘2**. In a composer with text, **←** and **→** move the cursor. Press **↑** from the composer to focus the last card, and press **↓** from the last card to return to the composer. Press **⌘K** for contextual actions or **⌘Z** to undo a recent change.

## Permissions and storage

Accessibility access lets Eaty inspect selections and focused inputs and paste content. Screen Recording access enables screenshots and video recording. macOS may also ask for Input Monitoring for the default Shift gestures.

Eaty retains the original bundle identifier `com.stash.app` and keeps its data in `~/Library/Application Support/Stash/`. The local SQLite file `history.sqlite3` stores the current document and a history of saved changes. Eaty imports any existing `stash.json` as the starting baseline on first launch with history. It continues to export the current document to `stash.json` and `stash.md`, and keeps screenshot PNGs in `shots/` for historical records.

For local analysis, use SQLite in read-only mode:

```sh
sqlite3 -readonly -json "$HOME/Library/Application Support/Stash/history.sqlite3" '
SELECT e.id, e.recorded_at, e.action, c.item_type, c.item_id,
       c.before_json, c.after_json
FROM change_events AS e
JOIN item_changes AS c ON c.event_id = e.id
ORDER BY e.id DESC, c.item_type, c.item_id
LIMIT 50;'
```

Rows with the same event ID belong to one operation. A missing `before_json` indicates an addition, and a missing `after_json` indicates a removal. Screenshot filenames are stored in `imagePath` inside those snapshots. History records saved changes and undo operations. Selection, menu navigation, clipboard copies, and unsubmitted drafts stay outside the history.

## Development

Run `swift test` to check local storage and undo behavior. See [CONTRIBUTING.md](CONTRIBUTING.md) for build checks and issue reporting.

Screen capture and annotation code were adapted from [T3Shot](https://github.com/iamludamn/t3shot).

## License

[MIT License](LICENSE).
