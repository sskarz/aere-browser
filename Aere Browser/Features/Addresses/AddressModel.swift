//
//  AddressModel.swift
//  Aere Browser
//
//  (M12f) Saved addresses for autofill: name, organisation (optional), street lines, city, region, postal code,
//  country, phone and email. Never card data: there is no card type anywhere, and the page script refuses every
//  field that looks like one (`autocomplete="cc-*"`, or a card-like name / label).
//
//  Addresses are personal data. They live in SQLite (`addresses`, schema v13) per profile, are never logged, and
//  every type that carries one prints it redacted (`description`, `debugDescription`, `customMirror`).
//

import Foundation

/// The address parts a page field can ask for. The raw values are what the page script reports.
nonisolated enum AddressFieldKind: String, CaseIterable, Sendable {
    case name, givenName, additionalName, familyName
    case organization
    /// The whole street address (a `<textarea>` gets every line; a single-line field gets them joined by ", ").
    case street
    case line1, line2, line3
    case city, region, postalCode
    /// A country code field (`autocomplete="country"`; a `<select>` matches the code or the name).
    case country
    /// A country name field (`autocomplete="country-name"`, or a text field labelled "Country").
    case countryName
    case phone, email
}

/// One saved address (one profile).
nonisolated struct SavedAddress: Sendable, Hashable, Identifiable, CustomStringConvertible, CustomDebugStringConvertible,
                                 CustomReflectable {
    var id: UUID
    var profileID: UUID
    var name: String = ""
    var organization: String = ""
    /// Street lines joined by "\n" (at most `AddressPolicy.maxStreetLines`).
    var street: String = ""
    var city: String = ""
    var region: String = ""
    var postalCode: String = ""
    /// An ISO 3166-1 alpha-2 code when Aere recognises the country ("US"), else what was typed.
    var country: String = ""
    var phone: String = ""
    var email: String = ""
    var created: Date
    var modified: Date
    /// When it was last filled into a page or submitted again.
    var lastUsed: Date?

    init(id: UUID = UUID(), profileID: UUID, name: String = "", organization: String = "", street: String = "",
         city: String = "", region: String = "", postalCode: String = "", country: String = "", phone: String = "",
         email: String = "", created: Date = Date(), modified: Date = Date(), lastUsed: Date? = nil) {
        self.id = id
        self.profileID = profileID
        self.name = name
        self.organization = organization
        self.street = street
        self.city = city
        self.region = region
        self.postalCode = postalCode
        self.country = country
        self.phone = phone
        self.email = email
        self.created = created
        self.modified = modified
        self.lastUsed = lastUsed
    }

    var streetLines: [String] { street.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) }

    /// What a row shows first: the name, else the organisation, else the first street line.
    var title: String {
        for value in [name, organization, streetLines.first ?? "", email, phone] where !value.isEmpty { return value }
        return "Address"
    }

    /// "1 Main Street, Springfield" (the first street line and the city or postal code).
    var summary: String {
        var parts: [String] = []
        if let line = streetLines.first { parts.append(line) }
        if !city.isEmpty { parts.append(city) } else if !postalCode.isEmpty { parts.append(postalCode) }
        if parts.isEmpty, !email.isEmpty, email != title { parts.append(email) }
        return parts.joined(separator: ", ")
    }

    /// Every editable value, keyed by part (the editor and the matching rules use it).
    var parts: [AddressPart: String] {
        [.name: name, .organization: organization, .street: street, .city: city, .region: region,
         .postalCode: postalCode, .country: country, .phone: phone, .email: email]
    }

    subscript(part: AddressPart) -> String {
        get { parts[part] ?? "" }
        set {
            switch part {
            case .name: name = newValue
            case .organization: organization = newValue
            case .street: street = newValue
            case .city: city = newValue
            case .region: region = newValue
            case .postalCode: postalCode = newValue
            case .country: country = newValue
            case .phone: phone = newValue
            case .email: email = newValue
            }
        }
    }

    var isEmpty: Bool { parts.values.allSatisfy(\.isEmpty) }

    /// Whether the address has something to put in a field of `kind`.
    func hasValue(for kind: AddressFieldKind) -> Bool {
        switch kind {
        case .name, .givenName, .familyName: !name.isEmpty
        case .additionalName: AddressPolicy.splitName(name).additional.isEmpty == false
        case .organization: !organization.isEmpty
        case .street, .line1: !street.isEmpty
        case .line2: streetLines.count > 1
        case .line3: streetLines.count > 2
        case .city: !city.isEmpty
        case .region: !region.isEmpty
        case .postalCode: !postalCode.isEmpty
        case .country, .countryName: !country.isEmpty
        case .phone: !phone.isEmpty
        case .email: !email.isEmpty
        }
    }

    var description: String { "SavedAddress(\(id.uuidString), <redacted>)" }
    var debugDescription: String { description }
    /// `dump`, `Mirror` and anything that reflects over an address see no personal data.
    var customMirror: Mirror {
        Mirror(self, children: ["id": id, "profileID": profileID, "values": "<redacted>"], displayStyle: .struct)
    }
}

/// The parts the Addresses card edits and the store keeps.
nonisolated enum AddressPart: String, CaseIterable, Sendable {
    case name, organization, street, city, region, postalCode, country, phone, email
}

/// What a page may do with addresses, and how values are cleaned, compared and turned into fill values.
nonisolated enum AddressPolicy {
    static let maxValueLength = 200
    static let maxEmailLength = 254
    static let maxStreetLines = 3
    /// At most this many fields of one submitted form are read.
    static let maxSubmittedFields = 40

    /// http(s) pages with a host. (Unlike passwords, plain http is allowed: nothing is filled without a choice,
    /// and the user typed the same values into the same page anyway.)
    static func allows(origin: String) -> Bool {
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: true), !host.isEmpty else { return false }
        return true
    }

    /// One line of text as saved: control characters dropped, runs of white space collapsed, trimmed. Nil when it is
    /// longer than `limit` (page values are refused, never cut).
    static func cleanLine(_ raw: String, limit: Int = maxValueLength) -> String? {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = false
        for scalar in raw.unicodeScalars {
            let category = scalar.properties.generalCategory
            // Bidirectional overrides and isolates could make a value display as something else: dropped.
            if (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) { continue }
            let isSpace = scalar.properties.isWhitespace || category == .control || category == .lineSeparator
                || category == .paragraphSeparator
            if isSpace {
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
            } else {
                scalars.append(scalar)
                lastWasSpace = false
            }
        }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespaces)
        return cleaned.count <= limit ? cleaned : nil
    }

    /// Street text as saved: each line cleaned, empty lines dropped, at most `maxStreetLines` (more are joined into
    /// the last one with ", ").
    static func cleanStreet(_ raw: String) -> String? {
        var lines: [String] = []
        for line in raw.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\u{2028}" }) {
            guard let cleaned = cleanLine(String(line)) else { return nil }
            if !cleaned.isEmpty { lines.append(cleaned) }
        }
        if lines.count > maxStreetLines {
            let rest = lines[(maxStreetLines - 1)...].joined(separator: ", ")
            guard rest.count <= maxValueLength else { return nil }
            lines = Array(lines.prefix(maxStreetLines - 1)) + [rest]
        }
        return lines.joined(separator: "\n")
    }

    static func clean(_ raw: String, part: AddressPart) -> String? {
        switch part {
        case .street: cleanStreet(raw)
        case .email: cleanLine(raw, limit: maxEmailLength).map { $0.replacingOccurrences(of: " ", with: "") }
        case .country: cleanLine(raw).map { AddressRegions.countryCode(for: $0) ?? $0 }
        default: cleanLine(raw)
        }
    }

    /// "Ada Mary Lovelace" → given "Ada", additional "Mary", family "Lovelace"; one word is a given name.
    static func splitName(_ name: String) -> (given: String, additional: String, family: String) {
        let words = name.split(separator: " ").map(String.init)
        switch words.count {
        case 0: return ("", "", "")
        case 1: return (words[0], "", "")
        default: return (words[0], words.dropFirst().dropLast().joined(separator: " "), words.last ?? "")
        }
    }

    /// Lower-case, without diacritics, letters and digits only ("Rue d'Été 1" → "ruedete1").
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Two values of `part` say the same thing (case, spacing, punctuation and accents aside; countries and
    /// regions by code or name).
    static func same(_ a: String, _ b: String, part: AddressPart, country: String = "") -> Bool {
        switch part {
        case .country:
            return (AddressRegions.countryCode(for: a) ?? folded(a)) == (AddressRegions.countryCode(for: b) ?? folded(b))
        case .region:
            let candidates = Set(AddressRegions.regionCandidates(a, country: country).map(folded))
            return candidates.contains(folded(b))
        case .phone:
            return a.filter(\.isNumber) == b.filter(\.isNumber)
        default:
            return folded(a) == folded(b)
        }
    }

    /// (M12f QA, #175) A payment card number in `text`: a run of 13–19 digits (single spaces or dashes between them
    /// allowed) that passes the Luhn check. In a phone value only runs of 16 or more digits count (no phone number
    /// has more than 15 digits, E.164), so long international numbers are kept; a 15-digit card in a phone field
    /// is not caught.
    static func containsCardNumber(_ text: String, isPhone: Bool = false) -> Bool {
        let minimum = isPhone ? 16 : 13
        func isCard(_ digits: [Int]) -> Bool {
            guard (minimum...19).contains(digits.count) else { return false }
            var sum = 0
            for (offset, digit) in digits.reversed().enumerated() {
                let value = offset % 2 == 1 ? digit * 2 : digit
                sum += value > 9 ? value - 9 : value
            }
            return sum % 10 == 0
        }
        var run: [Int] = []
        var pendingSeparator = false
        for character in text {
            if let digit = character.wholeNumberValue, character.isASCII {
                run.append(digit)
                pendingSeparator = false
            } else if (character == " " || character == "-"), !run.isEmpty, !pendingSeparator {
                pendingSeparator = true
            } else {
                if isCard(run) { return true }
                run = []
                pendingSeparator = false
            }
        }
        return isCard(run)
    }

    /// Whether any part of `address` holds a card number (see `containsCardNumber`).
    static func holdsCardNumber(_ address: SavedAddress) -> Bool {
        AddressPart.allCases.contains { containsCardNumber(address[$0], isPhone: $0 == .phone) }
    }

    /// Builds an address from the fields of a submitted form (keys are `AddressFieldKind` raw values, values already
    /// bounded by `cleanLine`). Nil unless it has a name, a street and a city or postal code. A value holding a card
    /// number is dropped (#175).
    static func address(fromSubmitted fields: [AddressFieldKind: String], profileID: UUID) -> SavedAddress? {
        func value(_ kind: AddressFieldKind) -> String {
            let text = fields[kind] ?? ""
            return containsCardNumber(text, isPhone: kind == .phone) ? "" : text
        }
        var address = SavedAddress(profileID: profileID)
        address.name = value(.name)
        if address.name.isEmpty {
            address.name = [value(.givenName), value(.additionalName), value(.familyName)].filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        address.organization = value(.organization)
        let street = value(.street).isEmpty
            ? [value(.line1), value(.line2), value(.line3)].filter { !$0.isEmpty }.joined(separator: "\n") : value(.street)
        address.street = cleanStreet(street) ?? ""
        address.city = value(.city)
        address.region = value(.region)
        address.postalCode = value(.postalCode)
        let country = value(.country).isEmpty ? value(.countryName) : value(.country)
        address.country = AddressRegions.countryCode(for: country) ?? country
        address.phone = value(.phone)
        address.email = clean(value(.email), part: .email) ?? ""
        guard !address.name.isEmpty, !address.street.isEmpty, !address.city.isEmpty || !address.postalCode.isEmpty else {
            return nil
        }
        return address
    }

    /// The saved address a submitted one is about: the same name and the same first street line.
    static func match(_ submitted: SavedAddress, in saved: [SavedAddress]) -> SavedAddress? {
        saved.first {
            folded($0.name) == folded(submitted.name)
                && folded($0.streetLines.first ?? "") == folded(submitted.streetLines.first ?? "")
        }
    }

    /// `saved` with every non-empty part of `submitted` written over it; nil when that changes nothing.
    static func merged(_ saved: SavedAddress, with submitted: SavedAddress) -> SavedAddress? {
        var result = saved
        var changed = false
        for part in AddressPart.allCases {
            let new = submitted[part]
            guard !new.isEmpty, !same(new, saved[part], part: part, country: submitted.country) else { continue }
            result[part] = new
            changed = true
        }
        return changed ? result : nil
    }

    /// The values the page script fills, by field kind. Country and region are lists of candidates: a text field
    /// gets the first, a `<select>` the first option whose value or text matches any of them.
    static func fillValues(for address: SavedAddress) -> [String: Any] {
        let (given, additional, family) = splitName(address.name)
        let lines = address.streetLines
        var values: [String: Any] = [
            AddressFieldKind.name.rawValue: address.name,
            AddressFieldKind.givenName.rawValue: given,
            AddressFieldKind.additionalName.rawValue: additional,
            AddressFieldKind.familyName.rawValue: family,
            AddressFieldKind.organization.rawValue: address.organization,
            AddressFieldKind.street.rawValue: lines.joined(separator: "\n"),
            AddressFieldKind.line1.rawValue: lines.first ?? "",
            AddressFieldKind.line2.rawValue: lines.count > 1 ? lines[1] : "",
            AddressFieldKind.line3.rawValue: lines.count > 2 ? lines[2...].joined(separator: ", ") : "",
            AddressFieldKind.city.rawValue: address.city,
            AddressFieldKind.postalCode.rawValue: address.postalCode,
            AddressFieldKind.phone.rawValue: address.phone,
            AddressFieldKind.email.rawValue: address.email,
        ]
        let code = AddressRegions.countryCode(for: address.country)
        let names = code.map(AddressRegions.countryNames(for:)) ?? []
        if !address.country.isEmpty {
            values[AddressFieldKind.country.rawValue] = unique([code ?? address.country] + names)
            values[AddressFieldKind.countryName.rawValue] = unique(names + [code ?? address.country])
        }
        if !address.region.isEmpty {
            values[AddressFieldKind.region.rawValue] = AddressRegions.regionCandidates(address.region, country: address.country)
        }
        return values.filter { ($0.value as? String)?.isEmpty != true }
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// Country codes and names, and the regions (states, provinces) Aere knows by code and name (the United States and
/// Canada). Used to save a country as its code and to pick `<select>` options by code or name.
nonisolated enum AddressRegions {
    /// Folded country name / alias → ISO code.
    private static let countryLookup: [String: String] = {
        var lookup: [String: String] = [:]
        let english = Locale(identifier: "en_US")
        let current = Locale.current
        for region in Locale.Region.isoRegions {
            let code = region.identifier
            guard code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) else { continue }
            lookup[AddressPolicy.folded(code)] = code
            for locale in [english, current] {
                if let name = locale.localizedString(forRegionCode: code) { lookup[AddressPolicy.folded(name)] = code }
            }
        }
        for (alias, code) in aliases { lookup[AddressPolicy.folded(alias)] = code }
        return lookup
    }()

    private static let aliases: [String: String] = [
        "USA": "US", "United States of America": "US", "America": "US", "U.S.": "US", "U.S.A.": "US",
        "UK": "GB", "Great Britain": "GB", "Britain": "GB", "England": "GB", "Scotland": "GB", "Wales": "GB",
        "Northern Ireland": "GB", "Deutschland": "DE", "Holland": "NL", "The Netherlands": "NL", "Korea": "KR",
        "South Korea": "KR", "Republic of Korea": "KR", "Russia": "RU", "Czech Republic": "CZ", "UAE": "AE",
    ]

    /// The ISO code of a code, a country name (English or the user's language) or a common alias; nil if unknown.
    static func countryCode(for text: String) -> String? {
        let key = AddressPolicy.folded(text)
        guard !key.isEmpty else { return nil }
        return countryLookup[key]
    }

    /// Names a `<select>` may use for `code`: English, the user's language, and aliases.
    static func countryNames(for code: String) -> [String] {
        var names: [String] = []
        for locale in [Locale(identifier: "en_US"), Locale.current] {
            if let name = locale.localizedString(forRegionCode: code), !names.contains(name) { names.append(name) }
        }
        for (alias, aliasCode) in aliases.sorted(by: { $0.key < $1.key }) where aliasCode == code { names.append(alias) }
        return names
    }

    /// How the card shows a saved country ("US" → "United States"; unknown text as it is).
    static func displayName(forCountry country: String) -> String {
        guard let code = countryCode(for: country) else { return country }
        return Locale.current.localizedString(forRegionCode: code) ?? Locale(identifier: "en_US").localizedString(forRegionCode: code)
            ?? code
    }

    /// A saved region and its other spelling ("CA" ↔ "California") when Aere knows it.
    static func regionCandidates(_ region: String, country: String) -> [String] {
        let key = AddressPolicy.folded(region)
        let code = countryCode(for: country)
        let tables: [[(String, String)]] = code == "US" ? [usStates] : code == "CA" ? [canadianProvinces]
            : [usStates, canadianProvinces]
        for table in tables {
            if let match = table.first(where: { AddressPolicy.folded($0.0) == key || AddressPolicy.folded($0.1) == key }) {
                return [region, match.0, match.1].reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            }
        }
        return [region]
    }

    static let usStates: [(String, String)] = [
        ("AL", "Alabama"), ("AK", "Alaska"), ("AZ", "Arizona"), ("AR", "Arkansas"), ("CA", "California"),
        ("CO", "Colorado"), ("CT", "Connecticut"), ("DE", "Delaware"), ("DC", "District of Columbia"),
        ("FL", "Florida"), ("GA", "Georgia"), ("HI", "Hawaii"), ("ID", "Idaho"), ("IL", "Illinois"),
        ("IN", "Indiana"), ("IA", "Iowa"), ("KS", "Kansas"), ("KY", "Kentucky"), ("LA", "Louisiana"),
        ("ME", "Maine"), ("MD", "Maryland"), ("MA", "Massachusetts"), ("MI", "Michigan"), ("MN", "Minnesota"),
        ("MS", "Mississippi"), ("MO", "Missouri"), ("MT", "Montana"), ("NE", "Nebraska"), ("NV", "Nevada"),
        ("NH", "New Hampshire"), ("NJ", "New Jersey"), ("NM", "New Mexico"), ("NY", "New York"),
        ("NC", "North Carolina"), ("ND", "North Dakota"), ("OH", "Ohio"), ("OK", "Oklahoma"), ("OR", "Oregon"),
        ("PA", "Pennsylvania"), ("PR", "Puerto Rico"), ("RI", "Rhode Island"), ("SC", "South Carolina"),
        ("SD", "South Dakota"), ("TN", "Tennessee"), ("TX", "Texas"), ("UT", "Utah"), ("VT", "Vermont"),
        ("VA", "Virginia"), ("WA", "Washington"), ("WV", "West Virginia"), ("WI", "Wisconsin"), ("WY", "Wyoming"),
    ]

    static let canadianProvinces: [(String, String)] = [
        ("AB", "Alberta"), ("BC", "British Columbia"), ("MB", "Manitoba"), ("NB", "New Brunswick"),
        ("NL", "Newfoundland and Labrador"), ("NS", "Nova Scotia"), ("NT", "Northwest Territories"), ("NU", "Nunavut"),
        ("ON", "Ontario"), ("PE", "Prince Edward Island"), ("QC", "Quebec"), ("SK", "Saskatchewan"), ("YT", "Yukon"),
    ]
}
