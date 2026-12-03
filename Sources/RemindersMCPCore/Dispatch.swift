import Foundation

/// Routes a `tools/call` to the store and renders the answer.
///
/// Never touches EventKit directly — everything goes through `ReminderStore`, which is
/// what lets the tests drive every branch below against an in-memory double with no
/// reminders and no consent dialog.
public struct ReminderTools: ToolHandler {
    private let store: any ReminderStore
    private let calendar: Calendar
    private let format: Format
    /// Injected so "is this overdue?" can be tested at a fixed instant instead of
    /// depending on when the suite happens to run.
    private let now: @Sendable () -> Date
    private let timeout: Duration

    public init(
        store: any ReminderStore,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        timeout: Duration = Configuration.callTimeout
    ) {
        self.store = store
        self.calendar = calendar
        self.format = Format(calendar: calendar)
        self.now = now
        self.timeout = timeout
    }

    public func handle(_ parameters: ToolCall) async -> ToolOutput {
        let started = ContinuousClock.now
        let outcome = await Deadline.run(within: timeout) {
            do {
                return Result<String, any Error>.success(try await run(parameters))
            } catch {
                return .failure(error)
            }
        }
        switch outcome {
        case .success(let text)?:
            return ToolOutput(text: text, isError: false)
        case .failure(let error)?:
            Diagnostics.toolFailed(parameters.name, error: error, since: started)
            guard let error = error as? ToolError else {
                // EventKit's own wording is clipped, never trusted to be short.
                return ToolOutput(
                    text: ToolError.storeFailure(error.localizedDescription).message, isError: true)
            }
            return ToolOutput(text: error.message, isError: true)
        case nil:
            let error = ToolError.timedOut(
                seconds: Int(timeout.components.seconds),
                mayHaveChanged: ToolCatalog.mayWrite(parameters.name),
                canNarrow: ToolCatalog.takesLimit(parameters.name))
            Diagnostics.toolFailed(parameters.name, error: error, since: started)
            return ToolOutput(text: error.message, isError: true)
        }
    }

    private func run(_ parameters: ToolCall) async throws -> String {
        guard let tool = ToolCatalog.all().first(where: { $0.name == parameters.name }) else {
            throw ToolError.unknownTool(parameters.name)
        }
        let arguments = Arguments(parameters.arguments, calendar: calendar)
        // An argument the schema does not list fails here rather than running without
        // its effect.
        try arguments.only(ToolCatalog.argumentNames(of: tool))

        if parameters.name == ToolCatalog.statusName {
            return format.status(store.authorization(), binaryPath: Self.binaryPath)
        }

        try await requireAccess()

        switch parameters.name {
        case ToolCatalog.listsName:
            return try await listCatalogue(arguments)

        case ToolCatalog.searchName:
            return try await search(arguments)

        case ToolCatalog.getName:
            return try await get(arguments)

        case ToolCatalog.createName:
            return try await create(arguments)

        case ToolCatalog.updateName:
            return try await update(arguments)

        case ToolCatalog.completeName:
            return try await complete(arguments)

        case ToolCatalog.deleteName:
            return try await delete(arguments)

        default:
            throw ToolError.unknownTool(parameters.name)
        }
    }

    private func requireAccess() async throws {
        var authorization = store.authorization()
        if authorization == .notDetermined {
            authorization = await store.requestAccess()
        }
        guard authorization.isUsable else { throw ToolError.notAuthorized(authorization) }
    }

    // MARK: Tools

    private func listCatalogue(_ arguments: Arguments) async throws -> String {
        let (limit, offset) = try arguments.page(
            defaultLimit: Configuration.defaultListLimit, limits: Configuration.listLimitRange)
        return format.listCatalogue(
            try await store.lists(), limit: limit, offset: offset, notices: arguments.notices)
    }

    private func get(_ arguments: Arguments) async throws -> String {
        let id = try arguments.requiredString("id")
        let (characterOffset, maxCharacters) = try arguments.window()
        guard let reminder = try await store.fetch(id: id) else {
            throw ToolError.notFound(id: id)
        }
        return format.detailWindow(
            reminder, characterOffset: characterOffset, maxCharacters: maxCharacters,
            notices: arguments.notices, now: now())
    }

    private func search(_ arguments: Arguments) async throws -> String {
        let titles = try arguments.stringArray("lists")

        let from = try arguments.optionalDate("from_date")
        let to = try arguments.optionalDate("to_date")

        // `to_date` is inclusive at the precision it was written: a plain day covers the
        // whole day, `09:00` the whole minute. The store takes the first instant after it.
        let upperBound = to?.firstInstantAfter(in: calendar)
        if let from, let upperBound, upperBound <= from.date {
            throw ToolError.dateRangeBackwards
        }

        let status = try arguments.status("status")
        let (limit, offset) = try arguments.page(
            defaultLimit: Configuration.defaultSearchLimit, limits: Configuration.searchLimitRange)

        let matches = try await store.search(
            query: arguments.optionalString("query"), listTitles: titles, status: status,
            dueFrom: from?.date, dueTo: upperBound
        ).sorted(by: ReminderSummary.isOrderedBefore)
        return format.searchResults(
            matches, status: status, dueWindow: dueWindow(from: from, to: to),
            listTitles: titles, limit: limit, offset: offset, notices: arguments.notices,
            now: now())
    }

    /// Echoes the bounds **as the caller wrote them**, not as they were resolved.
    ///
    /// The upper bound is moved to the first instant after what was written so that the
    /// day itself is covered; reporting that resolved value back would tell someone who
    /// asked for the 12th that they searched up to the 13th.
    private func dueWindow(from: ParsedDate?, to: ParsedDate?) -> String? {
        guard from != nil || to != nil else { return nil }
        func text(_ parsed: ParsedDate?) -> String {
            guard let parsed else { return "any" }
            return DateParsing.roundTrip(
                parsed.date, isDateOnly: parsed.isDateOnly, calendar: calendar)
        }
        return "due \(text(from)) → \(text(to))"
    }

    private func create(_ arguments: Arguments) async throws -> String {
        // Resolved here rather than in the store so the error can list what is actually
        // available, and so that error is reachable from the tests.
        let target = try await resolveList(arguments)
        guard target.isWritable else { throw ToolError.listReadOnly(title: target.title) }

        var draft = ReminderDraft(
            listTitle: target.title,
            listAccountName: target.sourceName,
            title: try arguments.requiredString("title"),
            due: try arguments.optionalDate("due")?.due,
            priority: try arguments.priority("priority"))
        draft.notes = try arguments.optionalString("notes")
        draft.url = try arguments.optionalURL("url")

        let requested = try arguments.alarms("alarms")
        let implied = Self.impliedAlarms(for: draft.due, given: requested)
        draft.alarmOffsetsMinutes = requested ?? implied
        guard draft.alarmOffsetsMinutes.isEmpty || draft.due != nil else {
            throw ToolError.alarmWithoutDueDate
        }

        return format.created(
            try await store.create(draft), now: now(),
            alarmWasImplied: requested == nil && !implied.isEmpty)
    }

    /// A due *time* with no alarm produces a reminder that never actually reminds:
    /// EventKit does not create one implicitly the way Reminders.app does. A whole-day due
    /// date gets none, because that is exactly what Reminders.app does for a task due
    /// "today" with no time — it appears in the list without interrupting anyone.
    ///
    /// Only ever consulted when the caller said nothing about alarms; an explicit empty
    /// array means silence and is honoured.
    static func impliedAlarms(for due: DueDate?, given requested: [Int]?) -> [Int] {
        guard requested == nil, let due, !due.isDateOnly else { return [] }
        return [0]
    }

    private func update(_ arguments: Arguments) async throws -> String {
        let id = try arguments.requiredString("id")
        let existing = try await requireEditable(id)

        var changes = ReminderChanges()
        changes.title = try arguments.nonEmptyEdit("title")
        changes.due = try arguments.dueEdit("due")
        changes.priority = try arguments.priorityEdit("priority")
        changes.notes = try arguments.stringEdit("notes")
        changes.url = try arguments.urlEdit("url")
        changes.alarmOffsetsMinutes = try arguments.alarmEdit("alarms")

        // An alarm is an offset from the due date, so removing the due date has to take the
        // alarms with it. Leaving them would keep a notification pinned to a date that no
        // longer exists — and the caller would never see it reported.
        if changes.due == .cleared, changes.alarmOffsetsMinutes == .unchanged,
            !existing.alarmOffsetsMinutes.isEmpty
        {
            changes.alarmOffsetsMinutes = .cleared
        }

        guard !changes.isEmpty else { throw ToolError.nothingToUpdate }

        // Checked against the values that will actually apply, so setting an alarm in the
        // same call that clears the due date is caught.
        let resultingDue: DueDate?
        switch changes.due {
        case .unchanged: resultingDue = existing.due
        case .cleared: resultingDue = nil
        case .set(let value): resultingDue = value
        }
        if case .set = changes.alarmOffsetsMinutes, resultingDue == nil {
            throw ToolError.alarmWithoutDueDate
        }

        let updated = try await store.update(id: id, changes: changes)
        return format.updated(updated, fields: changes.changedFields, now: now())
    }

    private func complete(_ arguments: Arguments) async throws -> String {
        let id = try arguments.requiredString("id")
        let completed = try arguments.bool("completed", default: true)
        let existing = try await requireWritable(id)

        // Re-completing an already-completed reminder would reset its completion date to
        // now, quietly overwriting the record of when the thing was actually done. There
        // is nothing to change here, so nothing is written.
        guard existing.isCompleted != completed else {
            return format.completionUnchanged(existing, now: now())
        }

        return format.completed(
            try await store.setCompleted(id: id, completed: completed), requested: completed,
            now: now())
    }

    private func delete(_ arguments: Arguments) async throws -> String {
        let id = try arguments.requiredString("id")
        _ = try await requireEditable(id)

        guard try arguments.bool("confirm") else {
            throw ToolError.confirmationRequired(action: "Deleting a reminder")
        }
        return format.deleted(try await store.delete(id: id))
    }

    // MARK: Lists

    /// Resolves the one list that `list`, and `account` when given, refer to.
    ///
    /// Two lists can share a title across accounts (an iCloud "Reminders" beside a local
    /// one). Filing a reminder into whichever EventKit enumerated first would hide it from
    /// whoever expected it in the other, so a shared title is refused until an account
    /// breaks the tie.
    private func resolveList(_ arguments: Arguments) async throws -> ListInfo {
        let title = try arguments.requiredString("list")
        let requestedAccount = try arguments.optionalString("account")

        let all = try await store.lists()
        var matches = all.filter { $0.title == title }
        if let requestedAccount {
            let accounts = Self.accounts(in: all)
            guard accounts.contains(requestedAccount) else {
                throw ToolError.accountNotFound(name: requestedAccount, available: accounts)
            }
            matches = matches.filter { $0.sourceName == requestedAccount }
        }

        guard let match = matches.first else {
            throw ToolError.listNotFound(
                title: title, available: all.filter(\.isWritable).map(\.title))
        }
        guard matches.count == 1 else {
            throw ToolError.listAmbiguous(
                title: title, accounts: matches.map(\.sourceName).sorted())
        }
        return match
    }

    private static func accounts(in lists: [ListInfo]) -> [String] {
        Array(Set(lists.map(\.sourceName))).sorted()
    }

    /// Loads the reminder and checks everything that does not depend on its completion
    /// state. `reminders_complete` stops here: reopening a completed reminder is the one
    /// write this server allows against the record.
    private func requireWritable(_ id: String) async throws -> ReminderDetail {
        guard let reminder = try await store.fetch(id: id) else {
            throw ToolError.notFound(id: id)
        }
        guard reminder.listIsWritable else {
            throw ToolError.listReadOnly(title: reminder.listTitle)
        }
        return reminder
    }

    /// Adds the one rule this server will not bend: a completed reminder is the record
    /// that the thing was done, and nothing here rewrites or destroys it.
    private func requireEditable(_ id: String) async throws -> ReminderDetail {
        let reminder = try await requireWritable(id)
        guard !reminder.isRecord else {
            throw ToolError.reminderCompleted(
                title: reminder.title,
                completed: reminder.completionDate
                    .map { format.elapsed(since: $0, now: now()) } ?? "at an unrecorded time")
        }
        return reminder
    }

    static var binaryPath: String {
        CommandLine.arguments.first.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            ?? "(unknown)"
    }
}
