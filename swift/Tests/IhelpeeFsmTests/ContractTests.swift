import XCTest
@testable import IhelpeeFsm

/// Contract v1 runner: reads spec/examples/*.json and asserts the shared
/// behaviour documented in contracts/README.md.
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

    private func build(_ fixture: [String: Any]) throws -> Machine {
        guard let spec = fixture["spec"] as? [String: Any] else {
            throw SpecError.missingInit
        }
        return try Machine(spec: spec)
    }

    private func setup(_ machine: Machine, _ events: [String]) throws {
        for event in events {
            try machine.fire(event)
        }
    }

    func testInitialState() throws {
        for (name, fixture) in loadFixtures() {
            guard let expect = fixture["expect"] as? [String: Any],
                  let initial = expect["initialState"] as? String else { continue }
            let machine = try build(fixture)
            XCTAssertEqual(machine.state, initial, "\(name): initial state")
        }
    }

    func testCases() throws {
        for (name, fixture) in loadFixtures() {
            guard let expect = fixture["expect"] as? [String: Any],
                  let cases = expect["cases"] as? [[String: Any]] else { continue }
            for (i, case_) in cases.enumerated() {
                let setupEvents = case_["setup"] as? [String] ?? []
                let event = case_["event"] as? String ?? ""
                let expected = case_["to"] as? String ?? ""
                let machine = try build(fixture)
                try setup(machine, setupEvents)
                XCTAssertTrue(machine.can(event), "\(name) case \(i): can(\(event)) is false")
                try machine.fire(event)
                XCTAssertEqual(machine.state, expected, "\(name) case \(i): state")
            }
        }
    }

    func testInvalid() throws {
        for (name, fixture) in loadFixtures() {
            guard let expect = fixture["expect"] as? [String: Any],
                  let invalids = expect["invalid"] as? [[String: Any]] else { continue }
            for (i, case_) in invalids.enumerated() {
                let setupEvents = case_["setup"] as? [String] ?? []
                let event = case_["event"] as? String ?? ""
                let expectedState = case_["state"] as? String ?? ""
                let machine = try build(fixture)
                try setup(machine, setupEvents)
                XCTAssertThrowsError(try machine.fire(event), "\(name) invalid \(i): fire succeeded")
                XCTAssertEqual(machine.state, expectedState, "\(name) invalid \(i): state unchanged")
                if event == "nonexistent" {
                    XCTAssertFalse(machine.can(event))
                }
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

    func testInvalidSpec() {
        XCTAssertThrowsError(try Machine(spec: ["init": "", "transitions": []]))
    }
}