# CLAUDE.md

## Data rule

No agent working on this repository modifies, completes or deletes a reminder or a list the owner made, or reads the owner's reminders, unless the owner chooses it.

Tests run against `FakeReminderStore`, with invented data. Debugging against live data is the owner's call: ask once, as an explicit choice, naming the tools, the data and what would be left behind, and take the gentlest route (read, then your own reminder or list named `TESTING: ...`, removed in the same session).

## EventKit is the surface

EventKit is the whole of it: `EKEventStore` (authorisation, sources, calendars, `fetchReminders`, save, remove, refresh), `EKSource`, `EKCalendar`, `EKReminder`, `EKStructuredLocation`, `EKAlarm`, `EKRecurrenceRule`, `EKRecurrenceEnd`, `EKRecurrenceDayOfWeek` and `EKParticipant` (read only). Dates go through `NSDateComponents` of the Gregorian calendar, locations through Core Location `CLLocation` as plain coordinates, colours through Core Graphics `CGColor`. Every capability EventKit offers for reminders and their calendars is a tool, named and typed as EventKit names and types it. No route outside EventKit.

Left out, and why: events are another entity, permission and server; attachments, sections, subtasks, tags, flags, list groups and list icons have no symbol in the headers; email and procedure alarms on a reminder, because EventKit gives `reminderAlarmContainsEmailOrUrl` no description and refuses to create a procedure alarm; `EKEventStoreChangedNotification` has nowhere to be delivered.

The one declared exception to using EventKit alone is `query` in `reminders_search_reminders`, approved by the owner because EventKit has no text search: the predicate runs first, then `ReminderSummary.searchableText` (title, notes, location, url) is matched ignoring case and diacritics, and paging counts the matches.

## Architecture

Sizes are constants in `Configuration`; schemas, descriptions, instructions and `reminders_status` quote them by interpolation. `BoundsTests` holds every bound, notice and length; a new listing takes `limit` and `offset` through `Arguments.page` and gets an entry in its `listings`.

`SystemReminderStore` is an actor on a serial queue that creates its `EKEventStore` once and uses it for every call, as the EventKit header recommends; the `fetchReminders` callback only hands back the reminders, and every read of an `EKReminder` happens on that queue. A failed write resets the store.

Date components are Gregorian and validated: `Arguments.dateComponents` refuses a day or a time that does not exist (`DateParsing.exists`) before `NSDateComponents` is built, because EventKit raises an Objective-C exception for a non-Gregorian calendar and a nonexistent date is silently moved.

A reminder's object name in results and in the log is its title, and `expected_name` is that title. Arguments are checked before access is asked for: unknown arguments, required ones, `confirm` and `dependentRequired` in `requireDeclared`, so a refused call never raises the consent dialog.

`Arguments` (alarms, recurrence rules, colours), `EventKitNames`, `DateParsing` and the alarm, recurrence and structured-location code of `SystemReminderStore` are copies of `apple-calendar-mcp`'s; a fix in one belongs in the other.

## Changes

Three files carry the version and must agree: `extension/manifest.json`, `RemindersMCPServer.version` and `CFBundleShortVersionString` in `Resources/Info.plist`; `ManifestTests` checks them. The README's tool table and the manifest's tool list quote the first paragraph of each tool's description, and `ManifestTests` checks both.
