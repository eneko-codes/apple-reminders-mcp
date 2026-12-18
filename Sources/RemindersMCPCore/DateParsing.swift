import Foundation

public enum DateParsing {
    public static let acceptedForms = """
        - 2026-08-12T09:00:00+02:00   with an offset (or Z)
        - 2026-08-12T09:00            local time of this Mac
        - 2026-08-12                  local midnight starting that day
        """

    public static func parse(_ raw: String, argument: String, calendar: Calendar) throws -> Date {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if let components = dayComponents(text) {
            guard let day = calendar.date(from: components),
                exists(components, [.year, .month, .day], as: day, in: calendar)
            else { throw ToolError.nonexistentDate(argument: argument, value: text) }
            return calendar.startOfDay(for: day)
        }

        if let components = localComponents(text) {
            guard let moment = calendar.date(from: components),
                exists(components, [.year, .month, .day, .hour, .minute, .second], as: moment, in: calendar)
            else { throw ToolError.nonexistentDate(argument: argument, value: text) }
            return moment
        }

        let optionSets: [ISO8601DateFormatter.Options] = [
            [.withInternetDateTime],
            [.withInternetDateTime, .withFractionalSeconds],
        ]
        for options in optionSets {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let moment = formatter.date(from: text) {
                guard let day = dayComponents(String(text.prefix(10))), dayExists(day) else {
                    throw ToolError.nonexistentDate(argument: argument, value: text)
                }
                return moment
            }
        }

        throw ToolError.badDate(argument: argument, value: text)
    }

    private static func exists(
        _ components: DateComponents, _ fields: Set<Calendar.Component>, as date: Date,
        in calendar: Calendar
    ) -> Bool {
        let actual = calendar.dateComponents(fields, from: date)
        return fields.allSatisfy { actual.value(for: $0) == (components.value(for: $0) ?? 0) }
    }

    private static func dayExists(_ components: DateComponents) -> Bool {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? gregorian.timeZone
        guard let day = gregorian.date(from: components) else { return false }
        return exists(components, [.year, .month, .day], as: day, in: gregorian)
    }

    static func exists(_ components: GregorianDateComponents) -> Bool {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = components.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
        var asked = components.dateComponents
        asked.timeZone = nil
        guard let date = gregorian.date(from: asked) else { return false }
        let fields: Set<Calendar.Component> =
            components.hour == nil ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute, .second]
        return exists(asked, fields, as: date, in: gregorian)
    }

    private static func dayComponents(_ text: String) -> DateComponents? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
            (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        return DateComponents(year: year, month: month, day: day)
    }

    private static func localComponents(_ text: String) -> DateComponents? {
        let halves = text.split(separator: "T", omittingEmptySubsequences: false)
        guard halves.count == 2, var day = dayComponents(String(halves[0])) else { return nil }

        let time = halves[1]
        guard !time.contains("Z"), !time.contains("+"), time.filter({ $0 == "-" }).isEmpty
        else { return nil }

        let pieces = time.split(separator: ":")
        guard (2...3).contains(pieces.count), pieces.allSatisfy({ $0.count == 2 }),
            let hour = Int(pieces[0]), let minute = Int(pieces[1]),
            (0...23).contains(hour), (0...59).contains(minute)
        else { return nil }
        let second = pieces.count == 3 ? Int(pieces[2]) : 0
        guard let second, (0...59).contains(second) else { return nil }

        day.hour = hour
        day.minute = minute
        day.second = second
        return day
    }
}
