# apple-reminders-mcp

A local MCP server, written in Swift, that gives Claude the macOS **Reminders** app through EventKit, Apple's calendar and reminder framework. It ships as a Claude extension.

Every argument and every key of a result is the EventKit property it maps to, with EventKit's type: enumerations by their Swift case names (`weekly`, `enter`, `predicateForIncompleteReminders`), dates in ISO 8601, date components as Gregorian `year`, `month`, `day`, `hour`, `minute`, `second` and `timeZone`, alarm offsets in seconds, colours as sRGB components. Results are JSON. What Reminders.app calls a list is an `EKCalendar`. There is no network, no credential and no cloud API: iCloud is only the sync engine that fills the local reminder store, and the gate is macOS privacy consent.

Not affiliated with or endorsed by Apple Inc.

## Tools

| Tool | What it does |
|---|---|
| `reminders_status` | Checks whether this server may reach Reminders, without asking macOS. Reads nothing. |
| `reminders_list_sources` | Lists every EKSource, the accounts that hold calendars, delegated ones included. |
| `reminders_refresh_sources` | Starts a synchronisation: asks every account that holds calendars to pull new data from its server, with EKEventStore.refreshSourcesIfNecessary. EventKit decides whether one is necessary, and it finishes after the call returns, so reminders and calendars read afterwards can differ from those read before. The call itself creates, changes and deletes nothing. |
| `reminders_list_calendars` | Lists every EKCalendar that holds reminders, what Reminders.app calls a list. |
| `reminders_create_calendar` | Creates a calendar for reminders in a source, with EKCalendar(for: .reminder) and EKEventStore.saveCalendar. A calendar's source is fixed at creation, and some sources do not allow calendars to be added: EventKit refuses then. The account syncs the new calendar to every device; reminders_delete_calendar undoes it. |
| `reminders_update_calendar` | Changes a calendar's title or color, with EKEventStore.saveCalendar. EventKit refuses a calendar that isImmutable. The previous values are overwritten and this server cannot restore them; the account syncs the change to every device. |
| `reminders_delete_calendar` | Permanently removes a calendar and every reminder in it, with EKEventStore.removeCalendar. It cannot be undone, and the account syncs the removal to every device. EventKit refuses a calendar that isImmutable, and some sources do not allow calendars to be removed. A calendar whose allowedEntityTypes holds event as well as reminder is a mixed one: without access to Calendar EventKit removes only its reminders and keeps the calendar, and the result says so. |
| `reminders_search_reminders` | Finds reminders with one of EventKit's three predicates: predicateForReminders (every reminder), predicateForIncompleteReminders (those not completed, filtered by due date) and predicateForCompletedReminders (those completed, filtered by completion date). A recurring reminder is read as its first incomplete occurrence. |
| `reminders_get_reminder` | Reads one EKReminder by calendarItemIdentifier, or by calendarItemExternalIdentifier, the server's own identifier, which is the same on every device. For a recurring set it reads the first incomplete reminder. |
| `reminders_create_reminder` | Saves a new EKReminder, repeating when it has recurrenceRules, which need a dueDateComponents. Date components without hour and minute make a whole-day reminder. Some sources refuse a location or a proximity alarm. The account syncs it to every device; reminders_delete_reminder undoes it. |
| `reminders_update_reminder` | Changes properties of one EKReminder and saves it, completed or not. A property left out stays as it is. isCompleted completes or reopens it, and calendarIdentifier moves it to another calendar. A recurring reminder needs a dueDateComponents. The previous values are overwritten and this server cannot restore them; the account syncs the change to every device. |
| `reminders_delete_reminder` | Permanently removes one EKReminder, completed or not. EventKit has no span for reminders, so a repeating reminder is removed whole, with its recurrence. It cannot be undone, the account syncs the removal to every device, and nothing can read the reminder afterwards. |

The arguments that are not EventKit's own are the paging ones (`limit`, `offset`, `character_offset`, `max_characters`), `confirm`, `expected_name` and one declared exception: `query` in `reminders_search_reminders`. EventKit has no text search, so after the predicate has narrowed, the server keeps the reminders whose title, notes, location or url contain the text, ignoring case and diacritics; paging and totals count the matches.

Each tool is its own permission switch in Claude, so reading, writing and deleting are chosen separately. Deleting a reminder or a calendar requires `confirm=true` and `expected_name`, the title it has now; moving a reminder to another calendar with `reminders_update_reminder` requires `expected_name` too. A title that differs changes nothing and is answered with both titles. A reminder is completed or reopened by `reminders_update_reminder` with `isCompleted`. Every result shows the title of each calendar, source and reminder beside its identifier.

## What it can reach

Reminders data through EventKit and nothing else. The first tool that reads reminders makes macOS ask whether `apple-reminders-mcp` may access your reminders; approve **full access**, kept under System Settings → Privacy & Security → Reminders. EventKit describes write-only access for events only, so this server never asks for it. `reminders_status` reports the permission without asking.

The server runs inside the App Sandbox with the entitlements in `Resources/entitlements.plist`: the Calendars entitlement, which is the one EventKit's reminders need, and the folder of its log. It opens none of your files and cannot use the network.

The binary is its own privacy subject, because Claude Desktop starts MCP servers so that they cannot borrow the permissions of the app; the embedded `Resources/Info.plist` carries the usage description macOS shows.

## Log

Every call is logged, reads included, to `~/Library/Logs/codes.eneko.mcp/apple-reminders-mcp-<date>.jsonl`, one JSON object a line, readable by your account only and kept for 90 days. A line holds the time, the tool, its effect, the kind of object, the name and identifier of each object touched (a name is cut to 60 characters), how many there were, the outcome, the kind of error and the duration. A call that deletes is written once before it acts and once after. It never holds the text of a reminder, a search text or any other argument.

## Install and build

Requirements: macOS 27.0 or later, Swift 6.0 or later (Xcode 27 ships it) and a code signing identity.

Run `./scripts/pack.sh` from the repository folder. It builds the release binary for Apple silicon, takes the icon from the Reminders.app installed on this Mac (the icon is never committed), signs the binary with the entitlements, checks the sandbox and the tools, and writes `dist/apple-reminders-mcp.mcpb`. Set `MCPB_SIGN_IDENTITY` to the name or hash of your Developer ID Application certificate; unset, it signs ad hoc and macOS asks for permission again after every rebuild. Then open `dist/apple-reminders-mcp.mcpb` with Claude Desktop.

```bash
swift build --build-tests
swift test
```

The tests run against an in-memory fake of the reminder store, need no permission and never touch real reminders.

## Known limits

- **Not run against live reminders.** The tests use a fake, and the packed binary was only asked for its tool list and for refusals that happen before any reminder is read. Everything that talks to EventKit itself is written from Apple's documentation and has not run against a real store here: creating, changing and deleting calendars and reminders, the three predicates, location alarms and recurrence rules.
- **A recurring reminder is found only as its first incomplete occurrence.** EventKit documents that only that one of a set can be fetched. Completing it makes the next one in the set available.
- **A recurring reminder needs a due date.** EventKit refuses to save one without; the server says so before saving.
- **Some sources refuse locations, proximity alarms or calendar changes** (`reminderLocationsNotSupported`, `alarmProximityNotSupported`, `sourceDoesNotAllowCalendarAddDelete`). EventKit's error is reported.
- **A calendar's source is fixed when it is created.**
- **What `EKAlarm.relativeOffset` is relative to on a reminder is not documented.** The header defines it against an event's start; use `absoluteDate` when the moment matters.
- **What setting `completionDate` alone does to `isCompleted` is not documented:** the header contradicts itself. Pass `isCompleted` to complete or reopen a reminder.
- **Whether an empty `calendars` array means every calendar is not documented.** The server passes `nil` for that and refuses an empty `calendarIdentifiers`.
- **Email alarms are not offered on reminders.** EventKit defines `reminderAlarmContainsEmailOrUrl` without saying when it applies, so `emailAddress` is left out of reminder alarms; a procedure alarm cannot be created at all.
- **A calendar that also holds events** is kept by `reminders_delete_calendar` when the server has no access to Calendar; only its reminders are removed, and the result says so.
- **`reminders_refresh_sources` starts a synchronisation** that finishes after the call returns.
- **Identifiers are not durable.** Resynchronising an account can change a `calendarItemIdentifier`; search again rather than reuse one. `calendarItemExternalIdentifier` is the server's own and more stable.
- **`reminders_delete_reminder` cuts a record longer than 38,000 characters**, and says so first. The rest is gone with the reminder.
- **Not exposed, because EventKit has no symbol for them:** attachments, sections, subtasks, tags, flags, list groups and list icons. Calendar events belong to `apple-calendar-mcp`.

## Licence

MIT.
