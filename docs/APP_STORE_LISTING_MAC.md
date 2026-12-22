# PasteLens for Mac: App Store Connect listing (draft)

A separate listing from the iPhone and iPad app's. The price is free. Version 1.4.0.

## App information

- **Name (30 max):** PasteLens for Mac. App names are unique across the store, so the two listings can't share one.
- **Subtitle (30 max):** Clipboard history and snippets
- **Category:** Productivity. Secondary: Utilities.
- **Bundle ID:** com.smanke.PasteLens
- **SKU:** pastelens-mac
- **Content rights:** no third-party content
- **Age rating:** 4+ (none of the content questions apply)
- **Copyright:** © 2026 Steve Manke
- **Support URL:** https://stevemanke.com/pastelens/
- **Privacy policy URL:** https://stevemanke.com/pastelens-privacy-policy/
- **Availability:** every country and region except China mainland
- **Release:** automatic after approval

## Promotional text (170 max)

Everything you copy, ready to use again. Find it from any app with Quick Paste, clean it up with filters, and keep it in sync with your other Macs, iPhone and iPad.

## Description

PasteLens remembers what you copy, including text, links, colors, images and files, so you can use it again.

QUICK PASTE
- Press a shortcut in any app, type a few letters, and press Return to copy what you found. Then press ⌘V.
- Search text inside screenshots and pictures. It's recognized on your Mac.
- See links, colors and images before you choose.

KEEP IT ORGANIZED
- Pin what you use often and sort the rest into pastebins.
- Smart pastebins collect clippings by kind, app, size or age.
- The Stack lines up several clippings and hands them over one after another.

CHANGE IT ON THE WAY
- More than 50 filters: change case, clean up text, find and replace, sort lines, format JSON, convert Markdown, translate and more.
- Build your own filters from steps, including JavaScript.
- Rewrite, shorten or summarize with Apple Intelligence on Macs that support it.
- Snippets fill in dates and ask for names as you use them.

PRIVATE BY DESIGN
- Your clippings stay on your Mac unless you turn on sync.
- Sync uses your own iCloud account and a passphrase only you know. Everything is encrypted before it's uploaded.
- Text that looks like a password, key or card number is hidden, never synced, and deleted after a few minutes.
- Copies that password managers mark as private are never recorded, and you can leave out any app.
- No accounts, ads, analytics or tracking.

ALSO ON IPHONE AND IPAD
Get PasteLens for iPhone and iPad to insert the same clippings with its keyboard.

PasteLens copies what you choose and you press ⌘V to paste it.

## Keywords (100 max)

copy,paste,manager,pasteboard,text,filter,stack,pin,sync,encrypted,ocr,template,productivity

## What's New (first version)

First Mac App Store release.

## Screenshots (2880×1800, no alpha): docs/appstore/mac

1. "Everything you copy, ready to use again"
2. "Find it from any app with Quick Paste"
3. "Change text before you use it"
4. "Light or dark, organized your way"

Made from a Debug build with the `APPSTORE` flag and `PASTELENS_DEBUG_STEP=store` (see `App/DebugComparison.swift`).

## App Privacy (suggested answer)

**Data Not Collected.** Synced clippings go to the person's own private CloudKit database, encrypted on the Mac with a key the developer never has. The daily paste counts for HabitLens go to the same person's private database.

## Export compliance (suggested answer)

The app uses only the encryption in Apple's operating system (CryptoKit and CommonCrypto), so `ITSAppUsesNonExemptEncryption` is `NO`.

## App Review notes

PasteLens is a clipboard history. No account or sign-in is needed.

To try it:
1. Open PasteLens. Its icon is in the menu bar.
2. Copy some text, a link and a picture in other apps.
3. Press ⌃` (Control and the key above Tab) to open Quick Paste. Type to search and press Return to copy a clipping, then press ⌘V where you want it. ⌘Return shows the filters.
4. Choose Clipboard Library in the menu bar menu to see everything it keeps.
5. Sync (optional): Settings › Sync, and choose any passphrase. The Mac must be signed in to iCloud.

This version doesn't ask for Accessibility or Input Monitoring. It never presses keys or pastes for the person: it puts the chosen clipping on the clipboard.

The app includes two small command line helpers (`pastelens` and `pastelens-mcp`) that let a person's own scripts or AI assistant read clippings from the open app. They're sandboxed, they do nothing unless the person sets them up in Settings › Advanced, and they never return the text of anything that looks like a password or key.

Copies that password managers mark as concealed or temporary are never recorded.
