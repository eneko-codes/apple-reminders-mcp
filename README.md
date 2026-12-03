<p align="center">
  <img src="extension/icon.png" width="128" height="128" alt="apple-reminders-mcp icon">
</p>

# apple-reminders-mcp

A local MCP server, written in Swift, exposing the macOS **Reminders** app to Claude
through `EventKit`. It ships as a Claude extension.

No network, no credentials, no cloud API. iCloud is only the sync engine that fills the
local reminder store; this server reads and writes that local store, and the gate is
macOS **privacy consent** rather than authentication.

Calendar events are a separate EventKit entity with a separate permission, and are not
exposed here.

Not affiliated with or endorsed by Apple Inc.

## Tools

| Tool | What it does |
|---|---|
| `reminders_status` | Checks whether this server has permission to reach Reminders. It reads no reminders. |
| `reminders_list_lists` | Lists the reminder lists of every account. |
| `reminders_search` | Finds reminders by text, list, completion state and due date. Only open reminders are searched unless 'status' is "completed" or "any". 'from_date' and 'to_date' bound the due date, both included at the precision written. |
| `reminders_get` | Reads one reminder by its id. Reminder ids are not sync-proof. |
| `reminders_create` | Adds one reminder to a list, with no recurrence. Only 'list' and 'title' are required. A 'due' written as a day (2026-08-12) means that day with no particular time; a 'due' with a time also sets an alarm at that time, since EventKit creates none on its own. |
| `reminders_update` | Changes fields of one open reminder. A field left out stays as it is; an empty string clears it, 'due' included. It does not change whether the reminder is done. |
| `reminders_complete` | Marks one reminder done, or open again with completed=false, which makes it editable again. It is the only change a completed reminder accepts. A repeating reminder is moved to its next due date instead of being closed. |
| `reminders_delete` | Permanently deletes one reminder. It cannot be undone. |

## Install

### Requirements

- macOS 15 or later
- Swift 6.0 or later (Xcode 26 ships it)
- A code signing identity. Ad-hoc works, but every rebuild then asks for permission
  again — see Signing.

### Build and install

Releases on GitHub carry the source only, with no package, so you build the package yourself. With Xcode or its command line tools installed, run `./scripts/pack.sh` from the repository folder. It builds the release binary for Apple silicon, signs it and writes `dist/apple-reminders-mcp.mcpb`. Then open `dist/apple-reminders-mcp.mcpb` with Claude Desktop: double-click it, or choose Settings › Extensions › Advanced settings › Install Extension.

### Signing

The Swift build leaves a signature made by the linker. macOS treats a binary signed that way as signed by nobody and never shows it a permission dialog, so the packaging script always signs the binary again.

Unless told otherwise, it signs ad hoc: a signature with no certificate behind it. That is enough for macOS to run the server and to ask for the permissions it needs. But an ad-hoc signature carries no designated requirement, so macOS ties each permission to the hash of that one binary and asks again after every rebuild.

To keep permissions across rebuilds, sign with a certificate of your own: set `MCPB_SIGN_IDENTITY` to its name or its hash before running the script. Moving from ad hoc to a certificate, or from one certificate to another, costs one fresh round of permission dialogs.

### Set up

#### Grant the permission

The first call to any tool other than `reminders_status` triggers the macOS consent
dialog. The grant appears under:

```
System Settings → Privacy & Security → Reminders
```

`requestFullAccessToReminders` is the only access this server ever requests. EventKit can
still report a write-only grant, and `reminders_status` says so plainly rather than
failing later.

The binary is **its own privacy subject**: Claude Desktop launches MCP servers through
`Contents/Helpers/disclaimer`, which calls `responsibility_spawnattrs_setdisclaim`, so the
child cannot inherit the host app's permissions — and Claude.app declares no Reminders
usage description anyway. Hence the `Info.plist` embedded at link time.

If no dialog ever appears:

```bash
otool -P extension/server/apple-reminders-mcp | grep NSRemindersFullAccessUsageDescription
```

## Known limits

### Sections inside a list cannot be touched at all

Not by this server, and not by any app other than Reminders.app. **Sections are not an
EventKit concept**, so there is nothing to expose — this is a missing API, not a decision
taken here. Checked four ways against the macOS 26.5 SDK and system:

| Surface | Result |
|---|---|
| `EventKit.framework` headers | No `section` anywhere. `EKCalendar`, `EKReminder` and `EKCalendarItem` carry no section property, and no `EKReminderSection` type exists. |
| Reminders.app scripting dictionary (`sdef`) | Three classes only — `account`, `list`, `reminder`. No `section`. |
| Reminders' App Intents metadata | No section-related intent, so Shortcuts cannot reach one either. |
| Reminders.app binary | Sections appear as `Reminders`-module Swift symbols (`sectionIDByReminderID`, `TTRMEditSections…`) — **inside the app itself**, above the EventKit layer, not in any framework a second process can link. |

The remaining routes are all ones this repo will not take: private `ReminderKit` symbols,
UI scripting through the accessibility API, or reading the reminder store's SQLite file
directly. Each is unauditable and breaks without warning.

### The rest

- **List *groups* are not exposed either.** Reminders.app can nest lists inside a group;
  EventKit's calendar list is flat and has no parent. (The AppleScript dictionary does
  model it, as a `list` whose `container` is another `list` — but that is Reminders.app's
  own surface, not EventKit's.)
- **Lists cannot be created, renamed, recoloured or deleted here.** That is done in
  Reminders.app; this server lists them and files reminders into them.
- **List icons are not exposed.** Reminders.app stores an emblem alongside the colour;
  EventKit offers colour only.
- **No repeating reminders can be created.** That is an EventKit limitation, not a choice.
  Existing ones are read, and completing one rolls it forward.
- **Completed reminders cannot be edited or deleted**, by design. Reopen first, or use
  Reminders.app.
- **Subtasks are not exposed.** EventKit has no public API for the parent/child
  relationship Reminders.app shows.
- **Location-based alarms are not exposed.** Only time offsets from the due date.
- **Identifiers are not durable.** Resynchronising an account regenerates them.

## Development

```bash
swift build
swift test
```

The tests run entirely against an in-memory fake at a fixed instant. They need
no permissions and never touch real reminders — see `CLAUDE.md`, whose first section is
the rule that makes that non-negotiable.

Manual verification against a live reminder store is the owner's job.

## Licence

MIT.
