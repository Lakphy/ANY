# Changelog

All notable changes to ANY are documented in this file.

## [0.0.13] - 2027-01-02

- Asking for Location now starts a brief location lookup so macOS can show the permission prompt and list ANY in Location Services. The lookup stops as soon as permission is decided.
- If Location Services is off, ANY opens that Settings pane. Retrying after ANY has already asked also opens Location Services.

## [0.0.12] - 2027-01-02

- General settings now show whether launch at login is on, waiting for system approval, or failed. The toggle refreshes when you return from System Settings, and ANY opens Login Items when macOS still needs your approval.
- Find General settings by searching for launch at login, including 开机启动 and related terms.

## [0.0.11] - 2027-01-02

- The Accessibility guide again asks you to drag ANY into the list. The whole guide card is the drag source, so you can drag from the icon or the surrounding card into Accessibility or Screen Recording.

## [0.0.10] - 2027-01-02

- On macOS 27.3 and later, the Accessibility guide no longer asks you to drag ANY into the list. Add ANY.app with the + button at the bottom of System and App Protection Overrides, or reveal ANY in Finder from the guide card.
- The permission guide card can reveal ANY in Finder. Screen Recording still accepts dragging the ANY icon into the list.
- Debug builds use a separate bundle identifier so they no longer share Accessibility and other permission grants with the Release app.

## [0.0.9] - 2027-01-02

- Check Accessibility against every app, so the status stays stable when ANY is in front. If ANY is already in the list but still shows as unauthorized, remove the old entry and add it again.
- Recheck permissions together, and skip a duplicate full check right after launch. Returning to the permission page or leaving System Settings rechecks only when the last check is stale.
- Record which required permissions are granted in diagnostics, without query text, clipboard contents, or other private details.

## [0.0.8] - 2027-01-01

- Dock the permission guide card beside the System Settings window. When ANY is missing from the Accessibility or Screen Recording list, drag the ANY icon from the card into that list.
- Recheck every permission on demand from the onboarding page and the guide card, including Screen Recording.
- Keep ANY open when System Settings asks to quit and reopen after a Screen Recording grant, then continue the guide. If ANY is relaunched mid-guide, the remaining steps resume.

## [0.0.7] - 2027-01-01

- Show each required permission as its own row on the onboarding page, with what it is for and whether it is granted.
- Start authorization to walk through missing permissions in order. ANY opens each system prompt or Settings pane, shows what to do, and moves to the next permission after it is granted. Pause the guide, or reopen the current step, without the page reopening Settings on its own.
- Keep a small guide card on screen while System Settings is in front, then return to the start button when every permission is granted.

## [0.0.6] - 2027-01-01

- Show a permission guide on launch until Accessibility, Screen Recording, Location, Automation, Pasteboard, and the background service are granted, then start using ANY. Missing Accessibility for selection translation opens the guide instead of the plain launcher.
- Keep clipboard history from watching or reading the pasteboard until onboarding is finished, so the system pasteboard prompt is not raised on its own.
- Return to the permission guide if Screen Recording or Automation is revoked after setup. Screen measure and the color picker do not start without Screen Recording.
- Expand runtime diagnostics for search ranking, card loads, actions, caches, and failures. Logs record timings and outcomes without query text, selection text, clipboard contents, URLs, paths, or other private details.

## [0.0.5] - 2026-12-29

- Press ⌘O to expand a selection card in ANY and continue with your edits, selected result, and translations in progress.
- Recognize prices with localized currency names, symbols, regional number formats, and tax labels, including 13,200日元（含税）.
- Edit either side of a currency conversion, enter arithmetic expressions, search for currencies, or swap the pair. Expand the card to compare favorite currencies, view recent trends, and look up archived rates by date.
- Adjust color channels and switch formats in the color editor, or compare a selected time across time zones.
- Keep automated tests isolated from your login keychain and personal history.

## [0.0.4] - 2026-12-06

- Pause keyboard input while cleaning the keyboard and click the on-screen button to resume typing.
- Switch between manual fan speeds and automatic system control. Manual settings can now stay active beyond five minutes.
- Measure several pairs of points on screen, choosing a new starting point for each measurement.
- Enter multiline text in the launcher and preserve line breaks.

## [0.0.3] - 2026-12-06

- Open local diagnostics from General settings to investigate slow searches, service failures, and fan control issues.
- Write diagnostic events in the background with bounded memory and disk usage. The app can continue running when log storage is unavailable.
- Remove selected text from selection logs. Search diagnostics record timings and outcomes without including the query.

## [0.0.2] - 2026-12-06

- Measure offsets and distances from a reference point on screen and capture text from a selected screen region.
- Set fan speeds independently with per-fan RPM sliders.
- Added a scroll indicator to the launcher home list.

## [0.0.1] - 2026-12-03

- Initial macOS 27 (Apple Silicon / arm64) release of ANY.
- Global hotkey launcher and selection popup with AI-powered card routing.
- Built-in extensions: Applications, Calculator (units, dates, currencies), Clipboard history, Color conversion & screen Color Picker, Emoji search, Fan Control privileged daemon, Flight & Weather lookup, Mac Information, System Controls, Translation, Web Search, World Clock, and City Overview.
- Bundled TSX DocumentRuntime for rendering interactive AI cards.
