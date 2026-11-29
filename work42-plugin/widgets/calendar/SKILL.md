---
name: widget-calendar
description: The meet42 Calendar widget — Day/Week/Agenda calendar-event views with per-calendar and per-event AI assist-mode pickers.
---

# Calendar widget

A calendar-only port of the app's Meetings view. Renders your real calendar
events in a Day / Week / Agenda layout (macOS Calendar.app-style hour grid with
collision-laid-out event blocks, an all-day strip, and a live current-time
line), and lets you set the AI assist mode per calendar and per event.

- **Data source:** Work42's calendar service (`services.calendar`) for the active window's events, and the plugin's own
  store (`PluginStore`, `~/.work42/meet42/plugin-store/`) for the per-calendar/-event assist modes and the sessions
  linked to events. Toggling a mode writes `assist.json` there; the onCreate hook writes `links.json`. It refreshes when
  the calendars report a change, when the store's files change (checked every ~2s while mounted), and every minute. When
  the calendar service is missing or Calendar access is not granted, the widget shows the service's own error above the
  grid instead of failing. Events are drawn under the composite id (`<host event id>:<occurrence start>`) that sessions and
  modes have always been filed under.
- **One-time import:** on first use `PluginStore` imports the session links (`session_id`, `session_dir`, `prep_fired_at`)
  from the old `calendar.db` and the modes from `modes.json`, read-only (it reads a private copy of the database). Existing
  entries in the store win, each source is marked done only when read completely, and re-running changes nothing. The
  microphone choice (`mic-input-device.json`, `mics-cache.json`) is imported the same way.
- **Stream ends:** if the microphone activity stream ends, an undecided prompt is taken down, the header says "Call
  detection paused" (or "Update Work42 to 3.6" on an older Work42), and the stream is opened again after a short wait.
- **Event session types:** the session an assisted event gets is not always an
  `event`. Each calendar has a session type (default `event`) and one event can
  override it (`assist.json`: `calendarTypes` / `eventTypes`; clearing one follows the
  calendar's); the widget's type picker lists the `session_types` tool's rows.
  The event's type is its override, else its calendar's, else `event`. The
  reconciler passes that type, and the workspace of the widget's own session
  (`session_show` → `workspace_id`), to `schedule_add` for the T-15 entry; if the
  workspace cannot be read it skips that cycle and tries again on the next.
- **Assist modes:** clicking an event opens a popover with its details; a
  view-only event offers "Enable AI assistance" (a per-event override). The gear
  button opens a settings popover with a per-calendar AI-assistance toggle.
  Colors: AI Assisted = violet, View only = blue, AI scheduled = orange.
- **Detection pill:** the Calendar background agent is the sole pre-session
  mic-open owner. One machine-wide stream of Work42's microphone activity
  (`services.microphoneActivity`, SDK 3.6.0, for Zoom, Teams, Slack, FaceTime,
  Chrome and Safari and their helper processes; no permission needed) presents
  the detected call app's native icon with Skip / Record now and a 10-second countdown. It is
  shown as the `meet42.meeting-detected` notification (declared in `plugin.yaml`
  `notification_types`, posted with `notification_post` and taken down with
  `notification_dismiss`), in the theme accent, so it queues behind any other pill.
  A nearby calendar event is attached only when its effective mode is
  `assisted`, it has a linked session id, and that session still resolves.
  View-only, AI-scheduled, unlinked, and stale-linked events are ignored
  completely; their title, event id, and schedule never leak into an ad-hoc
  call. The prompt title is the existing session's authoritative name, or the
  exact future ad-hoc session name chosen before the prompt appears.
  Starting begins a recording through Work42 (`MeetingRecorder`), keeps the same 412x108 shared pill
  shell and meeting identity while its lower row reports setup progress, then
  seeds an existing prepared event session or runs
  `session_start` for a new one.
- **Handoff metadata:** Calendar writes `meeting/recording_dir`,
  `meeting/started_at`, `meeting/title` (the stable session name), `meeting/source_app`, and
  `meeting/source_bundle_id`. Matched events also receive
  `meeting/scheduled_start` and `meeting/scheduled_end`. Once ready, Calendar
  swaps its pill for that session's Recording pill without selecting the
  session in the main UI.
- **Failure behavior:** setup failures explicitly stop the just-started
  recording and leave a visible Retry action in the Calendar pill. Calendar
  only cancels a mic-close while the initial prompt is undecided; Recording
  owns active-meeting close behavior after handoff.
- **Idle pill:** outside detection/setup, `makePillView` renders a compact "Up
  Next" agenda (the next few upcoming events).
- **Out of scope (dropped from the app original):** AI-schedule authoring/UI,
  PlannedDay work-blocks, the sync-status/access header chip, and "Open in
  Calendar". Re-surfaced later via a separate collection.

## Background sync and the event popup

**No calendar copy.** The plugin no longer keeps a copy of your calendar: every view reads `services.calendar` (with the
Calendar permission Work42 holds for meet42) when it needs events, so a new or edited event shows up as soon as Work42
reports the change. The background agent's T-15 reconciler (`PrepReconciler`) reads the next 30 days from the service, the
modes and session links from `PluginStore`, and schedules a session for each assisted event that has none; mic detection
(`NowEvent`) picks the current or imminent event the same way. A calendar that cannot be read skips the cycle and is
logged in `~/.work42/meet42/trace.jsonl` (`src: reconcile`, `calendar-unavailable`); the legacy import is logged as
`src: import`, `legacy`.

**Event popup.** Clicking an event opens a popup in the Event details style: the calendar's colour bar, source and
status chips, title, absolute time, the meeting link (with its provider and a copy button), location, guests with their
replies, and the description (the notes as sanitised HTML; Google's `-::~:~::~` divider lines are dropped and long lines
wrap, so nothing scrolls sideways). The popup is 440 points wide and as tall as its content, up to 640 points; the body scrolls vertically and the button row stays at the bottom:
- **Join meeting**, opened by macOS (the Zoom or Teams app when installed, otherwise your browser).
- One AI control: **Open session in Work42** when the event has a session; **Create session now** (with a caption
  "A session is created automatically at h:mm", 15 minutes before the start) when the event is AI-assisted and has no
  session yet; **Enable AI assistance** on a
  view-only calendar.

**Create session now** creates the event session in the foreground through the app's global `session.open` intent
(`typeId` `event`, the title as `name`, `args.event_id`), so Work42 shows its "Setting up your Session" overlay and then
opens the session selected, like a session started from the app. It then cancels the scheduled `mtg:<id>` entry and
reloads the popup, so the event never gets a second session. The automatic session 15 minutes before the start is
still created in the background. The scheduler also skips events that already have a session.
