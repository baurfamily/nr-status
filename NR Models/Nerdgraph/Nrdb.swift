//
//  Nrdb.swift
//  NR Status
//
//  Created by Eric Baur on 10/9/24.
//

import Foundation

// for convienence, most of the fields here are not optional
// this does mean that whatever query hydrates needs to supply
// all the fields - we're doing this to guarentee we can pick
// the appropriate results sub-type

// note: only implementing Decodable now, don't think I care about encoding
struct NrdbResultContainer : Decodable {
    enum CodingKeys : String, CodingKey {
        case nrql, results, metadata
    }
    var nrql: String
    var results: NrdbResults
    var metadata: NrdbMetadata
    var forcesTable = false
    var isSQL = false
    
    static var empty: NrdbResultContainer {
        return .init()
    }
    
    var data: [NrdbResults.Datum] {
        return results.data
    }
    
    var isEvents: Bool { results.data.first?.isEvent ?? false }
    var isTimeseries: Bool { results.data.first?.isTimeseries ?? false }
    var isFaceted: Bool { results.data.first?.isFaceted ?? false }
    var isMultiFaceted: Bool { results.data.first?.isMultiFaceted ?? false }
    var isComparable: Bool { results.data.first?.isComparable ?? false }
    
    // raw events, or any non-numeric values (strings, arrays), can't be charted
    // meaningfully; these are best shown in a table. A faceted attribute is echoed
    // back as a string field equal to the facet, which doesn't count.
    var prefersTable: Bool {
        if forcesTable { return true }
        guard !results.data.isEmpty else { return false }
        if isEvents { return true }
        return results.data.contains { row in
            let facetValues = Set([row.facet].compactMap { $0 } + (row.facets ?? []))
            let hasOtherStrings = row.stringFields.values.contains { !facetValues.contains($0) }
            return hasOtherStrings || !row.stringArrayFields.isEmpty || !row.numericArrayFields.isEmpty
        }
    }
    
    // unique names, in the order they first appear in the results
    var fieldNames: [String] {
        var seen: Set<String> = []
        let available = results.data.flatMap(\.fieldNames).filter { seen.insert($0).inserted }
        guard !nrql.isEmpty else { return available }
        return orderedFields(in: nrql, available: available)
    }
    
    var numberFieldNames: [String] {
        guard !results.data.isEmpty else { return [] }
        var names: Set<String> = []
        
        results.data.forEach { names.formUnion($0.numberFields.keys) }
        
        return Array(names)
    }
    
    var allFacets: Set<String> {
        Set(results.data.compactMap(\.facetLabel))
    }
    var minDate: Date? {
        results.data.filter{ $0.comparison == .current }.map{ $0.beginTime ?? .distantPast }.min()
    }
    var maxDate: Date? {
        results.data.filter{ $0.comparison == .current }.map{ $0.endTime ?? .distantFuture }.max()
    }
    
    // how far to shift COMPARE WITH data forward so it overlays the current period;
    // zero when there is nothing to compare
    var dateAdjustment: TimeInterval {
        guard let minDate,
              let previousStart = data.filter({ $0.comparison == .previous }).map({ $0.beginTime ?? .distantPast }).min()
        else { return 0 }
        
        return minDate.timeIntervalSince1970 - previousStart.timeIntervalSince1970
    }
    
    func adjustedTime(_ date: Date) -> Date {
        return date.addingTimeInterval(dateAdjustment)
    }

    func comparisonDate(for datum: NrdbResults.Datum) -> Date? {
        guard datum.isTimeseries, datum.isComparable, datum.comparison == .previous,
              let beginTime = datum.beginTime else { return datum.date }
        return adjustedTime(beginTime)
    }
    
    private init() {
        self.nrql = ""
        self.results = NrdbResults(data: [])
        self.metadata = NrdbMetadata(timeWindow: nil, facets: nil)
    }

    init(sqlRows rows: [JSONValue], facets: [String]?) {
        self.nrql = ""
        let columnCount: Int
        if case .object(let fields) = rows.first { columnCount = fields.count } else { columnCount = 0 }
        self.results = NrdbResults(data: rows.compactMap { row -> NrdbResults.Datum? in
            guard case .object(let fields) = row else { return nil }
            return NrdbResults.Datum(fields: fields)
        })
        self.metadata = NrdbMetadata(timeWindow: nil, facets: facets)
        self.forcesTable = columnCount > 8
        self.isSQL = true
    }
    
    // need to "manually" decode so we can use different types for the results
    // based on the type of query (faceted, timeseries, etc)
    init(from decoder : Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        self.nrql = try container.decode(String.self, forKey: .nrql)
        self.metadata = try container.decode(NrdbMetadata.self, forKey: .metadata)
        
        self.results = NrdbResults(data: try container.decode([NrdbResults.Datum].self, forKey: .results))
    }

    private func orderedFields(in nrql: String, available: [String]) -> [String] {
        guard let select = nrql.range(of: #"\bSELECT\b"#, options: [.regularExpression, .caseInsensitive])
        else { return available }
        let suffix = String(nrql[select.upperBound...])
        let end = suffix.range(
            of: #"\b(?:FROM|SINCE|UNTIL|FACET|TIMESERIES|LIMIT|COMPARE|WITH)\b"#,
            options: [.regularExpression, .caseInsensitive]
        )?.lowerBound ?? suffix.endIndex
        let clause = String(suffix[..<end])
        var pieces: [String] = []
        var current = ""
        var depth = 0
        for character in clause {
            if character == "(" { depth += 1 }
            if character == ")" { depth -= 1 }
            if character == ",", depth == 0 {
                pieces.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        pieces.append(current)

        var ordered: [String] = []
        for piece in pieces {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != "*", !trimmed.isEmpty else { continue }
            let alias = trimmed.range(of: #"\bAS\s+"#, options: [.regularExpression, .caseInsensitive])
                .map { String(trimmed[$0.upperBound...]).trimmingCharacters(in: .whitespaces) }
            let direct = alias ?? trimmed.trimmingCharacters(in: .whitespaces)
            let functionField: String? = {
                guard let open = trimmed.firstIndex(of: "("),
                      let close = trimmed.lastIndex(of: ")")
                else { return nil }
                let name = trimmed[..<open].trimmingCharacters(in: .whitespaces)
                let argument = trimmed[trimmed.index(after: open)..<close]
                    .trimmingCharacters(in: .whitespaces)
                return "\(name).\(argument)"
            }()
            if let match = available.first(where: {
                let candidate = $0
                return candidate.caseInsensitiveCompare(direct) == .orderedSame
                    || functionField.map { candidate.caseInsensitiveCompare($0) == .orderedSame } == true
            }), !ordered.contains(match) {
                ordered.append(match)
            }
        }
        return ordered + available.filter { !ordered.contains($0) }
    }
}

struct NrdbMetadata: Decodable {
    var timeWindow: TimeWindow?
    var facets: [String]?
}

struct TimeWindow: Decodable {
    var begin: Int
    var end: Int
    var since: String
    var until: String
}

struct NrdbResults: Decodable {
    var data: [Datum]
    
    var groupedByFacet: [String:[Datum]] {
        Dictionary(grouping: data, by: { $0.facet ?? "" })
    }
    func valuesByFacet(of field: String) -> [MiniDatum] {
        groupedByFacet.mapValues { values in
            values.reduce(0) { $0 + ($1.numberFields[field] ?? 0) }
        }.map { key, value in MiniDatum(field: field, facet: key, value: value) }
    }
    
    struct MiniDatum: Identifiable {
        var id: String { "\(field)-\(facet ?? "")" }
        
        let field: String
        let facet: String?
        let value: Double
    }
    struct StatDatum: Identifiable {
        var id: String { "\(color)(\(x),\(y),\(z))" }
        
        let facet: String
        let color: String
        let x: Double
        let y: Double
        let z: Double
    }
    
    struct Datum : Decodable, Identifiable {
        enum CodingKeys : String, CodingKey, CaseIterable {
            case beginTimeSeconds, endTimeSeconds, timestamp, facet, comparison
        }
        // this responds to any key passed and claims it
        // which allows us to decode "unknwon" keys
        struct UnknownCodingKey: CodingKey {
            init?(stringValue: String) { self.stringValue = stringValue }
            let stringValue: String

            init?(intValue: Int) { return nil }
            var intValue: Int? { return nil }
        }
        enum Comparison : String, Decodable {
            case current, previous
        }
        
        // computed once at decode time; includes the facet so faceted timeseries
        // rows that share a timestamp don't collide
        private(set) var id: String = ""
        
        private func makeId() -> String {
            let facetPart = (facet ?? facets?.joined(separator: "|")).map { "-\($0)" } ?? ""
            let comparisonPart = isComparable ? "-\(comparison)" : ""
            
            if let beginTime {
                return String(beginTime.timeIntervalSince1970) + facetPart + comparisonPart
            } else if let timestamp {
                return String(timestamp.timeIntervalSince1970) + facetPart + comparisonPart
            } else {
                return fieldNames.map { field in
                    if let value = numberFields[field] {
                        return String(format: "%.6f", value)
                    } else if let value = stringFields[field] {
                        return value
                    } else {
                        return "unknown_datatype"
                    }
                }.joined(separator: "-") + facetPart
            }
        }
        
        var isFaceted: Bool { facet != nil }
        var isMultiFaceted: Bool { facets != nil }
        var isTimeseries: Bool { beginTime != nil && endTime != nil }
        var isEvent: Bool { timestamp != nil }
        
        // these will only show up if the data is a TIMESERIES
        var beginTime: Date?
        var endTime: Date?
        // this shows up if we're looking at event data
        var timestamp: Date?
        
        // this isn't adjusted for conmparison data sets
        // useful is we don't care about overlaid graphs
        var date: Date? { isEvent ? timestamp : beginTime }
        
        // if COMPARE WITH was used in the query, this will be populated
        var comparison: Comparison = .current
        
        // only true if the "comparrison" field is present
        var isComparable: Bool = false
        
        // these will be left nil if there are no facets in the data
        var facet: String?
        var facets: [String]?
        var facetLabel: String? { facet ?? facets?.joined(separator: ", ") }
        
        // this is the dynamic fields, all the stuff specified in the query
        // examples:
        // count(*) => "count"
        // uniqueCount(name) => "uniqueCount.name"
        // someField => "someField"
        var numberFields: [String: Double] = [:]
        var stringFields: [String: String] = [:]
        var stringArrayFields: [String:[String]] = [:]
        var numericArrayFields: [String:[Double]] = [:]
        
        // currently I'm only aware of percentiles using this
        var numericDictFields: [String:[String:Double]] = [:]
        
        // in theory this could be dynamic, but currently it's filled by the decoder
        var fieldNames: [String] = []

        init(fields: [String: JSONValue]) {
            for (name, value) in fields {
                if name == "timestamp", case .number(let number) = value {
                    timestamp = TableValueFormatter.epochDate(
                        NSDecimalNumber(decimal: number).doubleValue
                    )
                } else if name == "beginTimeSeconds", case .number(let number) = value {
                    beginTime = TableValueFormatter.epochDate(
                        NSDecimalNumber(decimal: number).doubleValue
                    )
                } else if name == "endTimeSeconds", case .number(let number) = value {
                    endTime = TableValueFormatter.epochDate(
                        NSDecimalNumber(decimal: number).doubleValue
                    )
                } else if name == "comparison", case .string(let text) = value {
                    comparison = Comparison(rawValue: text) ?? .current
                    isComparable = true
                } else if name == "facet", case .string(let text) = value {
                    facet = text
                } else if name == "facet", case .array(let values) = value {
                    facets = values.compactMap {
                        if case .string(let text) = $0 { return text }
                        return nil
                    }
                } else {
                    switch value {
                    case .number(let number):
                        numberFields[name] = NSDecimalNumber(decimal: number).doubleValue
                    case .string(let text):
                        stringFields[name] = text
                    case .array(let values):
                        let strings = values.compactMap {
                            if case .string(let text) = $0 { return text }
                            return nil
                        }
                        let numbers = values.compactMap {
                            if case .number(let number) = $0 {
                                return NSDecimalNumber(decimal: number).doubleValue
                            }
                            return nil
                        }
                        if strings.count == values.count {
                            stringArrayFields[name] = strings
                        } else if numbers.count == values.count {
                            numericArrayFields[name] = numbers
                        }
                    case .object(let fields):
                        let values = fields.compactMapValues { value -> Double? in
                            if case .number(let number) = value {
                                return NSDecimalNumber(decimal: number).doubleValue
                            }
                            return nil
                        }
                        if values.count == fields.count { numericDictFields[name] = values }
                    case .bool, .null:
                        continue
                    }
                    fieldNames.append(name)
                }
            }
            id = makeId()
        }
        
        init(from decoder : Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            
            if let timestamp = try container.decodeIfPresent(Double.self, forKey: .timestamp) {
                self.timestamp = TableValueFormatter.epochDate(timestamp)
            }
            if let beginTimeSeconds = try container.decodeIfPresent(Double.self, forKey: .beginTimeSeconds) {
                self.beginTime = TableValueFormatter.epochDate(beginTimeSeconds)
            }
            if let endTimeSeconds = try container.decodeIfPresent(Double.self, forKey: .endTimeSeconds) {
                self.endTime = TableValueFormatter.epochDate(endTimeSeconds)
            }
            
            // if the comparison key is not present, we leave the default
            if container.allKeys.contains(.comparison) {
                self.isComparable = true
                self.comparison = try container.decode(Comparison.self, forKey: .comparison)
            }
            
            // for now, we store a single facet differently than a multi-facet
            if let facet = try? container.decodeIfPresent(String.self, forKey: .facet) {
                self.facet = facet
            } else if let facets = try? container.decodeIfPresent([String].self, forKey: .facet) {
                self.facets = facets
            }
            
            let otherContainer = try decoder.container(keyedBy: UnknownCodingKey.self)
            let knownKeys = CodingKeys.allCases.map { $0.stringValue }
            
            // take the remainder and stuff it into a dictionaries
            for key in otherContainer.allKeys {
                guard (!knownKeys.contains(key.stringValue)) else { continue }
                
                if let doubleValue = try? otherContainer.decode(Double.self, forKey: key) {
                    self.numberFields[key.stringValue] = doubleValue
                } else if let stringValue = try? otherContainer.decode(String.self, forKey: key) {
                    self.stringFields[key.stringValue] = stringValue
                } else if let arrayValue = try? otherContainer.decode(Array<Double>.self, forKey: key) {
                    self.numericArrayFields[key.stringValue] = arrayValue
                } else if let arrayValue = try? otherContainer.decode(Array<String>.self, forKey: key) {
                    self.stringArrayFields[key.stringValue] = arrayValue
                } else if let dictValue = try? otherContainer.decode(Dictionary<String,Double>.self, forKey: key) {
                    self.numericDictFields[key.stringValue] = dictValue
                } else {
                    // does not account for an array from NRQL functions like uniques(name)
                    continue
                }
                
                fieldNames.append(key.stringValue)
            }
            
            self.id = makeId()
        }
        
        
    }
}
