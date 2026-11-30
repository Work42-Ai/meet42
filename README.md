# meet42

A local, private meeting plugin for [Work42](https://github.com/work42-ai/work42) on macOS: it reads your calendar,
records and transcribes a meeting on-device (including the other side of the call), and prepares a brief and a
summary for each event session.

Nothing leaves your Mac: audio is transcribed on-device, and recordings and transcripts stay in `~/.work42/meet42`.

## Install

meet42 is built in to Work42: the app installs it at launch and updates it with the app. There is no standalone
download and, since 2.4.0, no command-line tool: everything goes through Work42's services and the plugin's own tools.

## Permissions

**meet42 holds no macOS permission** (since 2.0.0). Work42 holds them for the plugin and does the work: it records the
audio, transcribes it and reads the calendars for it. So macOS's prompts and System Settings name **Work42**, not meet42:

| Permission | Used for |
|------------|----------|
| Calendar | list meetings and prepare sessions |
| Microphone | record meeting audio locally |
| Speech recognition | on-device transcription |
| System audio recording only | hear the other side of a call (nothing records your screen) |

The **meet42 permissions** widget in an event session shows where each stands and has a **Grant** or **Open Settings**
button per row.

## For agents

An event session's agent reads the event with the plugin's `calendar` tools (`get_event`, `list_events`; the event
includes `notesHTML`, the notes as sanitised HTML) and the recording with its `recordings` tools (`recording_status`,
`start_recording`, `stop_recording`, `read_transcript`). Work42 records the meeting (the Record button in an event
session, or the prompt when a call app opens the microphone) into `~/.work42/meet42/recordings/<id>/`: a file per side
(microphone, system audio) and `conversation.jsonl`, the live transcript (microphone is "You", system audio is "Them").

## The Work42 plugin

`work42-plugin/` is the Work42 plugin: an `event` session type, a meeting workflow, and widgets for event
details (with the guest list), recording, annotations, the calendar, and a **meet42 permissions** tile that shows
the four permissions above and lets you grant each. The plugin runs in its own extension process (`runtime: extension`)
and reaches the microphone, speech recognition and calendars only through Work42's services. Its Brief and Recap tabs
show the meeting's brief and summary as artifact tiles (they appear once the agent writes them). It can't be removed or
updated on its own, and is pinned in Work42's `BuiltInPlugins.json`.

## Develop

```bash
swift test                                   # unit tests (needs the work42-sdk checkout, see Package.swift)
work42 plugin build work42-plugin --out <dir> # build the plugin and its extension, as Work42 does
```

The extension's sources (`work42-plugin/extension/Sources`) are also built here as the `Meet42Widgets` library the
Work42 iPad app links (`swift build --target Meet42Widgets`).

## Release

A release is a signed, notarized package made on this Mac with `scripts/release-plugin.sh` (`--check`, `--dry-run`,
`--publish`, `--pin`; see the script's header); Work42 pins it in `app/BuiltInPlugins.json`. `.work42-version` names the
Work42 release whose `work42` CLI packages the plugin. `scripts/test-release-plugin.sh` tests the script without
publishing anything.

## Origin

Extracted from [`work42-plugins`](https://github.com/Work42-Ai/work42-plugins) (`meet42-cli/` and `meet42/`).

## License

MIT, see [LICENSE](LICENSE).
