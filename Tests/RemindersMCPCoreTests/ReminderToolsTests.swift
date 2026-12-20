import Foundation
import Synchronization
import Testing

@testable import RemindersMCPCore

@Suite("Reminder tools")
struct ReminderToolsTests {
    private static func titles(_ result: ToolResult) -> [String] {
        (result.json["reminders"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
    }

    @Suite("Access")
    struct Access {
        @Test("reminders_status reports without asking macOS and without reading")
        func statusOnlyReports() async {
            let store = FakeReminderStore(status: .notDetermined)
            let result = await call(ToolCatalog.statusName, store: store)
            #expect(!result.isError)
            #expect(result.json["authorizationStatus"] as? String == "notDetermined")
            #expect(store.accessRequests == 0)
            #expect(result.notices.contains("macOS has not asked yet"))
        }

        @Test("A tool that reads asks macOS once when it has not asked yet")
        func readAsks() async {
            let store = FakeReminderStore(status: .notDetermined)
            let result = await call(ToolCatalog.listCalendarsName, store: store)
            #expect(!result.isError)
            #expect(store.accessRequests == 1)
        }

        @Test("Denied, restricted and write-only access are refused with what to do", arguments: [
            ReminderAuthorization.denied, .restricted, .writeOnly,
        ])
        func refused(_ status: ReminderAuthorization) async {
            let store = FakeReminderStore(status: status)
            let result = await call(ToolCatalog.searchName, ["predicate": "predicateForReminders"], store: store)
            #expect(result.isError)
            #expect(result.text.contains("Reminders"))
            #expect(store.searches.isEmpty)
        }

        @Test("A failed consent request is reported, not retried")
        func consentFails() async {
            struct Declined: Error {}
            let store = FakeReminderStore(status: .notDetermined)
            store.requestAccessError = Declined()
            let result = await call(ToolCatalog.listCalendarsName, store: store)
            #expect(result.isError)
            #expect(store.accessRequests == 1)
        }

        @Test("An unknown tool or argument is refused before access is asked for")
        func strayNames() async {
            let store = FakeReminderStore(status: .notDetermined)
            let tool = await call("reminders_complete", store: store)
            #expect(tool.isError)
            #expect(tool.text.contains("is not a tool of this server"))
            let argument = await call(ToolCatalog.listCalendarsName, ["list": "Work"], store: store)
            #expect(argument.isError)
            #expect(argument.text.contains("'list' is not an argument of reminders_list_calendars"))
            #expect(store.accessRequests == 0)
        }
    }

    @Suite("Sources and calendars")
    struct Calendars {
        @Test("Sources are listed, delegated ones marked, and refreshing is passed on")
        func sources() async {
            let store = FakeReminderStore()
            let result = await call(ToolCatalog.listSourcesName, store: store)
            let rows = result.json["sources"] as? [[String: Any]] ?? []
            #expect(rows.compactMap { $0["title"] as? String } == ["iCloud", "Shared"])
            #expect(rows.first?["isDelegate"] as? Bool == false)
            let refresh = await call(ToolCatalog.refreshSourcesName, store: store)
            #expect(!refresh.isError)
            #expect(refresh.objects.map(\.name) == ["iCloud", "Shared"])
            #expect(store.refreshes == 1)
        }

        @Test("Calendars come with the default calendar for new reminders and every property")
        func calendars() async {
            let result = await call(ToolCatalog.listCalendarsName)
            #expect(result.json["defaultCalendarForNewReminders"] as? String == "cal-personal")
            let rows = result.json["calendars"] as? [[String: Any]] ?? []
            #expect(rows.compactMap { $0["title"] as? String } == ["Family", "Personal", "Work"])
            let family = rows[0]
            for key in [
                "calendarIdentifier", "title", "type", "color", "allowsContentModifications", "isSubscribed",
                "isImmutable", "allowedEntityTypes", "supportedEventAvailabilities", "source",
            ] {
                #expect(family[key] != nil, "\(key)")
            }
            #expect(family["allowsContentModifications"] as? Bool == false)
        }

        @Test("A calendar is created in a source, with a color, and the store answers with it")
        func create() async {
            let store = FakeReminderStore()
            let result = await call(
                ToolCatalog.createCalendarName,
                ["title": "Errands", "sourceIdentifier": "src-icloud", "color": ["red": 1, "green": 0.5, "blue": 0]],
                store: store)
            #expect(!result.isError)
            #expect(result.json["title"] as? String == "Errands")
            #expect((result.json["color"] as? [String: Double])?["alpha"] == 1)
            #expect(store.calendarList.calendars.count == 4)
        }

        @Test("A calendar in an unknown source, or with a color outside 0–1, is refused")
        func createRefused() async {
            let unknown = await call(ToolCatalog.createCalendarName, ["title": "X", "sourceIdentifier": "nope"])
            #expect(unknown.text.contains("No source has sourceIdentifier 'nope'"))
            let color = await call(
                ToolCatalog.createCalendarName,
                ["title": "X", "sourceIdentifier": "src-icloud", "color": ["red": 2, "green": 0, "blue": 0]])
            #expect(color.isError)
            #expect(color.text.contains("outside 0–1"))
        }

        @Test("A calendar is renamed and recoloured, and an update with nothing to change is refused")
        func update() async {
            let store = FakeReminderStore()
            let result = await call(
                ToolCatalog.updateCalendarName, ["calendarIdentifier": "cal-work", "title": "Office"], store: store)
            #expect(result.json["changedFields"] as? [String] == ["title"])
            #expect((result.json["calendar"] as? [String: Any])?["title"] as? String == "Office")
            let nothing = await call(ToolCatalog.updateCalendarName, ["calendarIdentifier": "cal-work"], store: store)
            #expect(nothing.text.contains("No property to change"))
            let missing = await call(
                ToolCatalog.updateCalendarName, ["calendarIdentifier": "nope", "title": "X"], store: store)
            #expect(missing.text.contains("No reminder calendar has calendarIdentifier 'nope'"))
        }

        @Test("Deleting a calendar needs confirm=true and returns what was removed")
        func delete() async {
            let store = FakeReminderStore()
            let refused = await call(
                ToolCatalog.deleteCalendarName,
                ["calendarIdentifier": "cal-work", "expected_name": "Work", "confirm": false], store: store)
            #expect(refused.isError)
            #expect(refused.text.contains("requires confirm=true"))
            #expect(store.removedCalendars.isEmpty)

            let removed = await call(
                ToolCatalog.deleteCalendarName,
                ["calendarIdentifier": "cal-work", "expected_name": " WORK ", "confirm": true], store: store)
            #expect(!removed.isError)
            #expect((removed.json["removed"] as? [String: Any])?["title"] as? String == "Work")
            #expect(store.removedCalendars == ["cal-work"])
            #expect(removed.notices.isEmpty)
            #expect(removed.objects == [TouchedObject(name: "Work", identifier: "cal-work")])
        }

        @Test("A calendar is not deleted when its title is not the one expected, and both titles are named")
        func deleteNameMismatch() async {
            let store = FakeReminderStore()
            let result = await call(
                ToolCatalog.deleteCalendarName,
                ["calendarIdentifier": "cal-work", "expected_name": "Personal", "confirm": true], store: store)
            #expect(result.isError)
            #expect(result.text.contains("'Work'") && result.text.contains("'Personal'"))
            #expect(result.failure == "ToolError.nameMismatch")
            #expect(result.objects == [TouchedObject(name: "Work", identifier: "cal-work")])
            #expect(store.removedCalendars.isEmpty)
        }

        @Test("A calendar that also holds events says only its reminders went")
        func deleteMixedCalendar() async {
            let mixed = Fixtures.calendar("cal-mixed", "Mixed", entities: ["event", "reminder"])
            let store = FakeReminderStore(calendars: [mixed], reminders: [])
            let result = await call(
                ToolCatalog.deleteCalendarName,
                ["calendarIdentifier": "cal-mixed", "expected_name": "Mixed", "confirm": true], store: store)
            #expect(result.notices.contains("Only its reminders were removed"))
        }

        @Test("The notice about a kept calendar follows what EventKit holds afterwards, not the calendar's entity types")
        func deleteMixedCalendarThatWentAway() async {
            let mixed = Fixtures.calendar("cal-mixed", "Mixed", entities: ["event", "reminder"])
            let store = FakeReminderStore(calendars: [mixed], reminders: [])
            store.keepsMixedCalendars = false
            let result = await call(
                ToolCatalog.deleteCalendarName,
                ["calendarIdentifier": "cal-mixed", "expected_name": "Mixed", "confirm": true], store: store)
            #expect(!result.isError)
            #expect(result.notices.isEmpty)
        }
    }

    @Suite("Searching")
    struct Searching {
        @Test("predicateForReminders finds every reminder, completed ones too, ordered by title")
        func everyReminder() async {
            let result = await call(ToolCatalog.searchName, ["predicate": "predicateForReminders", "limit": 50])
            #expect(
                ReminderToolsTests.titles(result) == [
                    "Buy milk", "Call the plumber", "Gym", "Pay rent", "Send the report", "Water the plants",
                ])
        }

        @Test("predicateForIncompleteReminders leaves out completed ones and bounds the due date")
        func incomplete() async {
            let store = FakeReminderStore()
            let all = await call(ToolCatalog.searchName, ["predicate": "predicateForIncompleteReminders", "limit": 50], store: store)
            #expect(!ReminderToolsTests.titles(all).contains("Pay rent"))
            let ranged = await call(
                ToolCatalog.searchName,
                ["predicate": "predicateForIncompleteReminders", "starting": "2026-08-10", "ending": "2026-08-11T23:59"],
                store: store)
            #expect(ReminderToolsTests.titles(ranged) == ["Gym", "Water the plants"])
            guard case .incomplete(let starting, let ending)? = store.searches.last?.predicate else {
                Issue.record("the incomplete predicate was not used")
                return
            }
            #expect(starting == Fixtures.date(2026, 8, 10))
            #expect(ending == Fixtures.date(2026, 8, 11, 23, 59))
        }

        @Test("predicateForCompletedReminders bounds the completion date, not the due date")
        func completed() async {
            let store = FakeReminderStore()
            let inside = await call(
                ToolCatalog.searchName,
                ["predicate": "predicateForCompletedReminders", "starting": "2026-08-01", "ending": "2026-08-02"], store: store)
            #expect(ReminderToolsTests.titles(inside) == ["Pay rent"])
            let outside = await call(
                ToolCatalog.searchName,
                ["predicate": "predicateForCompletedReminders", "starting": "2026-08-05"], store: store)
            #expect(ReminderToolsTests.titles(outside).isEmpty)
        }

        @Test("calendarIdentifiers narrow the search, and an unknown one is refused")
        func calendars() async {
            let work = await call(
                ToolCatalog.searchName, ["predicate": "predicateForReminders", "calendarIdentifiers": ["cal-work"]])
            #expect(ReminderToolsTests.titles(work) == ["Call the plumber", "Send the report"])
            let unknown = await call(
                ToolCatalog.searchName, ["predicate": "predicateForReminders", "calendarIdentifiers": ["nope"]])
            #expect(unknown.text.contains("No reminder calendar has calendarIdentifier 'nope'"))
            let empty = await call(
                ToolCatalog.searchName, ["predicate": "predicateForReminders", "calendarIdentifiers": []])
            #expect(empty.isError)
        }

        @Test("The predicate is required and must be one of the three; a range needs a predicate that has one")
        func predicateRules() async {
            let missing = await call(ToolCatalog.searchName)
            #expect(missing.text.contains("Missing required argument 'predicate'"))
            let wrong = await call(ToolCatalog.searchName, ["predicate": "open"])
            #expect(wrong.text.contains("predicateForCompletedReminders"))
            let unbounded = await call(
                ToolCatalog.searchName, ["predicate": "predicateForReminders", "starting": "2026-08-01"])
            #expect(unbounded.isError)
            #expect(unbounded.text.contains("no date range"))
            let backwards = await call(
                ToolCatalog.searchName,
                ["predicate": "predicateForIncompleteReminders", "starting": "2026-09-01", "ending": "2026-08-01"])
            #expect(backwards.text.contains("'ending' is before 'starting'"))
        }

        @Test("A row has the properties EventKit gives without a read of the record")
        func row() async {
            let result = await call(ToolCatalog.searchName, ["predicate": "predicateForReminders", "limit": 50])
            let report = (result.json["reminders"] as? [[String: Any]] ?? []).first { $0["title"] as? String == "Send the report" }
            #expect(report?["priority"] as? Int == 1)
            let due = report?["dueDateComponents"] as? [String: Any]
            #expect(due?["year"] as? Int == 2026)
            #expect(due?["hour"] as? Int == 9)
            #expect((report?["calendar"] as? [String: Any])?["calendarIdentifier"] as? String == "cal-work")
            #expect(report?["isCompleted"] as? Bool == false)
        }
    }

    @Suite("Reading")
    struct Reading {
        @Test("A reminder is read by calendarItemIdentifier, with every property")
        func byIdentifier() async {
            let result = await call(ToolCatalog.getName, ["calendarItemIdentifier": "rem-water"])
            #expect(!result.isError)
            for key in [
                "calendarItemIdentifier", "calendarItemExternalIdentifier", "title", "calendar", "location", "notes",
                "url", "timeZone", "creationDate", "lastModifiedDate", "startDateComponents", "dueDateComponents",
                "priority", "isCompleted", "completionDate", "hasAttendees", "attendees", "alarms", "recurrenceRules",
            ] {
                #expect(result.json[key] != nil, "\(key)")
            }
            #expect(result.json["notes"] as? String == "Ferns first.")
        }

        @Test("A reminder is read by calendarItemExternalIdentifier, and several that share one are told apart")
        func byExternalIdentifier() async {
            let found = await call(ToolCatalog.getName, ["calendarItemExternalIdentifier": "ext-rem-gym"])
            #expect(found.json["title"] as? String == "Gym")
            let twins = [
                Fixtures.reminder(id: "a", title: "A", externalIdentifier: "same"),
                Fixtures.reminder(id: "b", title: "B", calendar: Fixtures.work, externalIdentifier: "same"),
            ]
            let ambiguous = await call(
                ToolCatalog.getName, ["calendarItemExternalIdentifier": "same"], store: FakeReminderStore(reminders: twins))
            #expect(ambiguous.isError)
            #expect(ambiguous.text.contains("2 reminders share it"))
        }

        @Test("Exactly one identifier is needed, and a missing reminder is reported")
        func identifierRules() async {
            let none = await call(ToolCatalog.getName)
            #expect(none.text.contains("pass exactly one of"))
            let both = await call(
                ToolCatalog.getName, ["calendarItemIdentifier": "rem-gym", "calendarItemExternalIdentifier": "ext-rem-gym"])
            #expect(both.text.contains("pass exactly one of"))
            let missing = await call(ToolCatalog.getName, ["calendarItemIdentifier": "nope"])
            #expect(missing.text.contains("No reminder has calendarItemIdentifier 'nope'"))
            let missingExternal = await call(ToolCatalog.getName, ["calendarItemExternalIdentifier": "nope"])
            #expect(missingExternal.text.contains("No reminder has calendarItemExternalIdentifier 'nope'"))
        }

        @Test("Alarms and recurrence rules come back with EventKit's names")
        func alarmsAndRules() async {
            let rule = RecurrenceRule(
                frequency: "monthly", interval: 2, daysOfTheWeek: [RecurrenceDayOfWeek(dayOfTheWeek: "friday", weekNumber: -1)],
                recurrenceEnd: .occurrenceCount(6))
            let alarm = Alarm(
                relativeOffset: nil, type: "display", proximity: "enter",
                structuredLocation: StructuredLocation(title: "Gym", latitude: 43.3, longitude: -1.98, radius: 100))
            let reminder = Fixtures.reminder(
                id: "rem-x", title: "X", due: Fixtures.components(2026, 8, 20), alarms: [alarm], recurrenceRules: [rule])
            let result = await call(
                ToolCatalog.getName, ["calendarItemIdentifier": "rem-x"], store: FakeReminderStore(reminders: [reminder]))
            let alarms = result.json["alarms"] as? [[String: Any]] ?? []
            #expect(alarms.first?["proximity"] as? String == "enter")
            #expect((alarms.first?["structuredLocation"] as? [String: Any])?["radius"] as? Double == 100)
            let rules = result.json["recurrenceRules"] as? [[String: Any]] ?? []
            #expect(rules.first?["frequency"] as? String == "monthly")
            #expect((rules.first?["recurrenceEnd"] as? [String: Any])?["occurrenceCount"] as? Int == 6)
        }
    }

    @Suite("Creating")
    struct Creating {
        @Test("A reminder is saved in the default calendar with every property given")
        func everyProperty() async {
            let store = FakeReminderStore()
            let result = await call(
                ToolCatalog.createName,
                [
                    "title": "Book the dentist", "notes": "Ask about Friday.", "url": "https://example.com/dentist",
                    "location": "Clinic", "timeZone": "Europe/Paris", "priority": 5,
                    "startDateComponents": ["year": 2026, "month": 8, "day": 18, "hour": 8, "minute": 0],
                    "dueDateComponents": ["year": 2026, "month": 8, "day": 20, "hour": 9, "minute": 30, "timeZone": "Europe/Paris"],
                    "alarms": [["absoluteDate": "2026-08-20T08:30:00+02:00"], ["relativeOffset": -600]],
                    "recurrenceRules": [["frequency": "weekly", "daysOfTheWeek": [["dayOfTheWeek": "thursday"]]]],
                ], store: store)
            #expect(!result.isError, "\(result.text)")
            let changes = store.created.first
            #expect(changes?.calendarIdentifier == nil)
            #expect(changes?.title == .set("Book the dentist"))
            #expect(changes?.priority == .set(5))
            #expect(changes?.timeZone == .set("Europe/Paris"))
            #expect(
                changes?.dueDateComponents
                    == .set(GregorianDateComponents(year: 2026, month: 8, day: 20, hour: 9, minute: 30, second: nil, timeZone: "Europe/Paris")))
            guard case .set(let alarms)? = changes?.alarms else {
                Issue.record("no alarms")
                return
            }
            #expect(alarms.count == 2)
            #expect(alarms[0].absoluteDate == ISO8601DateFormatter().date(from: "2026-08-20T08:30:00+02:00"))
            #expect(alarms[1].relativeOffset == -600)
            #expect(result.json["calendarItemIdentifier"] as? String == "created-7")
        }

        @Test("A date with no hour is a whole-day reminder, with no implied alarm")
        func wholeDay() async {
            let store = FakeReminderStore()
            _ = await call(
                ToolCatalog.createName,
                ["title": "Pay tax", "dueDateComponents": ["year": 2026, "month": 9, "day": 1]], store: store)
            #expect(store.created.first?.dueDateComponents == .set(GregorianDateComponents(year: 2026, month: 9, day: 1)))
            #expect(store.created.first?.alarms == .unchanged)
        }

        @Test("A location alarm needs a proximity and a place with a coordinate")
        func locationAlarm() async {
            let store = FakeReminderStore()
            let place: Value = ["title": "Office", "geoLocation": ["latitude": 43.32, "longitude": -1.98], "radius": 150]
            let ok = await call(
                ToolCatalog.createName,
                ["title": "Badge in", "alarms": [["proximity": "enter", "structuredLocation": place]]], store: store)
            #expect(!ok.isError, "\(ok.text)")
            guard case .set(let alarms)? = store.created.first?.alarms else {
                Issue.record("no alarms")
                return
            }
            #expect(alarms.first?.proximity == "enter")
            #expect(alarms.first?.structuredLocation?.latitude == 43.32)
            #expect(alarms.first?.structuredLocation?.radius == 150)

            let withoutPlace = await call(ToolCatalog.createName, ["title": "X", "alarms": [["proximity": "leave"]]])
            #expect(withoutPlace.text.contains("needs a structuredLocation with a geoLocation"))
            let nothing = await call(ToolCatalog.createName, ["title": "X", "alarms": [[:]]])
            #expect(nothing.text.contains("pass relativeOffset or absoluteDate"))
            let after = await call(ToolCatalog.createName, ["title": "X", "alarms": [["relativeOffset": 60]]])
            #expect(after.text.contains("is after the start"))
        }

        @Test("A recurring reminder needs a due date, and its rule is checked before EventKit sees it")
        func recurrence() async {
            let store = FakeReminderStore()
            let undated = await call(
                ToolCatalog.createName, ["title": "X", "recurrenceRules": [["frequency": "daily"]]], store: store)
            #expect(undated.text.contains("a recurring reminder needs a due date"))
            #expect(store.created.isEmpty)
            let invalid = await call(
                ToolCatalog.createName,
                [
                    "title": "X", "dueDateComponents": ["year": 2026, "month": 8, "day": 20],
                    "recurrenceRules": [["frequency": "daily", "daysOfTheMonth": [1]]],
                ], store: store)
            #expect(invalid.text.contains("applies only to monthly"))
            let ok = await call(
                ToolCatalog.createName,
                [
                    "title": "X", "dueDateComponents": ["year": 2026, "month": 8, "day": 20],
                    "recurrenceRules": [["frequency": "monthly", "interval": 3, "daysOfTheMonth": [-1], "recurrenceEnd": ["occurrenceCount": 4]]],
                ], store: store)
            #expect(!ok.isError, "\(ok.text)")
            #expect(ok.json["hasRecurrenceRules"] as? Bool == true)
        }

        @Test("Date components that do not exist, or are not Gregorian-complete, are refused, never moved")
        func dateComponents() async {
            let cases: [(Value, String)] = [
                (["year": 2026, "month": 2, "day": 30], "does not exist"),
                (["year": 2026, "month": 3, "day": 8, "hour": 2, "minute": 30, "timeZone": "America/New_York"], "does not exist"),
                (["year": 2026, "month": 13, "day": 1], "from 1 to 12"),
                (["year": 2026, "month": 8], "year, month and day are all needed"),
                (["year": 2026, "month": 8, "day": 1, "hour": 9], "needs hour and minute"),
                (["year": 2026, "month": 8, "day": 1, "timeZone": "Mars/Base"], "not a time zone identifier"),
                (["year": 2026, "month": 8, "day": 1, "era": 1], "is not one of its keys"),
            ]
            for (components, expected) in cases {
                let result = await call(ToolCatalog.createName, ["title": "X", "dueDateComponents": components])
                #expect(result.isError, "\(components)")
                #expect(result.text.contains(expected), "\(components): \(result.text)")
            }
        }

        @Test("A title is required, a priority is 0 to 9, and a URL must be one")
        func argumentRules() async {
            #expect(await call(ToolCatalog.createName).text.contains("Missing required argument 'title'"))
            #expect(await call(ToolCatalog.createName, ["title": "  "]).text.contains("it cannot be emptied"))
            let priority = await call(ToolCatalog.createName, ["title": "X", "priority": 10])
            #expect(priority.text.contains("from 0 to 9"))
            let high = await call(ToolCatalog.createName, ["title": "X", "priority": 9])
            #expect(!high.isError)
            let url = await call(ToolCatalog.createName, ["title": "X", "url": "not a url"])
            #expect(url.text.contains("is not a URL"))
            let zone = await call(ToolCatalog.createName, ["title": "X", "timeZone": "Mars/Base"])
            #expect(zone.text.contains("not a time zone identifier"))
        }

        @Test("A calendar that does not exist or is read-only is refused with its title")
        func calendarRules() async {
            let store = FakeReminderStore()
            let missing = await call(ToolCatalog.createName, ["title": "X", "calendarIdentifier": "nope"], store: store)
            #expect(missing.text.contains("No reminder calendar has calendarIdentifier 'nope'"))
            let readOnly = await call(ToolCatalog.createName, ["title": "X", "calendarIdentifier": "cal-family"], store: store)
            #expect(readOnly.text.contains("Calendar 'Family' has allowsContentModifications false"))
            #expect(store.created.isEmpty)
            let noDefault = await call(ToolCatalog.createName, ["title": "X"], store: FakeReminderStore(defaultCalendar: nil))
            #expect(noDefault.text.contains("no defaultCalendarForNewReminders"))
        }
    }

    @Suite("Changing")
    struct Changing {
        @Test("A reminder is completed through update, and a completed one can still be changed and reopened")
        func completion() async {
            let store = FakeReminderStore()
            let done = await call(
                ToolCatalog.updateName, ["calendarItemIdentifier": "rem-water", "isCompleted": true], store: store)
            #expect(!done.isError)
            #expect(done.json["isCompleted"] as? Bool == true)
            #expect(done.json["changedFields"] as? [String] == ["isCompleted"])
            #expect(done.json["completionDate"] is String)

            let retitled = await call(
                ToolCatalog.updateName, ["calendarItemIdentifier": "rem-done", "title": "Pay rent in August"], store: store)
            #expect(!retitled.isError)
            #expect(retitled.json["title"] as? String == "Pay rent in August")

            let reopened = await call(
                ToolCatalog.updateName, ["calendarItemIdentifier": "rem-done", "isCompleted": false], store: store)
            #expect(reopened.json["isCompleted"] as? Bool == false)
            #expect(reopened.json["completionDate"] is NSNull)
        }

        @Test("completionDate is passed on as given")
        func completionDate() async {
            let store = FakeReminderStore()
            _ = await call(
                ToolCatalog.updateName,
                ["calendarItemIdentifier": "rem-done", "completionDate": "2026-08-02T09:00"], store: store)
            #expect(store.updated.first?.changes.completionDate == .set(Fixtures.date(2026, 8, 2, 9, 0)))
        }

        @Test("calendarIdentifier is refused and names the tool that moves a reminder")
        func moveIsAnotherTool() async {
            let store = FakeReminderStore()
            let result = await call(
                ToolCatalog.updateName,
                ["calendarItemIdentifier": "rem-water", "calendarIdentifier": "cal-work", "title": "X"], store: store)
            #expect(result.isError)
            #expect(result.text.contains(ToolCatalog.moveName))
            #expect(store.updated.isEmpty)
        }

        @Test("Moving a reminder needs its present title, and a title that differs changes nothing")
        func move() async {
            let store = FakeReminderStore()
            let move: [String: Value] = ["calendarItemIdentifier": "rem-water", "calendarIdentifier": "cal-work"]
            let unnamed = await call(ToolCatalog.moveName, move, store: store)
            #expect(unnamed.isError)
            #expect(unnamed.text.contains("expected_name"))
            let wrong = await call(
                ToolCatalog.moveName, move.merging(["expected_name": "Gym"]) { _, new in new }, store: store)
            #expect(wrong.failure == "ToolError.nameMismatch")
            #expect(wrong.text.contains("'Water the plants'") && wrong.text.contains("'Gym'"))
            #expect(wrong.objects == [TouchedObject(name: "Water the plants", identifier: "rem-water")])
            #expect(store.updated.isEmpty)
            let result = await call(
                ToolCatalog.moveName, move.merging(["expected_name": "water the plants"]) { _, new in new },
                store: store)
            #expect((result.json["calendar"] as? [String: Any])?["calendarIdentifier"] as? String == "cal-work")
            #expect(result.json["changedFields"] as? [String] == ["calendarIdentifier"])
            let readOnly = await call(
                ToolCatalog.moveName,
                ["calendarItemIdentifier": "rem-water", "calendarIdentifier": "cal-family", "expected_name": "Water the plants"],
                store: store)
            #expect(readOnly.text.contains("allowsContentModifications false"))
        }

        @Test("An empty string, null or {} clears what it names, and a property left out stays")
        func clearing() async {
            let store = FakeReminderStore()
            let result = await call(
                ToolCatalog.updateName,
                ["calendarItemIdentifier": "rem-water", "notes": "", "dueDateComponents": [:], "startDateComponents": nil],
                store: store)
            #expect(!result.isError, "\(result.text)")
            let changes = store.updated.first?.changes
            #expect(changes?.notes == .cleared)
            #expect(changes?.dueDateComponents == .cleared)
            #expect(changes?.startDateComponents == .cleared)
            #expect(changes?.title == .unchanged)
            #expect(result.json["dueDateComponents"] is NSNull)
            #expect(result.json["hasNotes"] as? Bool == false)
        }

        @Test("Removing the due date of a recurring reminder, or adding a rule to an undated one, is refused")
        func recurrenceNeedsDueDate() async {
            let store = FakeReminderStore()
            let cleared = await call(
                ToolCatalog.updateName, ["calendarItemIdentifier": "rem-gym", "dueDateComponents": [:]], store: store)
            #expect(cleared.text.contains("a recurring reminder needs a due date"))
            let added = await call(
                ToolCatalog.updateName,
                ["calendarItemIdentifier": "rem-undated", "recurrenceRules": [["frequency": "daily"]]], store: store)
            #expect(added.text.contains("a recurring reminder needs a due date"))
            let both = await call(
                ToolCatalog.updateName,
                [
                    "calendarItemIdentifier": "rem-undated", "recurrenceRules": [["frequency": "daily"]],
                    "dueDateComponents": ["year": 2026, "month": 8, "day": 20],
                ], store: store)
            #expect(!both.isError, "\(both.text)")
            let removed = await call(
                ToolCatalog.updateName, ["calendarItemIdentifier": "rem-gym", "recurrenceRules": []], store: store)
            #expect(removed.json["hasRecurrenceRules"] as? Bool == false)
        }

        @Test("An update needs a reminder that exists, in a calendar that accepts changes, and something to change")
        func updateRules() async {
            let store = FakeReminderStore()
            let missing = await call(ToolCatalog.updateName, ["calendarItemIdentifier": "nope", "title": "X"], store: store)
            #expect(missing.text.contains("No reminder has calendarItemIdentifier 'nope'"))
            let readOnly = await call(ToolCatalog.updateName, ["calendarItemIdentifier": "rem-shared", "title": "X"], store: store)
            #expect(readOnly.text.contains("Calendar 'Family' has allowsContentModifications false"))
            let nothing = await call(ToolCatalog.updateName, ["calendarItemIdentifier": "rem-water"], store: store)
            #expect(nothing.text.contains("No property to change"))
            let emptied = await call(ToolCatalog.updateName, ["calendarItemIdentifier": "rem-water", "title": ""], store: store)
            #expect(emptied.text.contains("it cannot be emptied"))
            #expect(store.updated.isEmpty)
        }
    }

    @Suite("Deleting")
    struct Deleting {
        @Test("Deleting needs confirm=true, and nothing is touched without it")
        func confirmation() async {
            let store = FakeReminderStore()
            let refused = await call(
                ToolCatalog.deleteName, ["calendarItemIdentifier": "rem-water", "expected_name": "Water the plants"],
                store: store)
            #expect(refused.isError)
            #expect(refused.text.contains("requires confirm=true"))
            #expect(store.deleted.isEmpty)
        }

        @Test("Deleting without expected_name, or with another title, changes nothing and names both titles")
        func nameIsRequired() async {
            let store = FakeReminderStore()
            let missing = await call(
                ToolCatalog.deleteName, ["calendarItemIdentifier": "rem-water", "confirm": true], store: store)
            #expect(missing.isError)
            #expect(missing.text.contains("expected_name"))
            let wrong = await call(
                ToolCatalog.deleteName,
                ["calendarItemIdentifier": "rem-water", "expected_name": "Gym", "confirm": true], store: store)
            #expect(wrong.isError)
            #expect(wrong.failure == "ToolError.nameMismatch")
            #expect(wrong.text.contains("'Water the plants'") && wrong.text.contains("'Gym'"))
            #expect(wrong.objects == [TouchedObject(name: "Water the plants", identifier: "rem-water")])
            #expect(store.deleted.isEmpty)
        }

        @Test("A reminder, completed or not, is removed and returned once")
        func removes() async {
            let store = FakeReminderStore()
            for (identifier, title) in [("rem-water", "Water the plants"), ("rem-done", "pay rent")] {
                let result = await call(
                    ToolCatalog.deleteName,
                    ["calendarItemIdentifier": .string(identifier), "expected_name": .string(title), "confirm": true],
                    store: store)
                #expect(!result.isError)
                #expect((result.json["removed"] as? [String: Any])?["calendarItemIdentifier"] as? String == identifier)
            }
            #expect(store.deleted == ["rem-water", "rem-done"])
        }

        @Test("A missing reminder, or one in a read-only calendar, is refused")
        func refusals() async {
            let store = FakeReminderStore()
            let missing = await call(
                ToolCatalog.deleteName, ["calendarItemIdentifier": "nope", "expected_name": "Nothing", "confirm": true],
                store: store)
            #expect(missing.text.contains("No reminder has calendarItemIdentifier 'nope'"))
            let readOnly = await call(
                ToolCatalog.deleteName,
                ["calendarItemIdentifier": "rem-shared", "expected_name": "Buy milk", "confirm": true], store: store)
            #expect(readOnly.text.contains("allowsContentModifications false"))
            #expect(store.deleted.isEmpty)
        }
    }
}

@Suite("Empty results")
struct EmptyResultTests {
    @Test("An empty search names the predicate and the calendars it looked in")
    func emptySearch() async {
        let result = await call(
            ToolCatalog.searchName,
            ["predicate": "predicateForCompletedReminders", "calendarIdentifiers": ["cal-work"]])
        #expect(result.notices.contains("No reminder matched predicateForCompletedReminders in calendars cal-work"))
    }
}

@Suite("Text filter")
struct QueryTests {
    private static func store() -> FakeReminderStore {
        FakeReminderStore(reminders: [
            Fixtures.reminder(id: "r-title", title: "Renew passport"),
            Fixtures.reminder(id: "r-notes", title: "Errand", notes: "Bring the passport photo"),
            Fixtures.reminder(id: "r-location", title: "Pick up", location: "Passport office"),
            Fixtures.reminder(id: "r-url", title: "Form", url: "https://example.com/passport"),
            Fixtures.reminder(id: "r-accent", title: "Café Münster", due: Fixtures.components(2026, 8, 5)),
            Fixtures.reminder(
                id: "r-done", title: "Passport collected", completed: Fixtures.date(2026, 8, 2)),
            Fixtures.reminder(id: "r-other", title: "Water plants"),
        ])
    }

    private func identifiers(_ result: ToolResult) -> [String] {
        (result.json["reminders"] as? [[String: Any]] ?? []).compactMap { $0["calendarItemIdentifier"] as? String }
    }

    @Test("The text is matched in the title, notes, location and url, ignoring case")
    func eachField() async {
        let result = await call(
            ToolCatalog.searchName, ["predicate": "predicateForReminders", "query": "PASSPORT", "limit": 50],
            store: Self.store())
        #expect(identifiers(result) == ["r-notes", "r-url", "r-done", "r-location", "r-title"])
    }

    @Test("Accents are ignored in both directions")
    func accents() async {
        for query in ["cafe munster", "CAFÉ MÜNSTER"] {
            let result = await call(
                ToolCatalog.searchName, ["predicate": "predicateForReminders", "query": .string(query)], store: Self.store())
            #expect(identifiers(result) == ["r-accent"], "\(query)")
        }
    }

    @Test("No match says what was searched")
    func noMatch() async {
        let result = await call(
            ToolCatalog.searchName, ["predicate": "predicateForReminders", "query": "zebra"], store: Self.store())
        #expect(identifiers(result).isEmpty)
        #expect(result.notices.contains("with the text 'zebra'"))
    }

    @Test("Each predicate narrows first, then the text is matched")
    func predicates() async {
        let incomplete = await call(
            ToolCatalog.searchName,
            ["predicate": "predicateForIncompleteReminders", "query": "passport", "limit": 50], store: Self.store())
        #expect(!identifiers(incomplete).contains("r-done"))
        #expect(identifiers(incomplete).count == 4)
        let completed = await call(
            ToolCatalog.searchName,
            ["predicate": "predicateForCompletedReminders", "query": "passport"], store: Self.store())
        #expect(identifiers(completed) == ["r-done"])
        let dated = await call(
            ToolCatalog.searchName,
            ["predicate": "predicateForIncompleteReminders", "starting": "2026-08-01", "ending": "2026-08-10", "query": "caf"],
            store: Self.store())
        #expect(identifiers(dated) == ["r-accent"])
    }

    @Test("A blank query is no filter, and the text is trimmed and must be text")
    func blankAndTyped() async {
        let all = await call(
            ToolCatalog.searchName, ["predicate": "predicateForReminders", "limit": 50], store: Self.store())
        for blank in ["", "   "] {
            let result = await call(
                ToolCatalog.searchName,
                ["predicate": "predicateForReminders", "query": .string(blank), "limit": 50], store: Self.store())
            #expect(identifiers(result) == identifiers(all), "\(blank.count)")
        }
        let padded = await call(
            ToolCatalog.searchName,
            ["predicate": "predicateForReminders", "query": "  water \n"], store: Self.store())
        #expect(identifiers(padded) == ["r-other"])
        let number = await call(
            ToolCatalog.searchName, ["predicate": "predicateForReminders", "query": 7], store: Self.store())
        #expect(number.isError)
        #expect(number.text.contains("text was expected"))
    }

    @Test("A query combines with calendarIdentifiers: the calendar narrows first")
    func withCalendars() async {
        let store = FakeReminderStore(reminders: [
            Fixtures.reminder(id: "p-match", title: "Passport"),
            Fixtures.reminder(id: "w-match", title: "Passport", calendar: Fixtures.work),
            Fixtures.reminder(id: "w-other", title: "Other", calendar: Fixtures.work),
        ])
        let result = await call(
            ToolCatalog.searchName,
            ["predicate": "predicateForReminders", "query": "passport", "calendarIdentifiers": ["cal-work"]],
            store: store)
        #expect(identifiers(result) == ["w-match"])
    }

    @Test("A query that matches nothing on a later page than the matches reach still says how many there are")
    func offsetPastTheMatches() async {
        let result = await call(
            ToolCatalog.searchName,
            ["predicate": "predicateForReminders", "query": "passport", "offset": 40], store: Self.store())
        #expect(identifiers(result).isEmpty)
        #expect(result.notices.contains("Showing 0 of 5 reminders"))
    }

    @Test("Paging and totals count the matches")
    func paging() async {
        let first = await call(
            ToolCatalog.searchName,
            ["predicate": "predicateForReminders", "query": "passport", "limit": 2], store: Self.store())
        #expect(first.notices.hasPrefix("Showing 1–2 of 5 reminders. Pass offset=2"))
        let last = await call(
            ToolCatalog.searchName,
            ["predicate": "predicateForReminders", "query": "passport", "limit": 2, "offset": 4], store: Self.store())
        #expect(identifiers(last).count == 1)
        #expect(last.notices.hasPrefix("Showing 5–5 of 5 reminders. That is all."))
    }
}

@Suite("Names and the log")
struct NamesAndLogTests {
    @Test("A call refused for its arguments never asks macOS for access")
    func refusalsComeBeforeAccess() async {
        let store = FakeReminderStore(status: .notDetermined)
        let calls: [(String, [String: Value])] = [
            (ToolCatalog.deleteName, ["calendarItemIdentifier": "rem-water", "expected_name": "Water the plants"]),
            (ToolCatalog.deleteName, ["calendarItemIdentifier": "rem-water", "confirm": true]),
            (ToolCatalog.deleteCalendarName, ["calendarIdentifier": "cal-work", "expected_name": "Work"]),
            (ToolCatalog.moveName, ["calendarItemIdentifier": "rem-water", "calendarIdentifier": "cal-work"]),
            (ToolCatalog.searchName, [:]),
            (ToolCatalog.listCalendarsName, ["from_date": "2026-08-01"]),
        ]
        for (tool, arguments) in calls {
            let result = await call(tool, arguments, store: store)
            #expect(result.isError, "\(tool) \(arguments)")
        }
        #expect(store.accessRequests == 0)
        #expect(store.deleted.isEmpty && store.removedCalendars.isEmpty && store.updated.isEmpty)
    }

    @Test("Every result names what it shows or touched, with its identifier")
    func resultsNameTheirObjects() async {
        let status = await call(ToolCatalog.statusName)
        #expect(status.objects.isEmpty)
        let sources = await call(ToolCatalog.listSourcesName)
        #expect(sources.objects.map(\.name) == ["iCloud", "Shared"])
        let calendars = await call(ToolCatalog.listCalendarsName)
        #expect(calendars.objects.contains(TouchedObject(name: "Work", identifier: "cal-work")))
        let search = await call(ToolCatalog.searchName, ["predicate": "predicateForReminders"])
        #expect(search.objects.contains(TouchedObject(name: "Water the plants", identifier: "rem-water")))
        let read = await call(ToolCatalog.getName, ["calendarItemIdentifier": "rem-water"])
        #expect(read.objects == [TouchedObject(name: "Water the plants", identifier: "rem-water")])
        let created = await call(ToolCatalog.createName, ["title": "Invented errand"])
        #expect(created.objects.map(\.name) == ["Invented errand"])
        let made = await call(ToolCatalog.createCalendarName, ["title": "Invented", "sourceIdentifier": "src-icloud"])
        #expect(made.objects.map(\.name) == ["Invented"])
    }

    @Test("Refreshing names at most one page of sources, and says how many there are")
    func refreshNamesAPageOfSources() async {
        let many = (1...(Configuration.defaultSourceLimit + 5)).map {
            SourceRecord(sourceIdentifier: "src-\($0)", title: "Account \(String(format: "%03d", $0))", sourceType: "calDAV")
        }
        let result = await call(ToolCatalog.refreshSourcesName, store: FakeReminderStore(sources: many))
        #expect(result.notices == "\(Configuration.defaultSourceLimit) of \(many.count) sources are named here. reminders_list_sources lists every source.")
        #expect((result.json["sources"] as? [Any])?.count == Configuration.defaultSourceLimit)
        #expect(result.objects.count == Configuration.defaultSourceLimit)
    }

    @Test("A title longer than the clip is said to be cut, with the tool that gives it whole")
    func longTitleMismatchSaysSo() async {
        let title = String(repeating: "T", count: 200)
        let store = FakeReminderStore(reminders: [Fixtures.reminder(id: "rem-long", title: title)])
        let result = await call(
            ToolCatalog.deleteName,
            ["calendarItemIdentifier": "rem-long", "expected_name": "Short", "confirm": true], store: store)
        #expect(result.isError)
        #expect(result.text.contains("reminders_get_reminder gives it whole"))
        let whole = await call(
            ToolCatalog.deleteName,
            ["calendarItemIdentifier": "rem-long", "expected_name": .string(title), "confirm": true], store: store)
        #expect(!whole.isError)
    }

    @Test("The log of a deletion names the reminder before and after, and never its text")
    func deletionIsLogged() async throws {
        let lines = Mutex<[String]>([])
        let tools = ReminderTools(store: FakeReminderStore(), calendar: Fixtures.calendar)
        let handler = RemindersMCPServer.handler(tools: tools, log: { line in lines.withLock { $0.append(line) } })
        _ = await handler.respond(
            to: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"reminders_delete_reminder","arguments":{"calendarItemIdentifier":"rem-water","expected_name":"Water the plants","confirm":true}}}"#)
        let written = lines.withLock { $0 }
        #expect(written.count == 2)
        let first = try #require(written.first)
        let last = try #require(written.last)
        let begin = try #require(try JSONDecoder().decode(Value.self, from: Data(first.utf8)).objectValue)
        let end = try #require(try JSONDecoder().decode(Value.self, from: Data(last.utf8)).objectValue)
        #expect(begin["phase"] == "begin" && end["phase"] == "end")
        #expect(begin["objects"] == [["name": "Water the plants"]])
        #expect(end["objects"] == [["name": "Water the plants", "identifier": "rem-water"]])
        #expect(end["effect"] == "delete" && end["object"] == "reminder" && end["outcome"] == "done")
        #expect(!written.joined().contains("Ferns first"))
    }
}
