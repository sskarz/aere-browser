//
//  TimePhrase.swift
//  Aere Browser
//
//  (AI extras, docs/features/m16-ai-extras.md) English time phrases in a Command Bar question ("yesterday", "this morning",
//  "last night", "3 days ago", "last week", "on Monday", "in the last 2 weeks") → the window of visit dates History answers
//  are limited to. Pure and deterministic: `now` and the calendar are parameters. English only; anything else is left in
//  the text and simply not a time window.
//

import Foundation

nonisolated enum TimePhrase {
    struct Match: Equatable {
        /// The visits this phrase talks about.
        var window: DateInterval
        /// The phrase as typed (lower-cased), e.g. "last night".
        var phrase: String
        /// Where it stood in the lower-cased text (so the caller can take it out of the question).
        var range: Range<String.Index>
    }

    private static let numberWords: [String: Int] = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
                                                     "six": 6, "seven": 7, "few": 3]
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// The first time phrase in `text` (lower-cased by the caller), or nil.
    static func find(in text: String, now: Date, calendar: Calendar = .current) -> Match? {
        var best: Match?
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern.regex),
                  let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(found.range, in: text) else { continue }
            func group(_ index: Int) -> String? {
                guard index < found.numberOfRanges, let r = Range(found.range(at: index), in: text) else { return nil }
                return String(text[r])
            }
            guard let window = pattern.window(group, now, calendar) else { continue }
            let match = Match(window: window, phrase: String(text[range]), range: range)
            // The earliest phrase in the text wins; at the same place the longer one.
            if let current = best {
                if match.range.lowerBound < current.range.lowerBound
                    || (match.range.lowerBound == current.range.lowerBound && match.phrase.count > current.phrase.count) { best = match }
            } else {
                best = match
            }
        }
        return best
    }

    private struct Pattern {
        let regex: String
        let window: (_ group: (Int) -> String?, _ now: Date, _ calendar: Calendar) -> DateInterval?
    }

    private static func count(_ word: String?) -> Int? {
        guard let word else { return nil }
        return Int(word) ?? numberWords[word]
    }

    private static func day(_ date: Date, _ calendar: Calendar) -> DateInterval {
        let start = calendar.startOfDay(for: date)
        return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400))
    }

    private static func seconds(_ unit: String, _ amount: Int) -> TimeInterval {
        switch unit {
        case "hour": TimeInterval(amount) * 3_600
        case "day": TimeInterval(amount) * 86_400
        case "week": TimeInterval(amount) * 7 * 86_400
        default: TimeInterval(amount) * 30 * 86_400
        }
    }

    private static let patterns: [Pattern] = [
        // "3 days ago", "a week ago", "two hours ago"
        Pattern(regex: #"\b(\d{1,3}|a|an|one|two|three|four|five|six|seven)\s+(hour|day|week|month)s?\s+ago\b"#) { group, now, calendar in
            guard let n = count(group(1)), n > 0, n <= 400, let unit = group(2) else { return nil }
            // (QA) Calendar days, not 86,400 s steps: across a daylight-saving change the latter lands on the wrong day.
            if unit == "day" { return calendar.date(byAdding: .day, value: -n, to: now).map { day($0, calendar) } }
            let centre = now.addingTimeInterval(-seconds(unit, n))
            let half = unit == "hour" ? 1_800 : seconds(unit, 1) / 2
            return DateInterval(start: centre.addingTimeInterval(-half), end: centre.addingTimeInterval(half))
        },
        // "in the last 2 weeks", "past 3 days", "last few hours"
        Pattern(regex: #"\b(?:in the |over the )?(?:last|past)\s+(\d{1,3}|few|two|three|four|five|six|seven)\s+(hour|day|week|month)s\b"#) { group, now, _ in
            guard let n = count(group(1)), n > 0, n <= 400, let unit = group(2) else { return nil }
            return DateInterval(start: now.addingTimeInterval(-seconds(unit, n)), end: now)
        },
        // "in the past week", "past day"
        Pattern(regex: #"\bin the (?:last|past)\s+(hour|day|week|month)\b|\bpast\s+(hour|day|week|month)\b"#) { group, now, _ in
            guard let unit = group(1) ?? group(2) else { return nil }
            return DateInterval(start: now.addingTimeInterval(-seconds(unit, 1)), end: now)
        },
        Pattern(regex: #"\blast night\b"#) { _, now, calendar in
            let today = calendar.startOfDay(for: now)
            guard let start = calendar.date(byAdding: .hour, value: -6, to: today),
                  let end = calendar.date(byAdding: .hour, value: 6, to: today) else { return nil }
            return DateInterval(start: start, end: end)
        },
        Pattern(regex: #"\bthis (morning|afternoon|evening)\b"#) { group, now, calendar in
            let today = calendar.startOfDay(for: now)
            let hours: (Int, Int) = switch group(1) {
            case "morning": (0, 12)
            case "afternoon": (12, 18)
            default: (18, 24)
            }
            guard let start = calendar.date(byAdding: .hour, value: hours.0, to: today),
                  let end = calendar.date(byAdding: .hour, value: hours.1, to: today) else { return nil }
            return DateInterval(start: start, end: end)
        },
        Pattern(regex: #"\b(?:earlier )?today\b"#) { _, now, calendar in day(now, calendar) },
        Pattern(regex: #"\byesterday\b"#) { _, now, calendar in
            calendar.date(byAdding: .day, value: -1, to: now).map { day($0, calendar) }
        },
        Pattern(regex: #"\b(last|this) (week|month)\b"#) { group, now, calendar in
            let component: Calendar.Component = group(2) == "month" ? .month : .weekOfYear
            guard let thisPeriod = calendar.dateInterval(of: component, for: now) else { return nil }
            if group(1) == "this" { return DateInterval(start: thisPeriod.start, end: max(thisPeriod.end, now)) }
            guard let before = calendar.date(byAdding: component, value: -1, to: now),
                  let previous = calendar.dateInterval(of: component, for: before) else { return nil }
            return previous
        },
        // "on monday", "last friday", "monday". "last <weekday>" is always before today; a bare or "on" weekday that is today
        // means today (QA: asked on a Monday, "what did I read on Monday" is about today's visits).
        Pattern(regex: #"\b(?:(on|last)\s+)?(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b"#) { group, now, calendar in
            guard let name = group(2), let index = weekdays.firstIndex(of: name) else { return nil }
            for back in (group(1) == "last" ? 1 : 0)...7 {
                guard let date = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
                if calendar.component(.weekday, from: date) == index + 1 { return day(date, calendar) }
            }
            return nil
        },
    ]
}
