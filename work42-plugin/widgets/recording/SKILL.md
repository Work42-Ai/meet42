---
name: widget-recording
description: |
  How the meet42 Recording widget renders live conversation, owns the active
  meeting pill, and decides when an auto-detected recording stops.
---

# Recording widget

Recording has three responsibilities after Calendar hands off a detected
meeting session:

1. Render `<meeting/recording_dir>/conversation.jsonl` as live chat bubbles.
2. Present the active-meeting pill with the detected app identity and session.
3. Follow that app's microphone activity and own the 10-second Stay/Stop decision.

Calendar owns global mic-open detection and session creation. Capture is Work42's: the
extension records through `services.audio` and writes the transcript from `services.speech`
(`MeetingRecorder`), which has no mic-close or UI policy and ends only when this widget (or Calendar's
setup failure path) asks it to, or when its scope ends (Work42 quit, the agent's session went away).

Microphone is **You** and system audio is **Them**. The voices within Them are not told apart (Work42's speech service does
no speaker diarization); the agent can still name Them in `speakers.json`.

## Transcript avatars and speaker names

Each transcript line shows a guest-list-style avatar: **You** with your initials (from the linked event's current-user
attendee, else "Y"), **Speaker N** with an "SN" avatar whose colour is stable for the meeting, and **Them** with a grey
avatar. When the agent matched a speaker to an attendee in the Summary stage it writes `speakers.json` into the
recording folder, `{"Speaker 1": {"name": "Marcus Lee", "email": "marcus@acme.com"}}` (`email` and `person_id` optional;
the flat `{"Speaker 1": "Marcus Lee"}` form still works). That speaker's lines then show the person's name and the same
avatar the guest list shows (the colour comes from the email). The agent writes only confident matches; the rest stay Speaker N.

## Header labels (every tab)

"Recording didn't start" (amber) while the last Record press failed (the reason is in the tile's banner), which opens
this widget (`meet42://widget/recording`); "meet42 needs setup" (amber) while any permission is
not granted, which opens the permissions widget. There is no label while recording: the Stop button shows the time.

## Tile

The tile reads the session's `meeting/recording_dir` pointer, then tails
`conversation.jsonl`. `You` renders as a trailing accent bubble. `Them`
renders leading and uses `speakers.json` when a resolved speaker is available.
System-event rows render as centered cards. A missing pointer or empty file
shows the waiting state.

## Stable meeting metadata

The Calendar handoff writes these `meeting/*` keys before presenting
Recording:

| Key | Meaning |
|---|---|
| `recording_dir` | The recording's folder, `~/.work42/meet42/recordings/<id>`, returned by the recorder. |
| `started_at` | ISO 8601 capture start. |
| `title` | Matched calendar title, or detected app name for ad-hoc calls. |
| `source_app` | Detected meeting app display name. |
| `source_bundle_id` | Bundle id used for the native icon and the scoped microphone activity. |
| `scheduled_start` / `scheduled_end` | Optional matched-event bounds. |
| `ended_at` | Written only when Recording/manual controls explicitly stop. |

`MeetingRecorder` is recording truth. Recording compares its stored `recording_dir` with the folder
the recorder is running in before presenting or controlling the pill.

## Background agent

`RecordingMeetingAgent` is one agent per session. It reconciles storage with
recording status once on activation/relaunch and once when the pill mounts,
then presents the pill for an active recording and follows Work42's microphone
activity (`services.microphoneActivity`, SDK 3.6.0) scoped to
`meeting/source_bundle_id` and its helper processes.

The stream starts with a snapshot of what is recording now, then reports when
that app opens or closes the microphone; only the first opener and the last
closer count. If the stream ends, the header shows "Call detection paused" (or
"Update Work42 to 3.6" on an older Work42), nothing is concluded about the call,
and it is opened again after a short wait. Listing devices and microphone
activity need no permission: macOS does not protect them. While recording or
awaiting the mic-close decision, one cancellable 15-second activity heartbeat
keeps the already-active background session alive; it has no authority to wake
an inactive session. There is no perpetual per-session storage polling. All
microphone activity, reconciliation, countdown, and heartbeat tasks are
cancelled when the agent stops or hot-reloads.

Mic-open keeps or restores the active state. Mic-close shows a 10-second
`Auto-stopping` prompt. `Stay` suppresses further close handling until the app
opens its mic again. `Stop` and countdown expiry share one idempotent completion
attempt: send final activity, stop the recorder, verify the single
`meeting/ended_at` write succeeded, then enter stopped state and dismiss. The
storage write's existing workflow nudge advances the active session normally;
there are no transition retries or forced workflow transitions.

## Pill

Calendar detection/setup and Recording recording/auto-stop all use
`WidgetPillAccessoryShell`, so the 412x108 frame, native-app icon, typography,
32-point actions, and progress rail remain fixed across handoff. The active
pill's state content is:

- Row 1: native macOS icon resolved from `source_bundle_id` (generic video only
  when resolution fails), the authoritative session name, and source/timing
  context. Recording resolves the name from the session database and uses
  stored meeting metadata only as a backward-compatible fallback.
- Row 2: schedule status, Liquid Glass **Open Session**, and a live Stop timer.

Matched meetings show a remaining-time rail that drains from right to left.
It is violet normally, amber during the final five minutes, and empty after the
scheduled end while the label becomes red `Over by X min`. Ad-hoc meetings
show `In Progress` and no rail.

**Open Session** invokes `global.openLink` with
`work42://session/<session-id>`. The prompt preserves the same app icon and
title, replacing row 2 with `Auto-stopping in Ns`, **Stay**, and **Stop**.

## Manual controls

The action-area microphone picker and manual Record/Stop remain available. They are the `selectMic`, `record-start`
and `record-stop` intents (palette ids `widget.recording.record-start` and `widget.recording.record-stop`), the same on the
Mac, on the iPad (served by the Mac) and for agents. The picker lists Work42's input devices
(`services.audio.inputDeviceChanges()`, kept current as devices come and go) and saves the choice, by Core Audio UID, in
the plugin's own store (`~/.work42/meet42/plugin-store/microphone.json`; with no choice the system default input is
marked). The first time, the choice and device list are imported once, read-only, from the old
`~/.work42/meet42/mic-input-device.json` and `mics-cache.json`. The recorder passes the choice to Work42 as the microphone
to record. Record returns at once and the start
finishes in the background (the first Record can wait on macOS's permission prompts); a failure shows in the tile's banner
(`recording/start_error`). Manual Record starts the recorder, stores
`recording_dir` and `started_at`, and presents Recording. Because manual
recordings have no `source_bundle_id`, they show `In Progress` and do not follow
microphone activity. Manual Stop uses the same explicit stop and `ended_at` path.
