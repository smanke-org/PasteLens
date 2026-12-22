# PasteLens for iPhone and iPad: App Store Connect listing (draft)

A separate listing from the Mac app's. The price is free. Version 1.0, build 1.

## App information

- **Name (30 max):** PasteLens: Clipboard History
- **Subtitle (30 max):** Your Mac clippings, encrypted
- **Category:** Productivity. Secondary: Utilities.
- **Bundle ID:** com.smanke.PasteLens.ios
- **SKU:** pastelens-ios
- **Content rights:** no third-party content
- **Age rating:** 4+ (none of the content questions apply)
- **Copyright:** © 2026 Steve Manke
- **Support URL:** https://stevemanke.com/pastelens/
- **Privacy policy URL:** https://stevemanke.com/pastelens-privacy-policy/
- **Availability:** every country and region except China mainland
- **Release:** automatic after approval

## Promotional text (170 max)

What you copied on your Mac, on your iPhone and iPad. Search it, pin it, and insert it in any app with the PasteLens keyboard. Encrypted before it reaches iCloud.

## Description

PasteLens keeps what you copy so you can use it again. Copy something on your Mac and it's on your iPhone and iPad, ready to insert in any app.

INSERT IT ANYWHERE
- The PasteLens keyboard shows your recent and pinned clippings, pastebins and snippets in any app.
- Tap a clipping to insert it, or touch and hold to read all of it first.
- Search right from the keyboard.

SAVE WHAT YOU COPY
- Tap Paste when PasteLens offers what's on the clipboard.
- Add the Save Clipboard button to Control Center, the Lock Screen or the Action button.
- Send text, links and pictures from any app with the share sheet.
- Use the Shortcuts actions to add, find and copy clippings.

KEEP IT ORGANIZED
- Pin what you use often and sort the rest into pastebins.
- Smart pastebins gather links, images and colors for you.
- Snippets fill in dates and ask for names as you use them.
- Filters clean up text, change case, sort lines and more.

PRIVATE BY DESIGN
- Clippings are encrypted on your device.
- Sync is optional. It uses your own iCloud account and a passphrase only you know, and everything is encrypted before it's uploaded.
- Text that looks like a password, key or card number is hidden, never synced, and deleted after a few minutes.
- No accounts, ads, analytics or tracking.

GOOD TO KNOW
- To see what you copy on your Mac, you need PasteLens on the Mac too, version 1.4 or later, with sync on. PasteLens also works on its own.
- iOS doesn't let any app watch the clipboard in the background, so on iPhone and iPad you choose what to save.
- The keyboard needs Allow Full Access, because iOS otherwise keeps it from the key that unlocks your clippings. It never records or sends what you type.

## Keywords (100 max)

copy,paste,keyboard,snippet,text,sync,mac,manager,shortcut,pin,notes,encrypted,pasteboard,template

## What's New (first version)

First release.

## Screenshots: docs/appstore/iphone (1320×2868) and docs/appstore/ipad (2064×2752)

1. "What you copied on your Mac, on your iPhone" / "Your clipboard history on iPad"
2. "Insert it in any app from the keyboard" / "Snippets that fill themselves in"
3. "Pinned clippings, pastebins and snippets"
4. "Pictures, links and colors too"
5. "Snippets that fill themselves in"

Made from a Debug build with `PL_TEST=store PL_SAMPLES=store`, and `testStorePictures` for the keyboard.

## App Privacy (suggested answer)

**Data Not Collected.** Synced clippings go to the person's own private CloudKit database, encrypted on the device with a key the developer never has.

## Export compliance (suggested answer)

The app uses only the encryption in Apple's operating system (CryptoKit and CommonCrypto), so `ITSAppUsesNonExemptEncryption` is `NO`.

## App Review notes

PasteLens is a clipboard history. No account or sign-in is needed, and it works without the Mac app.

To try it:
1. Copy some text in another app and open PasteLens. A bar offers what's on the clipboard: tap Paste to add it. You can also tap + to write a clipping.
2. Keyboard: Settings › Apps › PasteLens › Keyboards, turn on PasteLens and Allow Full Access. In any text field, hold the globe key and choose PasteLens. Tap a clipping to insert it.
3. Control Center: tap +, Add a Control, and search for PasteLens. Save Clipboard opens the app and saves what was copied last.
4. Sync (optional): Settings › Sync is off, and choose any passphrase. The device must be signed in to iCloud. Clippings then appear on other devices with the same iCloud account and passphrase.

Why the keyboard asks for Full Access: clippings are stored encrypted, and iOS lets a keyboard read the shared keychain item that decrypts them only with Full Access. The keyboard makes no network connections and doesn't record or send what is typed. Without Full Access it still types letters, and it explains how to turn Full Access on.

PasteLens never reads the clipboard in the background. It reads it when the person taps the system Paste button or the Save Clipboard control, or uses a snippet that includes the clipboard.
