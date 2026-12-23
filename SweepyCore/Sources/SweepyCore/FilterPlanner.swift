import Foundation

/// A Gmail filter that Sweepy made: "from X -> skip the inbox, add Deleting soon",
/// and with `trashes` also "move to Trash".
public struct SweepyFilter: Equatable, Sendable {
    public var id: String
    /// The filter's "from" text (an address or a domain).
    public var from: String
    /// True if the filter sends mail straight to Trash.
    public var trashes: Bool

    public init(id: String, from: String, trashes: Bool = false) {
        self.id = id
        self.from = from
        self.trashes = trashes
    }
}

/// Works out which Gmail filters to add and remove so they match the block list exactly.
public enum FilterPlanner {
    public struct Plan: Equatable, Sendable {
        /// Block-list values that need a new filter.
        public var create: [String]
        /// IDs of filters to remove (sender unblocked, or a duplicate).
        public var delete: [String]
    }

    /// `trash`: the filters should send mail straight to Trash. Filters with the other
    /// action are replaced.
    public static func plan(rules: [BlockRule], existing: [SweepyFilter], trash: Bool = false) -> Plan {
        let wanted = Set(rules.map { $0.value.lowercased() })
        var seen = Set<String>()
        var delete: [String] = []
        for filter in existing.sorted(by: { $0.id < $1.id }) {
            let from = filter.from.lowercased()
            if !wanted.contains(from) || seen.contains(from) || filter.trashes != trash {
                delete.append(filter.id)
            } else {
                seen.insert(from)
            }
        }
        return Plan(create: wanted.subtracting(seen).sorted(), delete: delete)
    }

    /// True when Gmail's looser search might have matched this sender for one of the rules
    /// (for example "shop.com" inside "myshop.com"), even though Sweepy's strict check does not.
    public static func looselyMatches(address: String, rules: [BlockRule]) -> Bool {
        let a = address.lowercased()
        return rules.contains { a.contains($0.value.lowercased()) }
    }
}
