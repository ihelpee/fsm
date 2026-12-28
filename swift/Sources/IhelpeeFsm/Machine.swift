import Foundation

/// Raised when firing an event unavailable in the current state.
public struct InvalidTransition: Error, CustomStringConvertible {
    public let event: String
    public let fromState: String

    public init(event: String, fromState: String) {
        self.event = event
        self.fromState = fromState
    }

    public var description: String {
        "transition is invalid in current state: \(event) from \(fromState)"
    }
}

/// Errors thrown while building a Machine from a specification.
public enum SpecError: Error, CustomStringConvertible {
    case missingInit
    case missingTo(String)
    case emptyFromList(String)

    public var description: String {
        switch self {
        case .missingInit: return "fsm: init state is required"
        case .missingTo(let name): return "fsm: transition \(name): to state is required"
        case .emptyFromList(let name): return "fsm: transition \(name): from list is empty"
        }
    }
}

/// A finite state machine built from a specification dictionary.
///
/// Reads the language-neutral specification (spec/) and passes the contract
/// tests (contracts/). Contract v1 is documented in contracts/README.md.
public final class Machine {
    public private(set) var state: String

    private var states: Set<String>
    private var map: [String: [String: String]] = [:]
    private var wildcard: [String: String] = [:]

    private static let wildcardKey = "*"

    public init(spec: [String: Any]) throws {
        guard let initialState = spec["init"] as? String, !initialState.isEmpty else {
            throw SpecError.missingInit
        }
        state = initialState
        states = [initialState]

        let transitions = spec["transitions"] as? [[String: Any]] ?? []
        for transition in transitions {
            let name = (transition["name"] as? String) ?? ""
            guard let to = transition["to"] as? String, !to.isEmpty else {
                throw SpecError.missingTo(name)
            }

            let fromSpec = transition["from"] ?? Machine.wildcardKey
            let froms: [String]
            if let one = fromSpec as? String {
                froms = [one]
            } else if let many = fromSpec as? [String] {
                froms = many
            } else {
                froms = []
            }
            guard !froms.isEmpty else {
                throw SpecError.emptyFromList(name)
            }

            for from in froms {
                addState(from)
                if from == Machine.wildcardKey {
                    wildcard[name] = to
                } else {
                    map[from, default: [:]][name] = to
                }
            }
        }
    }

    public func can(_ event: String) -> Bool {
        map[state]?[event] != nil || wildcard[event] != nil
    }

    public func cannot(_ event: String) -> Bool {
        !can(event)
    }

    /// Runs the event. Throws InvalidTransition when unavailable,
    /// leaving the state unchanged.
    @discardableResult
    public func fire(_ event: String) throws -> Bool {
        guard let to = map[state]?[event] ?? wildcard[event] else {
            throw InvalidTransition(event: event, fromState: state)
        }
        addState(to)
        state = to
        return true
    }

    /// Events available from the current state, sorted.
    public func transitions() -> [String] {
        let names = Set(map[state]?.keys ?? [:].keys).union(wildcard.keys)
        return names.sorted()
    }

    /// Every state known to the machine, sorted.
    public func allStates() -> [String] {
        states.sorted()
    }

    /// Every event declared, sorted.
    public func allTransitions() -> [String] {
        let names = Set(map.values.flatMap { $0.keys }).union(wildcard.keys)
        return names.sorted()
    }

    private func addState(_ name: String) {
        states.insert(name)
    }
}