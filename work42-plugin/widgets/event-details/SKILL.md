---
name: widget-event-details
description: |
  How the Event details widget (session tab kindId widget:event-details) works on a meet42
  meeting session: the calendar event read live through meet42, the header time label, and
  the Join action.
---

# Event details widget

Shows the session's calendar event. The session stores only the event id (`meeting/event_id`); the widget runs
Work42's calendar service on appear and every 60 seconds, so it reflects edits made in the calendar (an event the
calendars no longer have is shown as a named error; there is no local copy to fall back to). The agent's
source for the event is the `get_event` tool of the `calendar` MCP: there is no `meeting.json`.

**Card:** the calendar's colour bar, a source chip ("Google · Work") and a status chip, the title, the absolute date
and time (all-day aware), the meeting link with its provider (Google Meet, Zoom, Microsoft Teams, Webex, otherwise the
host) and a copy button, the location (hidden when it is the meeting link), the guest list (a summary with an RSVP bar, then the guests grouped Going, Maybe, No reply and
Declined, each with an initials avatar, Organizer and You chips and an RSVP icon), and the
description (the event notes as sanitised HTML, rendered by the SDK markdown viewer, collapsed behind **Show more**).

**Not linked:** an event session created without a calendar event shows "Not linked to a calendar event". If `meet42`
is missing or `show` fails, the widget shows the error and the command that failed.

**Header label (every tab):** "Starts in N min" from 60 minutes before the start, "Live · N min left" during the
meeting, "Ended h:mm" afterwards. A second label names the guests by first name, "Yan, Ethan, Enmo and 4 more" (up to
4 guests are all named, beyond that the first 3 and a count), amber while anyone is tentative, pending or unknown.
Both open this widget (`meet42://widget/event-details`).

**Action:** **Join**, in the provider's brand colour, from 15 minutes before the start until the end, for an event
with a meeting link. It opens the link with the operating system (the Zoom or Teams app when installed, otherwise the
default browser), never inside Work42. It shows on the tab where this widget is.

## Session file

| File | Access | Description |
|------|--------|-------------|
| `<dir>/meeting.json` | read-only | The event snapshot (`{ event, snapshotAt }`), written by meet42. The widget decodes it through a local mirror of `CalendarEvent.Item` and reloads via a 1s file watcher when meet42 rewrites it. |

The widget never writes. It reads the session worktree dir from
`services.worktreePath`.

## Pill

`makePillView` renders a compact card: event title + time range + attendee
count.
