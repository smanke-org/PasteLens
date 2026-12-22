# PasteLens

**A free clipboard manager for the Mac.** PasteLens remembers everything you copy so you can find it and paste it again with one shortcut. It can clean up or transform text before pasting, queue several clippings to paste in order, and keep your history in sync across your Macs. Anything it stores in iCloud is end-to-end encrypted.

There's no subscription, no license key and no account.

<p align="center"><img src="docs/images/pastelens-history-image.jpg" width="800" alt="The PasteLens Clipboard Library with a sample invoice picture selected and the text recognized in it shown below"></p>

## Download

### ⬇️ [Download PasteLens.dmg](https://github.com/smanke-org/PasteLens/releases/latest/download/PasteLens.dmg)

1. Open the DMG.
2. Drag **PasteLens** to **Applications**.
3. Open PasteLens. When macOS asks, allow **Accessibility** so it can paste into other apps.

Requires macOS 26 or later.

## See it in action

[![Watch the PasteLens demo video](docs/images/pastelens-demo-poster.jpg)](https://stevemanke.com/pastelens/)

[Watch the narrated demo](https://stevemanke.com/pastelens/) (under three minutes, with captions): Quick Paste into Word, text in pictures, pastebins, plain paste and typing out in Safari, filters with Apple Intelligence, the stack, snippets, secrets, sync, Activity and the command line. Every clipping in it is a made-up sample.

## What it does

- **History**: everything you copy, including text, rich text, links, colors, images and files, ready to paste again. You choose how many clippings to keep by typing a number (0 keeps everything) and, optionally, how many days.
- **Quick Paste (⌃`)**: search and paste from any app. Search shows the clippings that contain every word you type, with a count, and falls back to close matches that allow for typos only when nothing matches exactly. ⌘1–⌘9 paste directly, ⇧↩ pastes plain text, ⌥↩ types the text out for fields that block pasting, Tab and Shift-Tab move down and up the pastebins, and Option-Tab and Shift-Option-Tab move right and left along the views across the top. There's an optional "release to paste" mode that works like ⌘⇥.
- **Clipboard Library keys**: while you search, ↑ and ↓ move through the list (⇧ extends the selection) and ↩ pastes, without leaving the search field. With the search field empty, ← and → move up and down the sidebar. Tab and Shift-Tab also step through the sidebar, and ⌃1–⌃9 move the selection to a pastebin.
- **Pastebins and smart pastebins**: save clippings you want to keep. Smart pastebins collect clippings automatically by rules such as kind, text, source app, size or age.
- **Filters (⌘↩ in Quick Paste)**: 50+ built in, including case styles, encoding, find and replace with a live regex tester, line operations, JSON, Markdown, HTML, translation and Apple Intelligence (summarize, fix grammar, rewrite). You can also build your own from steps, including JavaScript and shell scripts, and give any filter its own shortcut. Pin the filters you use most to the top of the Filters list, in the order you choose. The Copy with Filter menu and the menu bar menu's Filters submenu list them first.
- **Export as files**: select any number of clippings and drag them to the desktop or Finder, or choose Export… (⌘E). Each becomes its own file (.txt, .rtf, .png, .webloc, or a copy of the original file); several land in a folder, and holding ⌥ makes one combined text file.
- **Stack**: queue clippings and paste them one after another with ⌃⇧⌘V. "Collect" mode adds each copy as you go.
- **Snippets**: reusable text with placeholders such as `{date:yyyy-MM-dd}`, `{clipboard}`, `{input:Name}` and `{cursor}`. Snippets can expand from typed abbreviations (optional). If [ExpansionLens](https://github.com/smanke-org/ExpansionLens) is expanding too, PasteLens offers to turn its own expansion off so nothing expands twice.
- **Smart clipboard**:
  - Text in screenshots and images is recognized on your Mac, so you can search it.
  - Colors get swatches in every notation.
  - Links show a preview.
- **Secrets stay secret**: API keys, private keys, card numbers, one-time codes and password-like text are hidden, never synced, and deleted after a few minutes. Copies that password managers mark as private are never recorded.
- **Encrypted sync**: history, pastebins, filters, snippets and settings sync through iCloud. Every record is sealed with AES-256-GCM on your Mac. The key is protected by a passphrase that never leaves your Macs.
- **Automation**:
  - Shortcuts actions.
  - A `pastelens` command-line tool.
  - An MCP server for AI assistants.
  - `pastelens://` URLs.
- **Activity (Settings › Activity, and Activity in the Clipboard Library)**: graphs of how many times you copied and how many times you pasted, plus a day-by-day heatmap, a running total and your weekly rhythm, widening from 7 days to a year as you use PasteLens. With sync on, each bar is split by Mac in its own color, and every Mac's totals are listed below. Only numbers are kept, and they sync encrypted like everything else.
- **Import**: brings over Pastebot clippings, pastebins and `.pastebotfilter` files.

## Screenshots

<table>
<tr>
<td width="50%"><img src="docs/images/pastelens-quickpaste.jpg" alt="Quick Paste with views across the top, pastebins on the left, and a copied API key hidden because it looks like a secret"><br><sub><b>Quick Paste.</b> Search and paste from any app; secrets stay hidden.</sub></td>
<td width="50%"><img src="docs/images/pastelens-qp-filter.jpg" alt="Quick Paste's filter list with Make Professional selected and the rewritten meeting notes shown as the result"><br><sub><b>Filters in Quick Paste.</b> Transform text before you paste it.</sub></td>
</tr>
<tr>
<td width="50%"><img src="docs/images/pastelens-filter-editor.jpg" alt="The filter editor building a Slug filter from Plain Text, Change Case and Find and Replace steps, with before and after text"><br><sub><b>Build your own filters.</b> Steps run in order, with a live before and after.</sub></td>
<td width="50%"><img src="docs/images/pastelens-snippet-editor.jpg" alt="The Meeting Follow-up snippet with the ;sig abbreviation, input, weekday and cursor placeholders, and a preview"><br><sub><b>Snippets.</b> Reusable text with placeholders and abbreviations.</sub></td>
</tr>
<tr>
<td width="50%" align="center"><img src="docs/images/pastelens-stack.jpg" width="300" alt="The Stack window with three queued clippings, a Collect checkbox and a First In, First Out choice"><br><sub><b>Stack.</b> Queue clippings and paste them one after another.</sub></td>
<td width="50%"><img src="docs/images/pastelens-history-activity.jpg" alt="Activity in the Clipboard Library: copies and pastes over 90 days, each bar split between a MacBook Pro and a Mac Studio"><br><sub><b>Activity.</b> How much you copy and paste, split by Mac.</sub></td>
</tr>
</table>

## Sync and encryption

Turn on sync in **Settings › Sync** and choose a passphrase. Enter the same passphrase on your other Macs.

- PasteLens syncs through CloudKit, Apple's iCloud database, one small record per change. Other Macs fetch only what changed, and iCloud tells them when there's something new.
- A random 256-bit key seals every record and every clipping's bytes with AES-256-GCM before they leave your Mac. Apple only sees record names, dates and ciphertext.
- That key is stored in iCloud only after being wrapped with a key derived from your passphrase (PBKDF2-SHA256, 600,000 rounds). On each Mac, the key is kept in the login keychain.
- When two Macs change the same thing, the newer change wins on every Mac. Deletions travel as records too, so a Mac that was offline can't bring something back.
- Secrets and clippings over the size limit you set stay on the Mac where they were copied.

## Storage

Clippings are kept in an SQLite database with a full-text index (`~/Library/Application Support/PasteLens/PasteLens.sqlite`), and each clipping's bytes are kept in its own file beside it. Lists load a page at a time and search uses the index, so PasteLens stays quick with tens of thousands of clippings. Versions before 1.0.6 kept a `library.json`; it's moved into the database automatically and the old file is kept as `library-before-database.json`.

## Command line and AI agents

PasteLens is also a command line tool, so scripts and AI agents (Claude Code, Codex) can search and read your clippings, save text as a clipping, pin clippings and move them into pastebins, copy one to the clipboard, run filters, expand snippets and pause recording. Commands run in the open app, and its windows show each change at once. Link it once to type `pastelens`:

```bash
ln -s /Applications/PasteLens.app/Contents/MacOS/PasteLens ~/.local/bin/pastelens
```

```bash
pastelens help
pastelens clips list --search invoice --json
pastelens clips show 3f2a9c1e
pastelens filters run "Title Case" --text "the quick brown fox"
pastelens clips move 3f2a9c1e --to Work
```

Every command takes `--json`. Deleting and clearing History only show what they would do until you add `--yes`, and clippings that look like secrets are listed by title only, never their text. For MCP apps such as Claude Desktop, the same commands are served by `/Applications/PasteLens.app/Contents/MacOS/PasteLens mcp`:

```bash
claude mcp add --scope user pastelens -- /Applications/PasteLens.app/Contents/MacOS/PasteLens mcp
```

### The older pastelens tool

**Settings › Advanced** still copies the install command for the earlier `pastelens` tool (in `Contents/Helpers`) and the MCP configuration for its server. Its commands also work through the link above:

```bash
pastelens get-clippings --query invoice --limit 5
pastelens apply-filter --filter-id "Title Case" --text "the quick brown fox"
pastelens write-to-pasteboard --text "Hello" && pastelens paste-clipboard
```

## Updates

The GitHub version checks for new releases. In **Settings › General** you choose whether updates install automatically, whether it asks first, or whether it never checks, and how often it looks: once a day unless you pick another number of hours, days, weeks or months. The update window shows what's new in the latest releases. Each download's signature and notarization are verified before it is installed.

## Building

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
swift test          # PasteLensKit: filters, encryption, database, sync merge, import, bridge
./build_app.sh      # archive, then export for Developer ID with the CloudKit provisioning profile
./release.sh 1.0.1  # build, notarize, DMG, GitHub release
```

`project.yml` defines the app and its two helper tools. The **AppStore** configuration builds a sandboxed version with no updater, which syncs through PasteLens's own iCloud container. Archive it from Xcode with automatic signing.

## License

© 2026 Steve Manke. All rights reserved.
