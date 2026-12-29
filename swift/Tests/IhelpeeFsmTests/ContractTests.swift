import XCTest
@testable import IhelpeeFsm

/// Contract v2 runner: reads spec/examples/*.json and asserts the shared
/// behaviour documented in contracts/README.md — initial state, data,
/// cases, invalid events, the full lifecycle queue order, and halt
/// (veto / notRun) semantics. Mirrors ts/test/contract.test.ts.
///
/// The spec/ folder is copied next to the package by the Dockerfile, so the
/// fixtures resolve relative to the package root.
final class ContractTests: XCTestCase {
    private var examplesDir: URL {
        // swift test runs with cwd = package root; spec/ is one level up.
        // The Dockerfile copies spec/ next to swift/ at the repo root.
        let candidates = [
            URL(fileURLWithPath: "../spec/examples"),
            URL(fileURLWithPath: "spec/examples"),
        ]
        for candidate in candidates {
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        XCTFail("spec/examples not found")
        return URL(fileURLWithPath: ".")
    }

    // MARK: - Fixture loading

    private func loadFixtures() -> [(String, [String: Any])] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: examplesDir,
            includingPropertiesForKeys: nil
        ))?
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        XCTAssertFalse(files.isEmpty, "no fixtures found")
        return files.compactMap { url in
            guard
                let data = try? Data(contentsOf: url),
                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            return (name, json)
        }
    }

    private func expectDict(_ fixture: [String: Any]) -> [String: Any] {
        guard let expect = fixture["expect"] as? [String: Any] else {
            XCTFail("fixture has no expect section")
            return [:]
        }
        return expect
    }

    /// Structural equality for JSON values (data assertions).
    private func jsonEquals(_ lhs: Any?, _ rhs: Any) -> Bool {
        guard let lhs else { return false }
        return (lhs as? NSObject)?.isEqual(rhs as? NSObject) == true
            || "\(lhs)" == "\(rhs)"
    }

    private func setup(_ machine: Machine, _ events: [String]) throws {
        for event in events {
            XCTAssertTrue(try machine.fire(event), "setup event \(event) was halted")
        }
    }

    // MARK: - Callback translation (hook ids a fixture registers)

    /// Camelizes a target: event 'open' -> 'Open', state 'closed' -> 'Closed'.
    private func cap(_ target: String) -> String {
        guard let first = target.first else { return target }
        return String(first).uppercased() + target.dropFirst()
    }

    /// Union of the event lists across all targets of one family.
    private func eventsOf(_ targets: [String: Any]) -> Set<String> {
        var events = Set<String>()
        for value in targets.values {
            if let one = value as? String {
                events.insert(one)
            } else if let many = value as? [String] {
                many.forEach { events.insert($0) }
            }
        }
        return events
    }

    /// Every hook id the fixture's `callbacks` section registers.
    private func callbackHookIds(_ spec: [String: Any]) -> Set<String> {
        var hookIds = Set<String>()
        guard let callbacks = spec["callbacks"] as? [String: Any] else { return hookIds }
        for (family, targetsAny) in callbacks {
            let targets = (targetsAny as? [String: Any]) ?? [:]
            let events = eventsOf(targets)
            switch family {
            case "onBeforeTransition":
                hookIds.insert("onBeforeTransition")
            case "onBefore":
                for event in events { hookIds.insert("onBefore" + cap(event)) }
            case "onLeaveState":
                hookIds.insert("onLeaveState")
            case "onLeave":
                for state in targets.keys where state != "*" {
                    hookIds.insert("onLeave" + cap(state))
                }
            case "onTransition":
                hookIds.insert("onTransition")
            case "onEnterState":
                hookIds.insert("onEnterState")
            case "onEnter":
                for state in targets.keys where state != "*" {
                    hookIds.insert("onEnter" + cap(state))
                }
            case "onState":
                for state in targets.keys where state != "*" {
                    hookIds.insert("on" + cap(state))
                }
            case "onAfterTransition":
                hookIds.insert("onAfterTransition")
            case "onAfter":
                for event in events { hookIds.insert("onAfter" + cap(event)) }
            case "on":
                for event in events { hookIds.insert("on" + cap(event)) }
            default:
                break
            }
        }
        return hookIds
    }

    /// Every hook id the fixture's lifecycle/halted entries mention.
    private func allHookIds(_ fixture: [String: Any]) -> Set<String> {
        guard let spec = fixture["spec"] as? [String: Any],
              let expect = fixture["expect"] as? [String: Any] else { return [] }
        var ids = callbackHookIds(spec)
        for entry in (expect["lifecycle"] as? [[String: Any]] ?? []) {
            (entry["order"] as? [String] ?? []).forEach { ids.insert($0) }
        }
        for entry in (expect["halted"] as? [[String: Any]] ?? []) {
            if let veto = entry["veto"] as? String { ids.insert(veto) }
            (entry["notRun"] as? [String] ?? []).forEach { ids.insert($0) }
        }
        return ids
    }

    // MARK: - Logging harness

    /// A final class box shared by all logging hooks so they can push into
    /// one firing sequence (the box is replaced between phases).
    private final class LogBox {
        var fired: [String] = []
    }

    /// Builds a machine with a logging hook attached for every hook id the
    /// fixture mentions. The veto hook (when set) returns false, halting the
    /// transition. Construction fires the implicit init transition first;
    /// the caller resets the log afterwards.
    private func buildWithLoggers(
        _ fixture: [String: Any],
        veto: String?,
        box: LogBox
    ) throws -> Machine {
        guard let spec = fixture["spec"] as? [String: Any] else {
            throw SpecError.missingInit
        }
        let machine = try Machine(spec: spec)
        for id in allHookIds(fixture) {
            let box = box
            let isVeto = (id == veto)
            machine.observe(hookID: id) { _ in
                box.fired.append(id)
                return isVeto ? false : nil
            }
        }
        return machine
    }

    // MARK: - Contract tests

    func testThereAreFixturesToRun() {
        XCTAssertFalse(loadFixtures().isEmpty)
    }

    func testInitialState() throws {
        for (name, fixture) in loadFixtures() {
            guard let initial = expectDict(fixture)["initialState"] as? String else { continue }
            guard let spec = fixture["spec"] as? [String: Any] else { continue }
            let machine = try Machine(spec: spec)
            XCTAssertEqual(machine.state, initial, "\(name): initial state")
            XCTAssertTrue(machine.is(initial), "\(name): is(\(initial))")
        }
    }

    func testDataIsReadable() throws {
        for (name, fixture) in loadFixtures() {
            guard let expected = expectDict(fixture)["data"] as? [String: Any] else { continue }
            guard let spec = fixture["spec"] as? [String: Any] else { continue }
            let machine = try Machine(spec: spec)
            for (key, value) in expected {
                XCTAssertTrue(
                    jsonEquals(machine.data[key], value),
                    "\(name): data[\(key)] = \(String(describing: machine.data[key])), expected \(value)"
                )
            }
        }
    }

    func testCases() throws {
        for (name, fixture) in loadFixtures() {
            guard let cases = expectDict(fixture)["cases"] as? [[String: Any]] else { continue }
            guard let spec = fixture["spec"] as? [String: Any] else { continue }
            for (i, case_) in cases.enumerated() {
                let setupEvents = case_["setup"] as? [String] ?? []
                let event = case_["event"] as? String ?? ""
                let expected = case_["to"] as? String ?? ""
                let machine = try Machine(spec: spec)
                try setup(machine, setupEvents)
                XCTAssertTrue(machine.can(event), "\(name) case \(i): can(\(event)) is false")
                XCTAssertTrue(try machine.fire(event), "\(name) case \(i): fire(\(event)) was halted")
                XCTAssertEqual(machine.state, expected, "\(name) case \(i): state")
            }
        }
    }

    func testInvalid() throws {
        for (name, fixture) in loadFixtures() {
            guard let invalids = expectDict(fixture)["invalid"] as? [[String: Any]] else { continue }
            guard let spec = fixture["spec"] as? [String: Any] else { continue }
            for (i, case_) in invalids.enumerated() {
                let setupEvents = case_["setup"] as? [String] ?? []
                let event = case_["event"] as? String ?? ""
                let expectedState = case_["state"] as? String ?? ""
                let machine = try Machine(spec: spec)
                try setup(machine, setupEvents)
                XCTAssertFalse(machine.can(event), "\(name) invalid \(i): can(\(event)) is true")
                XCTAssertTrue(machine.cannot(event), "\(name) invalid \(i): cannot(\(event)) is false")
                XCTAssertThrowsError(
                    try machine.fire(event),
                    "\(name) invalid \(i): fire succeeded"
                )
                XCTAssertEqual(machine.state, expectedState, "\(name) invalid \(i): state unchanged")
            }
        }
    }

    func testTransitionsSorted() throws {
        let machine = try Machine(spec: [
            "init": "a",
            "transitions": [
                ["name": "zeta", "from": "a", "to": "b"],
                ["name": "alpha", "from": "a", "to": "c"],
                ["name": "mid", "from": "*", "to": "a"],
            ],
        ])
        XCTAssertEqual(machine.transitions(), ["alpha", "mid", "zeta"])
    }

    func testAllStatesAndAllTransitionsSorted() throws {
        let machine = try Machine(spec: [
            "init": "a",
            "transitions": [
                ["name": "zeta", "from": "a", "to": "b"],
                ["name": "alpha", "from": "a", "to": "c"],
                ["name": "mid", "from": "*", "to": "a"],
            ],
        ])
        XCTAssertEqual(machine.allTransitions(), ["alpha", "mid", "zeta"])
        // TS parity (node probe against ts/dist/cjs): the same spec
        // {init:'a', transitions:[zeta a->b, alpha a->c, mid *->a]} gives
        // allStates ["none","a","b","c"] — the wildcard "*" is a key of the
        // transition map but is NEVER listed by allStates().
        XCTAssertEqual(machine.allStates(), ["a", "b", "c", "none"])
    }

    func testLifecycleOrder() throws {
        for (name, fixture) in loadFixtures() {
            guard let entries = expectDict(fixture)["lifecycle"] as? [[String: Any]] else { continue }
            guard !entries.isEmpty else { continue }
            for (i, entry) in entries.enumerated() {
                let setupEvents = entry["setup"] as? [String] ?? []
                let event = entry["event"] as? String ?? ""
                let expectedOrder = entry["order"] as? [String] ?? []
                let box = LogBox()
                let machine = try buildWithLoggers(fixture, veto: nil, box: box)
                box.fired = [] // construction fires the implicit init transition
                try setup(machine, setupEvents)
                box.fired = []
                XCTAssertTrue(try machine.fire(event), "\(name) lifecycle \(i): fire(\(event)) was halted")
                XCTAssertEqual(box.fired, expectedOrder, "\(name) lifecycle \(i): hook order")
            }
        }
    }

    func testHaltedVeto() throws {
        for (name, fixture) in loadFixtures() {
            guard let entries = expectDict(fixture)["halted"] as? [[String: Any]] else { continue }
            guard !entries.isEmpty else { continue }
            for (i, entry) in entries.enumerated() {
                let setupEvents = entry["setup"] as? [String] ?? []
                let event = entry["event"] as? String ?? ""
                let expectedState = entry["state"] as? String ?? ""
                let veto = entry["veto"] as? String ?? ""
                let notRun = entry["notRun"] as? [String] ?? []
                let box = LogBox()
                let machine = try buildWithLoggers(fixture, veto: veto, box: box)
                box.fired = [] // construction fires the implicit init transition
                try setup(machine, setupEvents)
                box.fired = []
                let result = try machine.fire(event)
                XCTAssertFalse(result, "\(name) halted \(i): fire(\(event)) did not return false")
                XCTAssertEqual(machine.state, expectedState, "\(name) halted \(i): state")
                for id in notRun {
                    XCTAssertFalse(box.fired.contains(id), "\(name) halted \(i): \(id) ran after veto")
                }
            }
        }
    }

    func testExceptionsPropagate() throws {
        // github issue #17: exceptions raised inside lifecycle hooks
        // propagate to the caller (they are not swallowed). A throw before
        // the state-change step (6) leaves the state unchanged; after it,
        // the state has already changed. Same block as
        // python/tests/test_contract.py; the throwing-hook pattern follows
        // SuiteTests.testHookErrorPropagates (observe after construction,
        // XCTAssertThrowsError on fire, then the state assertion).
        struct HookError: Error {}
        for (name, fixture) in loadFixtures() {
            guard let entries = expectDict(fixture)["exceptions"] as? [[String: Any]] else { continue }
            guard let spec = fixture["spec"] as? [String: Any] else { continue }
            for (i, entry) in entries.enumerated() {
                let setupEvents = entry["setup"] as? [String] ?? []
                let event = entry["event"] as? String ?? ""
                let hook = entry["hook"] as? String ?? ""
                let expectedState = entry["state"] as? String ?? ""
                let machine = try Machine(spec: spec)
                machine.observe(hookID: hook) { _ in throw HookError() }
                try setup(machine, setupEvents)
                XCTAssertThrowsError(
                    try machine.fire(event),
                    "\(name) exception \(i): fire(\(event)) did not propagate the hook exception"
                ) { error in
                    XCTAssertTrue(error is HookError, "\(name) exception \(i): expected the hook error, got \(error)")
                }
                XCTAssertEqual(machine.state, expectedState, "\(name) exception \(i): state")
            }
        }
    }

    func testIntrospection() throws {
        // Introspection surface (spec/examples/introspection.json): can() is
        // state-scoped and reports false for unknown events (it never
        // throws); is() accepts a string or an array — fixture keys prefixed
        // with `list-` are membership checks over the `-`-separated states
        // that follow (list-idle-active = is(["idle","active"])).
        //
        // Ordering decision: the Swift engine returns transitions()/
        // allStates()/allTransitions() SORTED (set-union, deduplicated),
        // while the TS core returns declaration order (and lists the 'none'
        // pseudo-state in allStates / the implicit 'init' in allTransitions).
        // The three lists are therefore compared AS SETS. The engine's
        // documented exclusions apply: the implicit 'init' event is not part
        // of allTransitions() (ParityTests.testDivergenceAllTransitionsOmitsImplicitInit),
        // while 'none' IS listed by allStates() (the pseudo-state is a known
        // state from construction, matching the TS core — swift/README.md).
        // What matters is the content, not the order.
        //
        // NOTE on 'none': the Swift engine DOES list 'none' in allStates()
        // for a plain init (knownStates starts with the pseudo-state),
        // matching the TS core. So the fixture's 'none' entry is kept as-is
        // for allStates; only the implicit 'init' event is excluded from
        // allTransitions (documented divergence, see
        // ParityTests.testDivergenceAllTransitionsOmitsImplicitInit).
        for (name, fixture) in loadFixtures() {
            guard let entries = expectDict(fixture)["introspection"] as? [[String: Any]] else { continue }
            guard let spec = fixture["spec"] as? [String: Any] else { continue }
            for (i, entry) in entries.enumerated() {
                let setupEvents = entry["setup"] as? [String] ?? []
                let machine = try Machine(spec: spec)
                try setup(machine, setupEvents)
                let canMap = entry["can"] as? [String: Bool] ?? [:]
                for (event, expected) in canMap {
                    XCTAssertEqual(
                        machine.can(event), expected,
                        "\(name) introspection \(i): can(\(event))"
                    )
                }
                let isMap = entry["is"] as? [String: Bool] ?? [:]
                for (target, expected) in isMap {
                    let actual: Bool
                    if target.hasPrefix("list-") {
                        actual = machine.is(String(target.dropFirst("list-".count)).split(separator: "-").map(String.init))
                    } else {
                        actual = machine.is(target)
                    }
                    XCTAssertEqual(
                        actual, expected,
                        "\(name) introspection \(i): is(\(target))"
                    )
                }
                let wantTransitions = (entry["transitions"] as? [String] ?? []).sorted()
                XCTAssertEqual(
                    machine.transitions().sorted(), wantTransitions,
                    "\(name) introspection \(i): transitions() (as set)"
                )
                // The Swift engine lists 'none' in allStates() (the implicit
                // init's runLifecycle registers its `from`), matching the TS
                // core — compare the fixture list as-is.
                let wantAllStates = (entry["allStates"] as? [String] ?? []).sorted()
                XCTAssertEqual(
                    machine.allStates().sorted(), wantAllStates,
                    "\(name) introspection \(i): allStates() (as set; 'none' listed, TS parity)"
                )
                // The implicit 'init' event is not a declared event here.
                let wantAllTransitions = (entry["allTransitions"] as? [String] ?? []).filter { $0 != "init" }.sorted()
                XCTAssertEqual(
                    machine.allTransitions().sorted(), wantAllTransitions,
                    "\(name) introspection \(i): allTransitions() (as set, implicit 'init' excluded)"
                )
            }
        }
    }

    func testIndependentInstances() throws {
        // github issue #19: two machines built from the same spec are
        // independent — firing an event on one must not change the state of
        // the other.
        for (name, fixture) in loadFixtures() {
            guard expectDict(fixture)["independentInstances"] as? Bool == true else { continue }
            guard let spec = fixture["spec"] as? [String: Any] else { continue }
            let a = try Machine(spec: spec)
            let b = try Machine(spec: spec)
            let available = a.transitions()
            XCTAssertFalse(available.isEmpty, "\(name): no transitions available")
            XCTAssertTrue(try a.fire(available[0]), "\(name): fire(\(available[0])) was halted")
            let initialState = expectDict(fixture)["initialState"] as? String ?? ""
            XCTAssertEqual(b.state, initialState, "\(name): instance b state changed")
            XCTAssertEqual(b.transitions().sorted(), available.sorted(), "\(name): instance b transitions changed")
        }
    }

    func testInvalidSpec() {
        XCTAssertThrowsError(try Machine(spec: ["init": "", "transitions": []]))
    }
}
