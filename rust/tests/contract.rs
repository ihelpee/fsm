//! Contract v2 runner: reads spec/examples/*.json and asserts the shared
//! behaviour documented in contracts/README.md.

use ihelpee_fsm::{FromSpec, Hook, InitSpec, Machine, Spec, Transition};
use std::collections::BTreeMap;
use std::fs;
use std::panic;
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
    #[serde(default)]
    callbacks: BTreeMap<String, BTreeMap<String, serde_json::Value>>,
    #[serde(default)]
    data: BTreeMap<String, serde_json::Value>,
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
struct LifecycleCase {
    setup: Vec<String>,
    event: String,
    order: Vec<String>,
}

#[derive(serde::Deserialize)]
struct HaltedCase {
    setup: Vec<String>,
    event: String,
    state: String,
    veto: String,
    #[serde(rename = "notRun")]
    not_run: Vec<String>,
}

#[derive(serde::Deserialize)]
struct ExceptionCase {
    setup: Vec<String>,
    event: String,
    hook: String,
    state: String,
}

#[derive(serde::Deserialize)]
struct FixtureExpect {
    #[serde(rename = "initialState")]
    initial_state: String,
    #[serde(default)]
    data: Option<BTreeMap<String, serde_json::Value>>,
    #[serde(default)]
    cases: Vec<Case>,
    #[serde(default)]
    invalid: Vec<Case>,
    #[serde(default)]
    lifecycle: Vec<LifecycleCase>,
    #[serde(default, rename = "halted")]
    halted_cases: Vec<HaltedCase>,
    #[serde(default)]
    exceptions: Vec<ExceptionCase>,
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

/// Collects every hook id the fixture references (lifecycle order + halted).
fn all_hook_ids(fixture: &Fixture) -> Vec<String> {
    let mut set: std::collections::BTreeSet<String> = Default::default();
    for c in &fixture.expect.lifecycle {
        for id in &c.order {
            set.insert(id.clone());
        }
    }
    for c in &fixture.expect.halted_cases {
        set.insert(c.veto.clone());
        for id in &c.not_run {
            set.insert(id.clone());
        }
    }
    set.into_iter().collect()
}

fn build(fixture: &Fixture) -> Machine {
    let transitions: Vec<Transition> = fixture
        .spec
        .transitions
        .iter()
        .map(|t| Transition {
            name: t.name.clone(),
            from: Some(to_from_spec(&t.from)),
            to: Some(t.to.clone()),
        })
        .collect();

    // normalize callbacks: target -> list of events (string or array)
    let mut callbacks: BTreeMap<String, BTreeMap<String, Vec<String>>> = BTreeMap::new();
    for (family, targets) in &fixture.spec.callbacks {
        let mut normalized: BTreeMap<String, Vec<String>> = BTreeMap::new();
        for (target, value) in targets {
            let events: Vec<String> = match value {
                serde_json::Value::String(s) => vec![s.clone()],
                serde_json::Value::Array(items) => items
                    .iter()
                    .map(|v| v.as_str().expect("callback events must be strings").to_string())
                    .collect(),
                other => panic!("unsupported callback value: {}", other),
            };
            normalized.insert(target.clone(), events);
        }
        callbacks.insert(family.clone(), normalized);
    }

    let spec = Spec {
        init: InitSpec::Name(fixture.spec.init.clone()),
        transitions,
        callbacks,
        data: fixture.spec.data.clone(),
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
        let name = fixture.name.clone();

        // initial state
        let machine = build(&fixture);
        assert_eq!(machine.state(), fixture.expect.initial_state, "{name}: initial state");

        // data
        if let Some(expected) = &fixture.expect.data {
            let machine = build(&fixture);
            let got = machine.data();
            for (k, v) in expected {
                assert_eq!(got.get(k), Some(v), "{name}: data[{k}]");
            }
        }

        for (i, case) in fixture.expect.cases.iter().enumerate() {
            let mut machine = build(&fixture);
            setup(&mut machine, &case.setup);
            assert!(machine.can(&case.event), "{name} case {i}: can({}) is false", case.event);
            machine
                .fire(&case.event)
                .unwrap_or_else(|e| panic!("{name} case {i}: fire({}): {e}", case.event));
            assert_eq!(machine.state(), case.to.as_deref().unwrap(), "{name} case {i}: state");
        }

        for (i, case) in fixture.expect.invalid.iter().enumerate() {
            let mut machine = build(&fixture);
            setup(&mut machine, &case.setup);
            assert!(
                machine.fire(&case.event).is_err(),
                "{name} invalid {i}: fire({}) succeeded",
                case.event
            );
            assert_eq!(machine.state(), case.state.as_deref().unwrap(), "{name} invalid {i}: state unchanged");
            if case.event == "nonexistent" {
                assert!(machine.cannot(&case.event), "{name} invalid {i}: cannot(nonexistent)");
            }
        }

        // Issue #17: exceptions raised inside lifecycle hooks propagate to
        // the caller (not swallowed). In Rust a panicking hook unwinds
        // through fire() (see hook_panic_propagates_and_leaves_state_untouched
        // in suite.rs). Before the state-change step the state is unchanged;
        // after it, the state has already changed. The hook is registered
        // after construction because the implicit init transition already
        // ran inside Machine::new.
        for (i, case) in fixture.expect.exceptions.iter().enumerate() {
            let mut machine = build(&fixture);
            let hook: Hook = Box::new(|_| panic!("boom"));
            machine.observe(&case.hook, hook);
            setup(&mut machine, &case.setup);
            let result = panic::catch_unwind(panic::AssertUnwindSafe(|| machine.fire(&case.event)));
            assert!(
                result.is_err(),
                "{name} exception {i}: fire({}) must propagate the hook panic",
                case.event
            );
            let payload = result.unwrap_err();
            let msg = payload
                .downcast_ref::<&str>()
                .map(|s| s.to_string())
                .or_else(|| payload.downcast_ref::<String>().cloned())
                .unwrap_or_default();
            assert_eq!(msg, "boom", "{name} exception {i}: panic payload");
            assert_eq!(
                machine.state(),
                case.state,
                "{name} exception {i}: state after propagated exception"
            );
        }

        if !fixture.expect.lifecycle.is_empty() || !fixture.expect.halted_cases.is_empty() {
            let ids = all_hook_ids(&fixture);

            for (i, case) in fixture.expect.lifecycle.iter().enumerate() {
                let mut machine = build(&fixture);
                let fired = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
                for id in &ids {
                    let id_hook = id.clone();
                    let fired = std::rc::Rc::clone(&fired);
                    let hook: Hook = Box::new(move |_| {
                        fired.borrow_mut().push(id_hook.clone());
                        None
                    });
                    machine.observe(id, hook);
                }
                setup(&mut machine, &case.setup);
                fired.borrow_mut().clear();
                machine
                    .fire(&case.event)
                    .unwrap_or_else(|e| panic!("{name} lifecycle {i}: {e}"));
                assert_eq!(*fired.borrow(), case.order, "{name} lifecycle {i}: hook order");
            }

            for (i, case) in fixture.expect.halted_cases.iter().enumerate() {
                let mut machine = build(&fixture);
                let fired = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
                for id in &ids {
                    let id_hook = id.clone();
                    let veto = case.veto.clone();
                    let fired = std::rc::Rc::clone(&fired);
                    let hook: Hook = Box::new(move |_| {
                        fired.borrow_mut().push(id_hook.clone());
                        if id_hook == veto {
                            Some(false)
                        } else {
                            None
                        }
                    });
                    machine.observe(id, hook);
                }
                setup(&mut machine, &case.setup);
                fired.borrow_mut().clear();
                let result = machine
                    .fire(&case.event)
                    .unwrap_or_else(|e| panic!("{name} halted {i}: {e}"));
                assert!(!result, "{name} halted {i}: fire returned true, want halted");
                assert_eq!(machine.state(), case.state, "{name} halted {i}: state");
                for id in &case.not_run {
                    assert!(
                        !fired.borrow().contains(id),
                        "{name} halted {i}: hook {id} ran despite veto"
                    );
                }
            }
        }
    }
}

#[test]
fn transitions_sorted() {
    let spec = Spec {
        init: InitSpec::Name("a".into()),
        transitions: vec![
            Transition { name: "zeta".into(), from: Some(FromSpec::One("a".into())), to: Some("b".into()) },
            Transition { name: "alpha".into(), from: Some(FromSpec::One("a".into())), to: Some("c".into()) },
            Transition { name: "mid".into(), from: Some(FromSpec::One("*".into())), to: Some("a".into()) },
        ],
        callbacks: BTreeMap::new(),
        data: BTreeMap::new(),
    };
    let machine = Machine::new(&spec).unwrap();
    assert_eq!(machine.transitions(), vec!["alpha", "mid", "zeta"]);
}

#[test]
fn invalid_spec() {
    let bad_init = Spec { init: InitSpec::Name("".into()), transitions: vec![], callbacks: BTreeMap::new(), data: BTreeMap::new() };
    assert!(Machine::new(&bad_init).is_err());

    let bad_to = Spec {
        init: InitSpec::Name("a".into()),
        transitions: vec![Transition {
            name: "x".into(),
            from: Some(FromSpec::One("a".into())),
            to: Some("".into()),
        }],
        callbacks: BTreeMap::new(),
        data: BTreeMap::new(),
    };
    assert!(Machine::new(&bad_to).is_err());

    // custom init transition without a destination
    let bad_custom_init = Spec {
        init: InitSpec::Transition { name: Some("boot".into()), from: None, to: None },
        transitions: vec![],
        callbacks: BTreeMap::new(),
        data: BTreeMap::new(),
    };
    assert!(Machine::new(&bad_custom_init).is_err());
}
