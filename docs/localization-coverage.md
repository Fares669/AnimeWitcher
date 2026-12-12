# Interface languages

The interface language is selectable in **Settings → General → Language**.
Arabic remains the default. English switches app-localized text to English; **Use device
language** uses the first Arabic or English language in the device preferences.
If neither is supported, it shows Arabic. A manual selection is saved under
the existing `language` preference. This does not change content providers,
subtitle preferences, catalogue language, text supplied by a provider, links,
account state, or stored route and media identifiers.

## What this covers

- Flutter's Arabic and English localization delegates, including the original
  407 built-in messages, four new settings/navigation messages and four
  relative airing messages (415 each).
- Existing paired UI copy from `appText`, the language picker and its
  save/cancel/error states, General settings labels, the phone menu navigation
  and taskbar labels, and app-owned labels in the macOS menu bar.
- English plurals and the same typed arguments in parameterized strings.
  `app_ar.arb` is still the template, so both catalogs share the same method
  signatures. To update the checked-in Dart files, run `flutter gen-l10n`.
- The iOS and macOS bundle metadata advertises `ar` and `en`, which Flutter
  localizes. This does not change the native development region.

## Remaining translation work

This is not a full English translation of every screen. Among the UI paths
reviewed, a simple source scan still found 214 directly written Arabic text,
label or tooltip examples: 67 in Settings, 45 in More, 38 in Details, 25 in
Reader, 12 each in Home and shared widgets, 10 in Player, and 5 in Search.
These are a lower-bound sample, not a count of the whole application. The
largest visible gaps include some account screens and the drawer's account
banner, More/season pages, Reader tools, and a few episode/quality controls.
Some relative time and catalogue captions also still return Arabic-only text.
Arabic provider titles, episode labels and server metadata remain as supplied.

For new text, use a generated localized message when parameters or plurals
are involved, and keep translated labels independent of stored keys and
provider queries. Respect the current text direction for controls and
paragraphs; keep directional media icons and intentionally fixed navigation
geometry unchanged.

## Verification

The focused `locale_policy_test.dart` and `app_language_settings_test.dart`
fixtures use in-memory data. They cover Arabic and English direction, saved
selection and reload, a live device-language change and unsupported fallback,
ordered saves, English plurals/placeholders, cancellation and save errors, and the
actual Settings language picker at default and enlarged text sizes. A Flutter
widget fixture does not establish full native device or screen-reader parity.
The Apple property lists were checked as data; no native app was built here.
