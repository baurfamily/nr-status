import Foundation

enum TableValueFormatter {
    private static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()
    private static let isoFormatter = ISO8601DateFormatter()
    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 12
        formatter.usesGroupingSeparator = false
        formatter.usesSignificantDigits = false
        return formatter
    }()

    static func epochDate(_ value: Double) -> Date? {
        var seconds = value
        let magnitude = abs(value)
        if magnitude >= 1e17 { seconds /= 1_000_000_000 }
        else if magnitude >= 1e14 { seconds /= 1_000_000 }
        else if magnitude >= 1e11 { seconds /= 1_000 }
        guard abs(seconds) <= 10_000_000_000 else { return nil }
        let date = Date(timeIntervalSince1970: seconds)
        let plausible = Calendar.current.dateComponents([.year], from: date).year
            .map { (1900...2200).contains($0) } ?? false
        return plausible ? date : nil
    }

    static func dateDisplay(_ date: Date) -> String {
        displayFormatter.string(from: date)
    }

    static func dateCopy(_ date: Date) -> String {
        isoFormatter.string(from: date)
    }

    static func parseDate(_ text: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        let parts = text.split(separator: ",", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            let left = parts[0].split(separator: " ")
            let right = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ")
            if left.count == 2, right.count == 2,
               let day = Int(left[1]),
               let year = Int(right[0]) {
                let months = [
                    "January": 1, "February": 2, "March": 3, "April": 4,
                    "May": 5, "June": 6, "July": 7, "August": 8,
                    "September": 9, "October": 10, "November": 11, "December": 12,
                ]
                let clock = String(right[1]).split(separator: ":").compactMap { Int($0) }
                if let month = months[String(left[0])], clock.count == 3 {
                    var components = DateComponents()
                    components.calendar = Calendar(identifier: .gregorian)
                    components.timeZone = TimeZone(secondsFromGMT: 0)
                    components.year = year
                    components.month = month
                    components.day = day
                    components.hour = clock[0]
                    components.minute = clock[1]
                    components.second = clock[2]
                    if let date = components.date { return date }
                }
            }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "yyyy-MM-dd HH:mm:ss.SSSSSS",
            "yyyy-MM-dd HH:mm:ss.SSS",
            "yyyy-MM-dd HH:mm:ss",
            "MMMM dd, yyyy H:mm:ss",
            "yyyy-MM-dd",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func numberDisplay(_ value: Double) -> String {
        guard value.isFinite else { return String(value) }
        if value.rounded() == value, abs(value) < 9_007_199_254_740_992 {
            return String(Int64(value))
        }
        return numberFormatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func epochOrNumberDisplay(_ value: Double) -> String {
        epochDate(value).map(dateDisplay) ?? numberDisplay(value)
    }

    static func csv(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { field in
                let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
                return field.contains(where: { ",\"\n\r".contains($0) })
                    ? "\"\(escaped)\"" : field
            }.joined(separator: ",")
        }.joined(separator: "\r\n")
    }

    static func tsv(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map {
                $0.replacingOccurrences(of: "\t", with: " ")
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }
}
