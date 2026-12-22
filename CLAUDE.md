# PasteLens

Drive the app with `pastelens` (the app binary; `pastelens help`). See `.claude/skills/pastelens/SKILL.md`. Commands live in
`App/Agent/AgentCommands.swift`; test them on a Debug build with `APP_STORE=/tmp/<name>`, which starts a test copy on its
own clippings and settings with no sync, keychain, clipboard watching or shortcuts (Release builds ignore it). Never add a
build target or product named `pastelens` for it: the existing helper in `Contents/Helpers` already has that name.

## iPhone and iPad app

Scheme `PasteLensPhone`: `iOS/` (app), `iOSKeyboard/`, `iOSShare/`, `iOSShared/` (what the app and its extensions share).
Its logic is `PhoneLibrary` in `Sources/PasteLensSync`, tested by `swift test` against a fake iCloud. It has its own version
number in `project.yml`; `release.sh` only releases the Mac app. The keyboard links `PasteLensKit` only, to stay small.

A Debug build started with `PL_TEST=<name>` uses its own library and settings, `PL_SAMPLES=1` fills it with made-up clippings, and
`PL_SCREEN=<detail|image|secret|snippets|snippet|settings|sync|sidebar>` opens one screen for a screenshot. UI tests are in
`iOSUITests/`; they turn the keyboard on in the simulator's Settings themselves. Use a simulator made for testing.

A Debug phone build syncs with the development iCloud, so it can't see clippings from an installed Mac app. To test with the live
one, use the `Live` configuration, which keeps its own library on the phone. It works on the person's real clippings, so ask first.
