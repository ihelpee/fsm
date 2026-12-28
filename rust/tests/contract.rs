//! Contract v1 runner: reads spec/examples/*.json and asserts the shared
//! behaviour documented in contracts/README.md.

use serde::Deserialize;
use ihelpee_fsm::{FromSpec, Machine, Spec, Transition};
use std::fs;
use std::path::Path;

#[derive(serde::Deserialize)]
struct Fixture {
    name: String,
    spec: FixtureSpec,
    expect: FixtureExpect,
}

#[derive(serde::Deserialize)]
struct FixtureSpec {
    init: String,
    transitions: Vec<TransitionSpec>,
}

#[derive(serde::Deserialize)]
struct TransitionSpec {
    name: String,
    from: serde_json::Value,
    to: String,
}

#[derive(serde::Deserialize)]
struct Case {
    setup: Vec<String>,
    event: String,
    #[serde(default)]
    to: Option<String>,
    #[serde(default)]
    state: Option<String>,
}

#[derive(serde::Deserialize)]
struct FixtureExpect {
    initialState: String,
    cases: Vec<Case>,
    invalid: Vec<Case>,
}

fn load_fixtures() -> Vec<Fixture> {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../spec/examples");
    let mut out = Vec::new();
    for entry in fs::read_dir(&dir).expect("read examples dir") {
        let path = entry.expect("dir entry").path();
        if path.extension().map_or(true, |e| e != "json") {
            continue;
        }
        let raw = fs::read_to_string(&path).expect("read fixture");
        out.push(serde_json::from_str(&raw).expect("parse fixture"));
    }
    assert!(!out.is_empty(), "no fixtures found");
    out
}

fn to_from_spec(value: &serde_json::Value) -> FromSpec {
    match value {
        serde_json::Value::String(s) => FromSpec::One(s.clone()),
        serde_json::Value::Array(items) => FromSpec::Many(
            items
                .iter()
                .map(|v| v.as_str().expect("from list items must be strings").to_string())
                .collect(),
        ),
        other => panic!("unsupported from: {}", other),
    }
}

fn build(fixture: &Fixture) -> Machine {
    let spec = Spec {
        init: fixture.spec.init.clone(),
        transitions: fixture
            .spec
            .transitions
            .iter()
            .map(|t| Transition {
                name: t.name.clone(),
                from: to_from_spec(&t.from),
                to: t.to.clone(),
            })
            .collect(),
    };
    Machine::new(&spec).expect("build machine")
}

fn setup(machine: &mut Machine, events: &[String]) {
    for event in events {
        machine
            .fire(event)
            .unwrap_or_else(|e| panic!("setup event {event}: {e}"));
    }
}

#[test]
fn contract() {
    for fixture in load_fixtures() {
        // initial state
        let machine = build(&fixture);
        assert_eq!(
            machine.state(),
            fixture.expect.initialState,
            "{}: initial state",
            fixture.name
        );

        for (i, case) in fixture.expect.cases.iter().enumerate() {
            let mut machine = build(&fixture);
            setup(&mut machine, &case.setup);
            assert!(
                machine.can(&case.event),
                "{} case {i}: can({}) = false",
                fixture.name,
                case.event
            );
            machine
                .fire(&case.event)
                .unwrap_or_else(|e| panic!("{} case {i}: fire({}): {e}", fixture.name, case.event));
            assert_eq!(
                machine.state(),
                case.to.as_deref().unwrap(),
                "{} case {i}: state",
                fixture.name
            );
        }

        for (i, case) in fixture.expect.invalid.iter().enumerate() {
            let mut machine = build(&fixture);
            setup(&mut machine, &case.setup);
            let result = machine.fire(&case.event);
            assert!(
                result.is_err(),
                "{} invalid {i}: fire({}) succeeded",
                fixture.name,
                case.event
            );
            assert_eq!(
                machine.state(),
                case.state.as_deref().unwrap(),
                "{} invalid {i}: state unchanged",
                fixture.name
            );
            if case.event == "nonexistent" {
                assert!(
                    machine.cannot(&case.event),
                    "{} invalid {i}: cannot(nonexistent) = false",
                    fixture.name
                );
            }
        }
    }
}

#[test]
fn transitions_sorted() {
    let spec = Spec {
        init: "a".into(),
        transitions: vec![
            Transition { name: "zeta".into(), from: FromSpec::One("a".into()), to: "b".into() },
            Transition { name: "alpha".into(), from: FromSpec::One("a".into()), to: "c".into() },
            Transition { name: "mid".into(), from: FromSpec::One("*".into()), to: "a".into() },
        ],
    };
    let machine = Machine::new(&spec).unwrap();
    assert_eq!(machine.transitions(), vec!["alpha", "mid", "zeta"]);
}

#[test]
fn invalid_spec() {
    let bad_init = Spec { init: "".into(), transitions: vec![] };
    assert!(Machine::new(&bad_init).is_err());

    let bad_to = Spec {
        init: "a".into(),
        transitions: vec![Transition {
            name: "x".into(),
            from: FromSpec::One("a".into()),
            to: "".into(),
        }],
    };
    assert!(Machine::new(&bad_to).is_err());
}