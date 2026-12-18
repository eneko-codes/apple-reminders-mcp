import Foundation

public final class Arguments {
    private let values: [String: Value]
    private let calendar: Calendar

    public private(set) var notices: [String] = []

    public init(_ values: [String: Value]?, calendar: Calendar) {
        self.values = values ?? [:]
        self.calendar = calendar
    }

    public func isGiven(_ name: String) -> Bool { given(name) != nil }

    public func expectedName() throws -> String {
        guard let raw = given("expected_name") else { throw ToolError.missingArgument("expected_name") }
        return try Self.text(raw, "expected_name")
    }

    private func given(_ name: String) -> Value? {
        guard let raw = values[name], !raw.isNull else { return nil }
        return raw
    }

    private static func text(_ raw: Value, _ name: String) throws -> String {
        guard let text = raw.stringValue else {
            throw ToolError.badArgument(name: name, reason: "text was expected")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func requiredString(_ name: String) throws -> String {
        guard let raw = given(name) else { throw ToolError.missingArgument(name) }
        let trimmed = try Self.text(raw, name)
        guard !trimmed.isEmpty else {
            throw ToolError.badArgument(name: name, reason: "it is empty")
        }
        return trimmed
    }

    public func optionalString(_ name: String) throws -> String? {
        guard let raw = given(name) else { return nil }
        let trimmed = try Self.text(raw, name)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func bool(_ name: String) throws -> Bool {
        guard let raw = given(name) else { return false }
        guard let flag = raw.boolValue else {
            throw ToolError.badArgument(name: name, reason: "true or false was expected")
        }
        return flag
    }

    public func int(_ name: String, default fallback: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let raw = given(name) else { return fallback }
        guard let number = raw.intValue else {
            throw ToolError.badArgument(name: name, reason: "a whole number was expected")
        }
        return ToolStandard.clamp(number, to: range, argument: name, notices: &notices)
    }

    public func page(defaultLimit: Int, limits: ClosedRange<Int>) throws -> (limit: Int, offset: Int) {
        (
            try int("limit", default: defaultLimit, in: limits),
            try int("offset", default: 0, in: Configuration.offsetRange)
        )
    }

    public func window() throws -> (characterOffset: Int, maxCharacters: Int) {
        (
            try int("character_offset", default: 0, in: Configuration.offsetRange),
            try int(
                "max_characters", default: Configuration.defaultMaxCharacters,
                in: Configuration.maxCharactersRange)
        )
    }

    public func stringArray(_ name: String) throws -> [String]? {
        guard let raw = given(name) else { return nil }
        guard let entries = raw.arrayValue, entries.allSatisfy({ $0.stringValue != nil }) else {
            throw ToolError.badArgument(name: name, reason: "an array of text was expected")
        }
        return entries.compactMap(\.stringValue)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public func requiredName(_ name: String, in names: [String]) throws -> String {
        try Self.member(try requiredString(name), of: names, argument: name)
    }

    public func calendarIdentifiers(_ name: String) throws -> [String]? {
        guard let identifiers = try stringArray(name) else { return nil }
        guard !identifiers.isEmpty else {
            throw ToolError.badArgument(name: name, reason: "it is empty; leave it out to read every calendar")
        }
        return identifiers
    }

    static func member(_ text: String, of names: [String], argument: String) throws -> String {
        guard names.contains(text) else {
            throw ToolError.badArgument(
                name: argument,
                reason: "\"\(ToolStandard.echo(text))\" is not one of \(names.joined(separator: ", "))")
        }
        return text
    }

    public func optionalDate(_ name: String) throws -> Date? {
        guard let raw = try optionalString(name) else { return nil }
        return try DateParsing.parse(raw, argument: name, calendar: calendar)
    }

    public func dateEdit(_ name: String) throws -> FieldEdit<Date> {
        switch try stringEdit(name) {
        case .unchanged: .unchanged
        case .cleared: .cleared
        case .set(let text): .set(try DateParsing.parse(text, argument: name, calendar: calendar))
        }
    }

    public func dateComponentsEdit(_ name: String) throws -> FieldEdit<GregorianDateComponents> {
        guard let raw = values[name] else { return .unchanged }
        if raw.isNull || raw.objectValue?.isEmpty == true { return .cleared }
        return .set(try Self.dateComponents(raw, name))
    }

    static func dateComponents(_ raw: Value, _ name: String) throws -> GregorianDateComponents {
        let fields = try object(raw, name, keys: ["year", "month", "day", "hour", "minute", "second", "timeZone"])
        func component(_ key: String, in range: ClosedRange<Int>) throws -> Int? {
            guard let value = fields[key] else { return nil }
            guard let number = value.intValue, range.contains(number) else {
                throw ToolError.badArgument(
                    name: "\(name).\(key)", reason: "a whole number from \(range.lowerBound) to \(range.upperBound) was expected")
            }
            return number
        }
        guard let year = try component("year", in: 1...9999), let month = try component("month", in: 1...12),
            let day = try component("day", in: 1...31)
        else { throw ToolError.badArgument(name: name, reason: "year, month and day are all needed") }
        let hour = try component("hour", in: 0...23)
        let minute = try component("minute", in: 0...59)
        let second = try component("second", in: 0...59)
        guard (hour == nil) == (minute == nil), second == nil || hour != nil else {
            throw ToolError.badArgument(
                name: name, reason: "a time needs hour and minute; leave out hour, minute and second for a whole day")
        }
        let timeZone = try fields["timeZone"].map { try timeZoneIdentifier(try text($0, "\(name).timeZone"), "\(name).timeZone") }
        let components = GregorianDateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second, timeZone: timeZone)
        guard DateParsing.exists(components) else {
            throw ToolError.nonexistentDate(argument: name, value: components.description)
        }
        return components
    }

    private static func timeZoneIdentifier(_ identifier: String, _ name: String) throws -> String {
        guard TimeZone(identifier: identifier) != nil else {
            throw ToolError.badArgument(
                name: name, reason: "\"\(ToolStandard.echo(identifier))\" is not a time zone identifier such as Europe/Paris")
        }
        return identifier
    }

    private func edit<T>(_ name: String, _ read: (Value) throws -> T) throws -> FieldEdit<T> {
        guard let raw = values[name] else { return .unchanged }
        if raw.isNull { return .cleared }
        return .set(try read(raw))
    }

    public func stringEdit(_ name: String) throws -> FieldEdit<String> {
        guard let raw = values[name] else { return .unchanged }
        if raw.isNull { return .cleared }
        let trimmed = try Self.text(raw, name)
        return trimmed.isEmpty ? .cleared : .set(trimmed)
    }

    public func requiredEdit<T>(_ name: String, _ read: (Value) throws -> T) throws -> FieldEdit<T> {
        guard let raw = values[name] else { return .unchanged }
        if raw.isNull || raw.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            throw ToolError.badArgument(name: name, reason: "it cannot be emptied; pass a value")
        }
        return .set(try read(raw))
    }

    public func dateValue(_ raw: Value, _ name: String) throws -> Date {
        try DateParsing.parse(try Self.text(raw, name), argument: name, calendar: calendar)
    }

    public static func boolValue(_ raw: Value, _ name: String) throws -> Bool {
        guard let flag = raw.boolValue else {
            throw ToolError.badArgument(name: name, reason: "true or false was expected")
        }
        return flag
    }

    public func urlEdit(_ name: String) throws -> FieldEdit<String> {
        let edit = try stringEdit(name)
        if case .set(let text) = edit, URL(string: text, encodingInvalidCharacters: false) == nil {
            throw ToolError.badArgument(name: name, reason: "\"\(ToolStandard.echo(text))\" is not a URL")
        }
        return edit
    }

    public func timeZoneEdit(_ name: String) throws -> FieldEdit<String> {
        let edit = try stringEdit(name)
        if case .set(let identifier) = edit { _ = try Self.timeZoneIdentifier(identifier, name) }
        return edit
    }

    public func priorityEdit(_ name: String) throws -> FieldEdit<Int> {
        try requiredEdit(name) { raw in
            guard let priority = raw.intValue, Configuration.priorityRange.contains(priority) else {
                throw ToolError.badArgument(
                    name: name,
                    reason: "a whole number from \(Configuration.priorityRange.lowerBound) to \(Configuration.priorityRange.upperBound) was expected")
            }
            return priority
        }
    }

    public func alarmsEdit(_ name: String) throws -> FieldEdit<[Alarm]> {
        let edit = try edit(name) { raw in try Self.array(raw, name).enumerated().map { try alarm($1, "\(name)[\($0)]") } }
        if case .set(let alarms) = edit, alarms.isEmpty { return .cleared }
        return edit
    }

    public func recurrenceRulesEdit(_ name: String) throws -> FieldEdit<[RecurrenceRule]> {
        let edit = try edit(name) { raw in
            try Self.array(raw, name).enumerated().map { try recurrenceRule($1, "\(name)[\($0)]") }
        }
        if case .set(let rules) = edit, rules.isEmpty { return .cleared }
        return edit
    }

    public func color(_ name: String) throws -> ColorComponents? {
        guard let raw = given(name) else { return nil }
        let fields = try Self.object(raw, name, keys: ["red", "green", "blue", "alpha"])
        func component(_ key: String, default fallback: Double? = nil) throws -> Double {
            guard let value = fields[key].map(\.doubleValue) ?? fallback else {
                throw ToolError.badArgument(name: "\(name).\(key)", reason: "a number from 0 to 1 was expected")
            }
            guard (0...1).contains(value) else {
                throw ToolError.badArgument(name: "\(name).\(key)", reason: "\(value) is outside 0–1")
            }
            return value
        }
        return ColorComponents(
            red: try component("red"), green: try component("green"), blue: try component("blue"),
            alpha: try component("alpha", default: 1))
    }

    private static func array(_ raw: Value, _ name: String) throws -> [Value] {
        guard let items = raw.arrayValue else {
            throw ToolError.badArgument(name: name, reason: "an array was expected")
        }
        return items
    }

    private static func object(_ raw: Value, _ name: String, keys: [String]) throws -> [String: Value] {
        guard let fields = raw.objectValue else {
            throw ToolError.badArgument(name: name, reason: "an object was expected")
        }
        if let stray = fields.keys.sorted().first(where: { !keys.contains($0) }) {
            throw ToolError.badArgument(
                name: name,
                reason: "'\(ToolStandard.echo(stray))' is not one of its keys: \(keys.joined(separator: ", "))")
        }
        return fields.filter { !$0.value.isNull }
    }

    private static func number(_ fields: [String: Value], _ key: String, _ name: String, in range: ClosedRange<Double>)
        throws -> Double?
    {
        guard let raw = fields[key] else { return nil }
        guard let value = raw.doubleValue, range.contains(value) else {
            throw ToolError.badArgument(
                name: "\(name).\(key)", reason: "a number from \(range.lowerBound) to \(range.upperBound) was expected")
        }
        return value
    }

    static func structuredLocation(_ raw: Value, _ name: String) throws -> StructuredLocation {
        let fields = try object(raw, name, keys: ["title", "geoLocation", "radius"])
        var latitude: Double?
        var longitude: Double?
        if let geo = fields["geoLocation"] {
            let coordinate = try object(geo, "\(name).geoLocation", keys: ["latitude", "longitude"])
            latitude = try number(coordinate, "latitude", "\(name).geoLocation", in: -90...90)
            longitude = try number(coordinate, "longitude", "\(name).geoLocation", in: -180...180)
            guard latitude != nil, longitude != nil else {
                throw ToolError.badArgument(name: "\(name).geoLocation", reason: "latitude and longitude are both needed")
            }
        }
        let title = try fields["title"].map { try text($0, "\(name).title") }
        return StructuredLocation(
            title: title?.isEmpty == true ? nil : title, latitude: latitude, longitude: longitude,
            radius: try number(fields, "radius", name, in: 0...Double(Int32.max)) ?? 0)
    }

    func alarm(_ raw: Value, _ name: String) throws -> Alarm {
        let fields = try Self.object(
            raw, name,
            keys: ["relativeOffset", "absoluteDate", "soundName", "proximity", "structuredLocation"])
        let absoluteDate = try fields["absoluteDate"].map { try dateValue($0, "\(name).absoluteDate") }
        let relativeOffset = try fields["relativeOffset"].map { raw -> Double in
            guard let seconds = raw.doubleValue, seconds.isFinite else {
                throw ToolError.badArgument(name: "\(name).relativeOffset", reason: "a number of seconds was expected")
            }
            guard seconds <= 0 else {
                throw ToolError.badArgument(
                    name: "\(name).relativeOffset",
                    reason: "\(seconds) is after the start; a relative alarm fires at or before it, so pass 0 or less")
            }
            return seconds
        }
        let proximity = try fields["proximity"].map {
            try Self.member(try Self.text($0, "\(name).proximity"), of: EventKitNames.alarmProximity, argument: "\(name).proximity")
        } ?? "none"
        guard absoluteDate == nil || relativeOffset == nil else {
            throw ToolError.badArgument(name: name, reason: "pass only one of relativeOffset and absoluteDate")
        }
        guard proximity != "none" || absoluteDate != nil || relativeOffset != nil else {
            throw ToolError.badArgument(
                name: name, reason: "pass relativeOffset or absoluteDate, or proximity enter or leave with a structuredLocation")
        }
        let location = try fields["structuredLocation"].map { try Self.structuredLocation($0, "\(name).structuredLocation") }
        if proximity != "none", location?.latitude == nil {
            throw ToolError.badArgument(name: name, reason: "proximity \(proximity) needs a structuredLocation with a geoLocation")
        }
        let soundName = try fields["soundName"].map { try Self.text($0, "\(name).soundName") }
        if soundName?.isEmpty == true { throw ToolError.badArgument(name: "\(name).soundName", reason: "it is empty") }
        return Alarm(
            relativeOffset: absoluteDate == nil ? relativeOffset ?? 0 : nil, absoluteDate: absoluteDate,
            type: soundName == nil ? "display" : "audio", soundName: soundName, proximity: proximity,
            structuredLocation: location)
    }

    func recurrenceRule(_ raw: Value, _ name: String) throws -> RecurrenceRule {
        let fields = try Self.object(
            raw, name,
            keys: [
                "frequency", "interval", "daysOfTheWeek", "daysOfTheMonth", "monthsOfTheYear", "weeksOfTheYear",
                "daysOfTheYear", "setPositions", "recurrenceEnd",
            ])
        guard let frequencyValue = fields["frequency"] else { throw ToolError.missingArgument("\(name).frequency") }
        let frequency = try Self.member(
            try Self.text(frequencyValue, "\(name).frequency"), of: EventKitNames.recurrenceFrequency,
            argument: "\(name).frequency")
        let interval = try fields["interval"].map { raw -> Int in
            guard let value = raw.intValue, value >= 1 else {
                throw ToolError.badArgument(name: "\(name).interval", reason: "a whole number of 1 or more was expected")
            }
            return value
        } ?? 1

        func list(_ key: String, only allowed: [String], in range: ClosedRange<Int>, allowsNegative: Bool) throws -> [Int]? {
            guard let raw = fields[key] else { return nil }
            let path = "\(name).\(key)"
            guard allowed.contains(frequency) else {
                throw ToolError.badArgument(name: path, reason: "it applies only to \(allowed.joined(separator: " or ")) rules")
            }
            return try Self.array(raw, path).map { item in
                guard let value = item.intValue, value != 0, range.contains(allowsNegative ? abs(value) : value),
                    allowsNegative || value > 0
                else {
                    let bounds = allowsNegative ? "±\(range.lowerBound)–\(range.upperBound)" : "\(range.lowerBound)–\(range.upperBound)"
                    throw ToolError.badArgument(name: path, reason: "each value must be a whole number in \(bounds), not 0")
                }
                return value
            }
        }
        let daysOfTheMonth = try list("daysOfTheMonth", only: ["monthly"], in: 1...31, allowsNegative: true)
        let monthsOfTheYear = try list("monthsOfTheYear", only: ["yearly"], in: 1...12, allowsNegative: false)
        let weeksOfTheYear = try list("weeksOfTheYear", only: ["yearly"], in: 1...53, allowsNegative: true)
        let daysOfTheYear = try list("daysOfTheYear", only: ["yearly"], in: 1...366, allowsNegative: true)

        var daysOfTheWeek: [RecurrenceDayOfWeek]?
        if let raw = fields["daysOfTheWeek"] {
            let path = "\(name).daysOfTheWeek"
            guard frequency != "daily" else {
                throw ToolError.badArgument(name: path, reason: "it applies only to weekly, monthly or yearly rules")
            }
            let reach = frequency == "weekly" ? 0 : frequency == "monthly" ? 5 : 53
            daysOfTheWeek = try Self.array(raw, path).enumerated().map { index, item in
                let itemPath = "\(path)[\(index)]"
                let day = try Self.object(item, itemPath, keys: ["dayOfTheWeek", "weekNumber"])
                guard let dayValue = day["dayOfTheWeek"] else { throw ToolError.missingArgument("\(itemPath).dayOfTheWeek") }
                let weekday = try Self.member(
                    try Self.text(dayValue, "\(itemPath).dayOfTheWeek"), of: EventKitNames.weekday,
                    argument: "\(itemPath).dayOfTheWeek")
                let weekNumber = day["weekNumber"]?.intValue ?? 0
                guard day["weekNumber"] == nil || day["weekNumber"]?.intValue != nil, abs(weekNumber) <= reach else {
                    throw ToolError.badArgument(
                        name: "\(itemPath).weekNumber",
                        reason: reach == 0 ? "a weekly rule takes weekNumber 0" : "a whole number in ±1–\(reach), or 0 for every one")
                }
                return RecurrenceDayOfWeek(dayOfTheWeek: weekday, weekNumber: weekNumber)
            }
        }

        let setPositions = try list("setPositions", only: ["weekly", "monthly", "yearly"], in: 1...366, allowsNegative: true)
        if setPositions != nil,
            [daysOfTheWeek?.isEmpty, daysOfTheMonth?.isEmpty, monthsOfTheYear?.isEmpty, weeksOfTheYear?.isEmpty, daysOfTheYear?.isEmpty]
                .allSatisfy({ $0 != false })
        {
            throw ToolError.badArgument(
                name: "\(name).setPositions",
                reason: "it filters the days another list selects, so pass daysOfTheWeek, daysOfTheMonth, monthsOfTheYear, weeksOfTheYear or daysOfTheYear too")
        }

        var end: RecurrenceEnd?
        if let raw = fields["recurrenceEnd"] {
            let path = "\(name).recurrenceEnd"
            let parts = try Self.object(raw, path, keys: ["endDate", "occurrenceCount"])
            switch (parts["endDate"], parts["occurrenceCount"]) {
            case (let date?, nil):
                end = .endDate(try dateValue(date, "\(path).endDate"))
            case (nil, let count?):
                guard let value = count.intValue, value >= 1 else {
                    throw ToolError.badArgument(name: "\(path).occurrenceCount", reason: "a whole number of 1 or more was expected")
                }
                end = .occurrenceCount(value)
            default:
                throw ToolError.badArgument(name: path, reason: "pass exactly one of endDate and occurrenceCount")
            }
        }

        return RecurrenceRule(
            frequency: frequency, interval: interval, daysOfTheWeek: daysOfTheWeek, daysOfTheMonth: daysOfTheMonth,
            daysOfTheYear: daysOfTheYear, weeksOfTheYear: weeksOfTheYear, monthsOfTheYear: monthsOfTheYear,
            setPositions: setPositions, recurrenceEnd: end)
    }
}
