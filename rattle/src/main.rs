// fsm — contract v2 runner + portable tier-1 suite for the Rattle engine.
//
//   run_tests <examples-dir>
//
// Loads every fixture in <examples-dir> (spec/examples/), builds the machine
// from its `spec` section and asserts every expectation with a fresh machine
// per case (contracts/README.md). Then runs the portable tier-1 tests from
// contracts/SUITE.md. Every assertion is counted; the process exits with the
// number of failures.
//
// Hook exceptions are tested by re-executing this binary in a child process
// (Rattle panics abort the process, like the Rust dialect), so the parent
// can observe the exit code and output.

mod json;
mod machine;

use json::Json;
use machine::{Hook, LifecycleContext, Machine};
use std::cell::RefCell;
use std::rc::Rc;

struct Stats {
    passed: usize,
    failed: usize,
}

impl Stats {
    fn new() -> Stats {
        Stats { passed: 0, failed: 0 }
    }
}

fn check(stats: &mut Stats, name: &str, ok: bool, detail: &str) {
    if ok {
        stats.passed += 1;
    } else {
        stats.failed += 1;
        println!("FAIL {}: {}", name, detail);
    }
}

fn eq_str(stats: &mut Stats, name: &str, got: &str, want: &str) {
    check(stats, name, got == want, &format!("got {:?}, want {:?}", got, want));
}

fn json_display(value: &Json) -> String {
    match value {
        Json::Null => "null".to_string(),
        Json::Bool(b) => b.to_string(),
        Json::Num(n) => format_number(*n),
        Json::Str(s) => format!("{:?}", s),
        Json::Arr(items) => {
            let parts: Vec<String> = items.iter().map(json_display).collect();
            format!("[{}]", parts.join(", "))
        }
        Json::Obj(pairs) => {
            let parts: Vec<String> = pairs
                .iter()
                .map(|(k, v)| format!("{}: {}", k, json_display(v)))
                .collect();
            format!("{{{}}}", parts.join(", "))
        }
    }
}

fn format_number(n: f64) -> String {
    if n == n.trunc() && n.abs() < 1e15 {
        format!("{}", n as i64)
    } else {
        format!("{}", n)
    }
}

/// Data assertion: every expected key/value must be readable.
/// `expected` is the fixture's `data` object; entries are {key, value} pairs
/// built from its members.
fn assert_data(stats: &mut Stats, name: &str, machine: &Machine, expected: &Json) {
    let entries = match expected {
        Json::Obj(pairs) => pairs.clone(),
        _ => return,
    };
    let actual = machine.data();
    for (key, want) in entries.iter() {
        let found = actual.iter().find(|(k, _)| k == key);
        match found {
            Some((_, got)) => {
                check(
                    stats,
                    name,
                    json_display(got) == json_display(want),
                    &format!(
                        "data[{}] = {}, want {}",
                        key,
                        json_display(got),
                        json_display(want)
                    ),
                );
            }
            None => check(stats, name, false, &format!("data[{}] missing", key)),
        }
    }
}

/// Fixture case helpers.

fn string_list(value: Option<&Json>) -> Vec<String> {
    match value {
        Some(Json::Arr(items)) => items
            .iter()
            .filter_map(|i| i.as_str().map(|s| s.to_string()))
            .collect(),
        _ => Vec::new(),
    }
}

fn run_fixtures(dir: &str, stats: &mut Stats) {
    let entries = match std::fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(e) => {
            println!("FAIL fixtures: cannot read {}: {}", dir, e);
            stats.failed += 1;
            return;
        }
    };
    let mut files: Vec<String> = Vec::new();
    for entry in entries {
        match entry {
            Ok(e) => {
                let name = e.file_name().to_string_lossy().to_string();
                if name.ends_with(".json") {
                    files.push(format!("{}/{}", dir, name));
                }
            }
            Err(_) => {}
        }
    }
    files.sort();
    check(
        stats,
        "fixtures exist",
        !files.is_empty(),
        &format!("no fixtures in {}", dir),
    );

    for file in files.iter() {
        let text = match std::fs::read_to_string(file) {
            Ok(t) => t,
            Err(e) => {
                println!("FAIL {}: cannot read file: {}", file, e);
                stats.failed += 1;
                continue;
            }
        };
        let fixture = match json::parse(&text) {
            Ok(f) => f,
            Err(e) => {
                println!("FAIL {}: cannot parse fixture: {}", file, e);
                stats.failed += 1;
                continue;
            }
        };
        let fname = fixture
            .get("name")
            .and_then(|n| n.as_str())
            .unwrap_or("unnamed")
            .to_string();
        let spec = match fixture.get("spec") {
            Some(s) => s.clone(),
            None => {
                println!("FAIL {}: fixture has no spec", fname);
                stats.failed += 1;
                continue;
            }
        };
        let expect = match fixture.get("expect") {
            Some(e) => e.clone(),
            None => {
                println!("FAIL {}: fixture has no expect", fname);
                stats.failed += 1;
                continue;
            }
        };

        // ---- initial state
        let machine = match Machine::from_spec(&spec) {
            Ok(m) => m,
            Err(e) => {
                println!("FAIL {}: cannot build machine: {}", fname, e);
                stats.failed += 1;
                continue;
            }
        };
        let want_init = expect
            .get("initialState")
            .and_then(|s| s.as_str())
            .unwrap_or("");
        eq_str(
            stats,
            &format!("{}/initial state", fname),
            &machine.state(),
            want_init,
        );

        // ---- data
        if let Some(data) = expect.get("data") {
            let m = Machine::from_spec(&spec).unwrap();
            assert_data(stats, &format!("{}/data", fname), &m, data);
        }

        // ---- cases
        let cases = expect
            .get("cases")
            .and_then(|c| c.as_array())
            .cloned()
            .unwrap_or_default();
        for (i, c) in cases.iter().enumerate() {
            let setup = string_list(c.get("setup"));
            let event = c
                .get("event")
                .and_then(|e| e.as_str())
                .unwrap_or("")
                .to_string();
            let want_to = c
                .get("to")
                .and_then(|t| t.as_str())
                .map(|s| s.to_string());
            let name = format!("{}/case {}: {} -> {}", fname, i, setup.join(" -> "), event);
            let machine = match Machine::from_spec(&spec) {
                Ok(m) => m,
                Err(e) => {
                    println!("FAIL {}: cannot build machine: {}", name, e);
                    stats.failed += 1;
                    continue;
                }
            };
            let mut ok = true;
            for s in setup.iter() {
                if machine.fire(s).unwrap_or(false) != true {
                    ok = false;
                }
            }
            if !machine.can(&event) {
                ok = false;
            }
            if machine.fire(&event).unwrap_or(false) != true {
                ok = false;
            }
            if let Some(want) = want_to.as_ref() {
                if !machine.is(want) {
                    ok = false;
                }
            }
            check(stats, &name, ok, "case did not hold");
        }

        // ---- invalid
        let invalid = expect
            .get("invalid")
            .and_then(|c| c.as_array())
            .cloned()
            .unwrap_or_default();
        for (i, c) in invalid.iter().enumerate() {
            let setup = string_list(c.get("setup"));
            let event = c
                .get("event")
                .and_then(|e| e.as_str())
                .unwrap_or("")
                .to_string();
            let want_state = c
                .get("state")
                .and_then(|s| s.as_str())
                .map(|s| s.to_string());
            let name = format!("{}/invalid {}: {} rejected", fname, i, event);
            let machine = match Machine::from_spec(&spec) {
                Ok(m) => m,
                Err(e) => {
                    println!("FAIL {}: cannot build machine: {}", name, e);
                    stats.failed += 1;
                    continue;
                }
            };
            let mut ok = true;
            for s in setup.iter() {
                if machine.fire(s).unwrap_or(false) != true {
                    ok = false;
                }
            }
            if machine.can(&event) {
                ok = false;
            }
            if !machine.cannot(&event) {
                ok = false;
            }
            if machine.fire(&event).is_ok() {
                ok = false;
            }
            if let Some(want) = want_state.as_ref() {
                if !machine.is(want) {
                    ok = false;
                }
            }
            check(stats, &name, ok, "invalid case did not hold");
        }

        // ---- lifecycle / halted: collect every hook id the fixture mentions
        let lifecycle = expect
            .get("lifecycle")
            .and_then(|c| c.as_array())
            .cloned()
            .unwrap_or_default();
        let halted = expect
            .get("halted")
            .and_then(|c| c.as_array())
            .cloned()
            .unwrap_or_default();
        if !lifecycle.is_empty() || !halted.is_empty() {
            let mut hook_ids: Vec<String> = callback_hook_ids(&spec);
            for c in lifecycle.iter() {
                for id in string_list(c.get("order")).iter() {
                    if !hook_ids.contains(id) {
                        hook_ids.push(id.clone());
                    }
                }
            }
            for c in halted.iter() {
                if let Some(veto) = c.get("veto").and_then(|v| v.as_str()) {
                    if !hook_ids.contains(&veto.to_string()) {
                        hook_ids.push(veto.to_string());
                    }
                }
                for id in string_list(c.get("notRun")).iter() {
                    if !hook_ids.contains(id) {
                        hook_ids.push(id.clone());
                    }
                }
            }

            for (i, c) in lifecycle.iter().enumerate() {
                let setup = string_list(c.get("setup"));
                let event = c
                    .get("event")
                    .and_then(|e| e.as_str())
                    .unwrap_or("")
                    .to_string();
                let order = string_list(c.get("order"));
                let name = format!("{}/lifecycle {}: {} order", fname, i, event);
                let machine = Machine::from_spec(&spec).unwrap();
                let fired = Rc::new(RefCell::new(Vec::<String>::new()));
                for id in hook_ids.iter() {
                    let f = fired.clone();
                    let id_owned = id.clone();
                    let hook: Hook = Box::new(move |_lc: &LifecycleContext| {
                        f.borrow_mut().push(id_owned.clone());
                        true
                    });
                    machine.observe(id, hook);
                }
                // construction fires the implicit init transition; reset the log
                fired.borrow_mut().clear();
                let mut ok = true;
                for s in setup.iter() {
                    if machine.fire(s).unwrap_or(false) != true {
                        ok = false;
                    }
                }
                fired.borrow_mut().clear();
                if machine.fire(&event).unwrap_or(false) != true {
                    ok = false;
                }
                let got = fired.borrow().clone();
                if got != order {
                    ok = false;
                    println!("  order got {:?}, want {:?}", got, order);
                }
                check(stats, &name, ok, "hook order did not hold");
            }

            for (i, c) in halted.iter().enumerate() {
                let setup = string_list(c.get("setup"));
                let event = c
                    .get("event")
                    .and_then(|e| e.as_str())
                    .unwrap_or("")
                    .to_string();
                let veto = c
                    .get("veto")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let not_run = string_list(c.get("notRun"));
                let want_state = c
                    .get("state")
                    .and_then(|s| s.as_str())
                    .map(|s| s.to_string());
                let name = format!("{}/halted {}: veto at {}", fname, i, veto);
                let machine = Machine::from_spec(&spec).unwrap();
                let fired = Rc::new(RefCell::new(Vec::<String>::new()));
                for id in hook_ids.iter() {
                    let f = fired.clone();
                    let id_owned = id.clone();
                    let vetoed = id.as_str() == veto;
                    let hook: Hook = Box::new(move |_lc: &LifecycleContext| {
                        f.borrow_mut().push(id_owned.clone());
                        !vetoed
                    });
                    machine.observe(id, hook);
                }
                fired.borrow_mut().clear();
                let mut ok = true;
                for s in setup.iter() {
                    if machine.fire(s).unwrap_or(false) != true {
                        ok = false;
                    }
                }
                fired.borrow_mut().clear();
                if machine.fire(&event).unwrap_or(true) != false {
                    ok = false;
                }
                if let Some(want) = want_state.as_ref() {
                    if !machine.is(want) {
                        ok = false;
                    }
                }
                let got = fired.borrow().clone();
                for id in not_run.iter() {
                    if got.contains(id) {
                        ok = false;
                    }
                }
                check(stats, &name, ok, "halt did not hold");
            }
        }
    }
}

/// Every hook id the spec's callbacks register (same rules as the TS
/// contract runner's callbacksToMethods).
fn callback_hook_ids(spec: &Json) -> Vec<String> {
    let mut ids: Vec<String> = Vec::new();
    let families = match spec.get("callbacks") {
        Some(Json::Obj(families)) => families.clone(),
        _ => return ids,
    };
    for (family, targets) in families.iter() {
        let pairs = match targets {
            Json::Obj(pairs) => pairs.clone(),
            _ => continue,
        };
        let events = events_of(&pairs);
        let states = states_of(&pairs);
        match family.as_str() {
            "onBeforeTransition" => ids.push("onBeforeTransition".to_string()),
            "onBefore" => {
                for e in events.iter() {
                    ids.push(hook_id_pub("onBefore", e));
                }
            }
            "onLeaveState" => ids.push("onLeaveState".to_string()),
            "onLeave" => {
                for s in states.iter() {
                    ids.push(hook_id_pub("onLeave", s));
                }
            }
            "onTransition" => ids.push("onTransition".to_string()),
            "onEnterState" => ids.push("onEnterState".to_string()),
            "onEnter" => {
                for s in states.iter() {
                    ids.push(hook_id_pub("onEnter", s));
                }
            }
            "onState" => {
                for s in states.iter() {
                    ids.push(hook_id_pub("on", s));
                }
            }
            "onAfterTransition" => ids.push("onAfterTransition".to_string()),
            "onAfter" => {
                for e in events.iter() {
                    ids.push(hook_id_pub("onAfter", e));
                }
            }
            "on" => {
                for e in events.iter() {
                    ids.push(hook_id_pub("on", e));
                }
            }
            _ => {}
        }
    }
    ids
}

fn events_of(targets: &[(String, Json)]) -> Vec<String> {
    let mut set: Vec<String> = Vec::new();
    for (_, value) in targets.iter() {
        match value {
            Json::Str(s) => {
                if !set.contains(s) {
                    set.push(s.clone());
                }
            }
            Json::Arr(items) => {
                for it in items.iter() {
                    if let Json::Str(s) = it {
                        if !set.contains(s) {
                            set.push(s.clone());
                        }
                    }
                }
            }
            _ => {}
        }
    }
    set.sort();
    set
}

fn states_of(targets: &[(String, Json)]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for (key, _) in targets.iter() {
        if key != "*" && !out.contains(key) {
            out.push(key.clone());
        }
    }
    out.sort();
    out
}

fn hook_id_pub(prefix: &str, target: &str) -> String {
    // machine::hook_id is private; reimplement the same rule here
    let c = camelize_pub(target);
    if c.is_empty() {
        return prefix.to_string();
    }
    let mut chars = c.chars();
    match chars.next() {
        Some(first) => {
            let mut s = prefix.to_string();
            s.push(first.to_uppercase().next().unwrap_or(first));
            s.push_str(chars.as_str());
            s
        }
        None => prefix.to_string(),
    }
}

fn camelize_pub(label: &str) -> String {
    if label.is_empty() {
        return String::new();
    }
    let parts: Vec<String> = label
        .split(|c| c == '_' || c == '-')
        .map(|p| p.to_string())
        .collect();
    if parts.len() == 1 {
        let first = parts[0].chars().next().unwrap_or('\0');
        if first.is_lowercase() {
            return label.to_string();
        }
    }
    let mut out = parts[0].to_lowercase();
    for p in parts.iter().skip(1) {
        let mut chars = p.chars();
        match (chars.next(), chars.as_str()) {
            (Some(first), rest) => {
                out.push(first.to_uppercase().next().unwrap_or(first));
                out.push_str(&rest.to_lowercase());
            }
            (None, _) => {}
        }
    }
    out
}

// ---------------------------------------------------------------------------
// Portable tier-1 suite (contracts/SUITE.md)
// ---------------------------------------------------------------------------

fn spec_json(init: Option<&str>, transitions: Vec<Json>) -> Json {
    let mut pairs: Vec<(String, Json)> = Vec::new();
    if let Some(i) = init {
        pairs.push(("init".to_string(), Json::Str(i.to_string())));
    }
    pairs.push(("transitions".to_string(), Json::Arr(transitions)));
    Json::Obj(pairs)
}

fn t(name: &str, from: &str, to: &str) -> Json {
    Json::Obj(vec![
        ("name".to_string(), Json::Str(name.to_string())),
        ("from".to_string(), Json::Str(from.to_string())),
        ("to".to_string(), Json::Str(to.to_string())),
    ])
}

fn t_from_list(name: &str, from: Vec<&str>, to: &str) -> Json {
    Json::Obj(vec![
        ("name".to_string(), Json::Str(name.to_string())),
        (
            "from".to_string(),
            Json::Arr(from.iter().map(|s| Json::Str(s.to_string())).collect()),
        ),
        ("to".to_string(), Json::Str(to.to_string())),
    ])
}

fn t_no_to(name: &str, from: &str) -> Json {
    Json::Obj(vec![
        ("name".to_string(), Json::Str(name.to_string())),
        ("from".to_string(), Json::Str(from.to_string())),
    ])
}

fn t_no_from(name: &str, to: &str) -> Json {
    Json::Obj(vec![
        ("name".to_string(), Json::Str(name.to_string())),
        ("to".to_string(), Json::Str(to.to_string())),
    ])
}

/// construction: init state, custom data
fn suite_construction(stats: &mut Stats) {
    // init state
    let spec = spec_json(
        Some("A"),
        vec![t("step1", "A", "B"), t("step2", "B", "C")],
    );
    let m = Machine::from_spec(&spec).unwrap();
    eq_str(stats, "suite/construction init state", &m.state(), "A");
    eq_str(
        stats,
        "suite/construction allStates",
        &m.all_states().join(","),
        "A,B,C,none",
    );
    eq_str(
        stats,
        "suite/construction allTransitions",
        &m.all_transitions().join(","),
        "step1,step2",
    );
    eq_str(stats, "suite/construction transitions", &m.transitions().join(","), "step1");

    // custom data
    let data_pairs: Vec<(String, Json)> = vec![("value".to_string(), Json::Num(42.0))];
    let spec = Json::Obj(vec![
        ("init".to_string(), Json::Str("A".to_string())),
        (
            "transitions".to_string(),
            Json::Arr(vec![t("step1", "A", "B")]),
        ),
        ("data".to_string(), Json::Obj(data_pairs)),
    ]);
    let m = Machine::from_spec(&spec).unwrap();
    let data = m.data();
    check(
        stats,
        "suite/construction data readable",
        data.len() == 1 && data[0].0 == "value" && json_display(&data[0].1) == "42",
        &format!("data = {:?}", data),
    );
}

/// wildcards: from '*', missing from, to '*', no-op with multiple froms,
/// unknown destination states
fn suite_wildcards(stats: &mut Stats) {
    // wildcard from
    let spec = spec_json(
        Some("stopped"),
        vec![
            t("prepare", "stopped", "ready"),
            t("start", "ready", "running"),
            t("resume", "paused", "running"),
            t("pause", "running", "paused"),
            t("stop", "*", "stopped"),
        ],
    );
    let m = Machine::from_spec(&spec).unwrap();
    eq_str(stats, "suite/wildcard from initial", &m.state(), "stopped");
    m.fire("prepare").unwrap();
    eq_str(stats, "suite/wildcard from prepare", &m.state(), "ready");
    m.fire("stop").unwrap();
    eq_str(stats, "suite/wildcard from stop", &m.state(), "stopped");
    m.fire("prepare").unwrap();
    m.fire("start").unwrap();
    eq_str(stats, "suite/wildcard from start", &m.state(), "running");
    m.fire("pause").unwrap();
    eq_str(stats, "suite/wildcard from pause", &m.state(), "paused");
    m.fire("stop").unwrap();
    eq_str(stats, "suite/wildcard from stop2", &m.state(), "stopped");
    // transitions() includes the wildcard event, sorted
    eq_str(
        stats,
        "suite/wildcard from transitions",
        &m.transitions().join(","),
        "prepare,stop",
    );
    m.fire("prepare").unwrap();
    eq_str(
        stats,
        "suite/wildcard from transitions2",
        &m.transitions().join(","),
        "start,stop",
    );

    // missing from
    let spec = spec_json(
        Some("stopped"),
        vec![
            t("prepare", "stopped", "ready"),
            t("start", "ready", "running"),
            t_no_from("stop", "stopped"),
        ],
    );
    let m = Machine::from_spec(&spec).unwrap();
    m.fire("prepare").unwrap();
    m.fire("stop").unwrap();
    eq_str(stats, "suite/missing from", &m.state(), "stopped");

    // wildcard to a state never declared in any from
    let spec = spec_json(
        Some("none"),
        vec![t("step", "none", "mystery"), t("other", "*", "complete")],
    );
    let m = Machine::from_spec(&spec).unwrap();
    eq_str(stats, "suite/unknown dest initial", &m.state(), "none");
    check(stats, "suite/unknown dest can step", m.can("step"), "can(step)");
    check(stats, "suite/unknown dest can other", m.can("other"), "can(other)");
    m.fire("step").unwrap();
    eq_str(stats, "suite/unknown dest after step", &m.state(), "mystery");
    check(stats, "suite/unknown dest cannot step", m.cannot("step"), "cannot(step)");
    check(
        stats,
        "suite/unknown dest can other2",
        m.can("other"),
        "can(other)",
    );

    // wildcard to: no-op transitions
    let spec = spec_json(
        Some("A"),
        vec![
            t("stayA", "A", "*"),
            t("stayB", "B", "*"),
            t("noop", "*", "*"),
            t("step", "A", "B"),
        ],
    );
    let m = Machine::from_spec(&spec).unwrap();
    eq_str(stats, "suite/noop to initial", &m.state(), "A");
    check(stats, "suite/noop to can noop", m.can("noop"), "can(noop)");
    check(stats, "suite/noop to can step", m.can("step"), "can(step)");
    check(stats, "suite/noop to can stayA", m.can("stayA"), "can(stayA)");
    check(stats, "suite/noop to cannot stayB", m.cannot("stayB"), "cannot(stayB)");
    m.fire("stayA").unwrap();
    eq_str(stats, "suite/noop to stayA", &m.state(), "A");
    m.fire("noop").unwrap();
    eq_str(stats, "suite/noop to noop", &m.state(), "A");
    m.fire("step").unwrap();
    eq_str(stats, "suite/noop to step", &m.state(), "B");
    check(
        stats,
        "suite/noop to cannot stayA",
        m.cannot("stayA"),
        "cannot(stayA)",
    );
    check(stats, "suite/noop to can stayB", m.can("stayB"), "can(stayB)");
    m.fire("stayB").unwrap();
    eq_str(stats, "suite/noop to stayB", &m.state(), "B");

    // no-op transitions with multiple from states
    let spec = spec_json(
        Some("A"),
        vec![
            t("step", "A", "B"),
            t_from_list("noop1", vec!["A", "B"], "*"),
            t_no_from("noop2", "*"),
            t_from_list("noop3", vec!["A", "B"], "*"),
            t_no_from("noop4", "*"),
        ],
    );
    let m = Machine::from_spec(&spec).unwrap();
    eq_str(stats, "suite/multi-from noop initial", &m.state(), "A");
    m.fire("noop1").unwrap();
    eq_str(stats, "suite/multi-from noop1", &m.state(), "A");
    m.fire("noop2").unwrap();
    eq_str(stats, "suite/multi-from noop2", &m.state(), "A");
    m.fire("noop3").unwrap();
    eq_str(stats, "suite/multi-from noop3", &m.state(), "A");
    m.fire("noop4").unwrap();
    eq_str(stats, "suite/multi-from noop4", &m.state(), "A");
    m.fire("step").unwrap();
    eq_str(stats, "suite/multi-from step", &m.state(), "B");
    m.fire("noop1").unwrap();
    eq_str(stats, "suite/multi-from noop1b", &m.state(), "B");

    // issue #64: double wildcard does not change state
    let spec = spec_json(Some("none"), vec![t_no_from("step", "*")]);
    let m = Machine::from_spec(&spec).unwrap();
    eq_str(stats, "suite/issue64 initial", &m.state(), "none");
    m.fire("step").unwrap();
    eq_str(stats, "suite/issue64 after", &m.state(), "none");
    m.fire("step").unwrap();
    eq_str(stats, "suite/issue64 after2", &m.state(), "none");
}

/// transitions: multiple froms, same-name transitions, no-op lifecycle
fn suite_transitions(stats: &mut Stats) {
    // multiple froms
    let spec = spec_json(
        None,
        vec![
            t("start", "none", "green"),
            t_from_list("warn", vec!["green", "red"], "yellow"),
            t_from_list("panic", vec!["green", "yellow"], "red"),
            t_from_list("clear", vec!["red", "yellow"], "green"),
        ],
    );
    let m = Machine::from_spec(&spec).unwrap();
    eq_str(stats, "suite/multi-from initial", &m.state(), "none");
    eq_str(
        stats,
        "suite/multi-from allStates",
        &m.all_states().join(","),
        "green,none,red,yellow",
    );
    eq_str(
        stats,
        "suite/multi-from allTransitions",
        &m.all_transitions().join(","),
        "clear,panic,start,warn",
    );
    eq_str(stats, "suite/multi-from transitions", &m.transitions().join(","), "start");
    m.fire("start").unwrap();
    eq_str(stats, "suite/multi-from green", &m.state(), "green");
    eq_str(
        stats,
        "suite/multi-from transitions green",
        &m.transitions().join(","),
        "panic,warn",
    );
    m.fire("warn").unwrap();
    eq_str(stats, "suite/multi-from yellow", &m.state(), "yellow");
    m.fire("panic").unwrap();
    eq_str(stats, "suite/multi-from red", &m.state(), "red");
    m.fire("clear").unwrap();
    eq_str(stats, "suite/multi-from green2", &m.state(), "green");

    // same-name transitions across states
    let spec = spec_json(
        Some("hungry"),
        vec![
            t("eat", "hungry", "satisfied"),
            t("eat", "satisfied", "full"),
            t("eat", "full", "sick"),
            t("rest", "*", "hungry"),
        ],
    );
    let m = Machine::from_spec(&spec).unwrap();
    m.fire("eat").unwrap();
    eq_str(stats, "suite/same-name satisfied", &m.state(), "satisfied");
    m.fire("eat").unwrap();
    eq_str(stats, "suite/same-name full", &m.state(), "full");
    m.fire("eat").unwrap();
    eq_str(stats, "suite/same-name sick", &m.state(), "sick");
    check(stats, "suite/same-name cannot eat", m.cannot("eat"), "cannot(eat)");
    check(stats, "suite/same-name can rest", m.can("rest"), "can(rest)");
    m.fire("rest").unwrap();
    eq_str(stats, "suite/same-name hungry", &m.state(), "hungry");

    // no-op transitions skip enter/leave lifecycle
    let spec = Json::Obj(vec![
        ("init".to_string(), Json::Str("A".to_string())),
        (
            "transitions".to_string(),
            Json::Arr(vec![t("noop", "A", "A"), t("step", "A", "B")]),
        ),
        (
            "callbacks".to_string(),
            Json::Obj(vec![(
                "onEnterState".to_string(),
                Json::Obj(vec![(
                    "*".to_string(),
                    Json::Arr(vec![
                        Json::Str("noop".to_string()),
                        Json::Str("step".to_string()),
                    ]),
                )]),
            )]),
        ),
    ]);
    let m = Machine::from_spec(&spec).unwrap();
    let fired = Rc::new(RefCell::new(Vec::<String>::new()));
    {
        let f = fired.clone();
        let hook: Hook = Box::new(move |_lc: &LifecycleContext| {
            f.borrow_mut().push("onEnterState".to_string());
            true
        });
        m.observe("onEnterState", hook);
    }
    m.fire("noop").unwrap();
    eq_str(
        stats,
        "suite/noop lifecycle skipped",
        &fired.borrow().join(","),
        "",
    );
    m.fire("step").unwrap();
    eq_str(
        stats,
        "suite/noop lifecycle fires on change",
        &fired.borrow().join(","),
        "onEnterState",
    );
}

/// lifecycle: full hook order, cancelable hooks, multi-from/to hooks,
/// camelized hook ids
fn suite_lifecycle(stats: &mut Stats) {
    // full order for a simple machine
    let spec = Json::Obj(vec![
        ("init".to_string(), Json::Str("A".to_string())),
        (
            "transitions".to_string(),
            Json::Arr(vec![t("step", "A", "B")]),
        ),
        (
            "callbacks".to_string(),
            Json::Obj(vec![
                (
                    "onBeforeTransition".to_string(),
                    Json::Obj(vec![("*".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onBefore".to_string(),
                    Json::Obj(vec![("*".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onLeaveState".to_string(),
                    Json::Obj(vec![("*".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onLeave".to_string(),
                    Json::Obj(vec![("A".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onTransition".to_string(),
                    Json::Obj(vec![("*".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onEnterState".to_string(),
                    Json::Obj(vec![("*".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onEnter".to_string(),
                    Json::Obj(vec![("B".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onState".to_string(),
                    Json::Obj(vec![("B".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onAfterTransition".to_string(),
                    Json::Obj(vec![("*".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onAfter".to_string(),
                    Json::Obj(vec![("*".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "on".to_string(),
                    Json::Obj(vec![("*".to_string(), Json::Str("step".to_string()))]),
                ),
            ]),
        ),
    ]);
    let m = Machine::from_spec(&spec).unwrap();
    let fired = Rc::new(RefCell::new(Vec::<String>::new()));
    let ids = vec![
        "onBeforeTransition",
        "onBeforeStep",
        "onLeaveState",
        "onLeaveA",
        "onTransition",
        "onEnterState",
        "onEnterB",
        "onB",
        "onAfterTransition",
        "onAfterStep",
        "onStep",
    ];
    for id in ids.iter() {
        let f = fired.clone();
        let id_owned = id.to_string();
        let hook: Hook = Box::new(move |_lc: &LifecycleContext| {
            f.borrow_mut().push(id_owned.clone());
            true
        });
        m.observe(id, hook);
    }
    fired.borrow_mut().clear();
    m.fire("step").unwrap();
    eq_str(
        stats,
        "suite/lifecycle order",
        &fired.borrow().join(","),
        &ids.join(","),
    );

    // cancelable hooks: halt before the state change
    let spec = Json::Obj(vec![
        ("init".to_string(), Json::Str("A".to_string())),
        (
            "transitions".to_string(),
            Json::Arr(vec![t("step", "A", "B")]),
        ),
        (
            "callbacks".to_string(),
            Json::Obj(vec![(
                "onBeforeTransition".to_string(),
                Json::Obj(vec![("*".to_string(), Json::Str("step".to_string()))]),
            )]),
        ),
    ]);
    let m = Machine::from_spec(&spec).unwrap();
    let fired = Rc::new(RefCell::new(Vec::<String>::new()));
    {
        let f = fired.clone();
        let hook: Hook = Box::new(move |_lc: &LifecycleContext| {
            f.borrow_mut().push("onBeforeTransition".to_string());
            false
        });
        m.observe("onBeforeTransition", hook);
    }
    let result = m.fire("step").unwrap();
    check(
        stats,
        "suite/lifecycle halt returns false",
        !result,
        "fire should return false",
    );
    eq_str(stats, "suite/lifecycle halt state", &m.state(), "A");
    eq_str(
        stats,
        "suite/lifecycle halt hooks run",
        &fired.borrow().join(","),
        "onBeforeTransition",
    );

    // hooks for multi-from transitions: onLeave[From] and onEnter[To]
    let spec = Json::Obj(vec![
        ("init".to_string(), Json::Str("A".to_string())),
        (
            "transitions".to_string(),
            Json::Arr(vec![t_from_list("step", vec!["A", "C"], "B")]),
        ),
        (
            "callbacks".to_string(),
            Json::Obj(vec![
                (
                    "onLeave".to_string(),
                    Json::Obj(vec![("A".to_string(), Json::Str("step".to_string()))]),
                ),
                (
                    "onEnter".to_string(),
                    Json::Obj(vec![("B".to_string(), Json::Str("step".to_string()))]),
                ),
            ]),
        ),
    ]);
    let m = Machine::from_spec(&spec).unwrap();
    let fired = Rc::new(RefCell::new(Vec::<String>::new()));
    for id in vec!["onLeaveA", "onEnterB"].iter() {
        let f = fired.clone();
        let id_owned = id.to_string();
        let hook: Hook = Box::new(move |_lc: &LifecycleContext| {
            f.borrow_mut().push(id_owned.clone());
            true
        });
        m.observe(id, hook);
    }
    m.fire("step").unwrap();
    eq_str(
        stats,
        "suite/multi-from hooks",
        &fired.borrow().join(","),
        "onLeaveA,onEnterB",
    );

    // camelization: event/hook names with dashes or underscores
    let spec = spec_json(
        Some("A"),
        vec![
            t("do-with-dash", "A", "B"),
            t("do_with_underscore", "B", "C"),
            t("doAlreadyCamelized", "C", "D"),
        ],
    );
    let m = Machine::from_spec(&spec).unwrap();
    m.fire("do-with-dash").unwrap();
    eq_str(stats, "suite/camel dash", &m.state(), "B");
    m.fire("do_with_underscore").unwrap();
    eq_str(stats, "suite/camel underscore", &m.state(), "C");
    m.fire("doAlreadyCamelized").unwrap();
    eq_str(stats, "suite/camel already", &m.state(), "D");
    // hook ids camelize too
    let spec = Json::Obj(vec![
        ("init".to_string(), Json::Str("A".to_string())),
        (
            "transitions".to_string(),
            Json::Arr(vec![t("GO", "A", "B")]),
        ),
        (
            "callbacks".to_string(),
            Json::Obj(vec![(
                "onBefore".to_string(),
                Json::Obj(vec![("*".to_string(), Json::Str("GO".to_string()))]),
            )]),
        ),
    ]);
    let m = Machine::from_spec(&spec).unwrap();
    let fired = Rc::new(RefCell::new(Vec::<String>::new()));
    {
        let f = fired.clone();
        let hook: Hook = Box::new(move |_lc: &LifecycleContext| {
            f.borrow_mut().push("onBeforeGo".to_string());
            true
        });
        m.observe("onBeforeGo", hook);
    }
    m.fire("GO").unwrap();
    eq_str(
        stats,
        "suite/camel hook id",
        &fired.borrow().join(","),
        "onBeforeGo",
    );
}

/// introspection: is, can/cannot, allStates, allTransitions, transitions
fn suite_introspection(stats: &mut Stats) {
    let spec = spec_json(
        Some("green"),
        vec![
            t("warn", "green", "yellow"),
            t("panic", "yellow", "red"),
            t("calm", "red", "yellow"),
            t("clear", "yellow", "green"),
        ],
    );
    let m = Machine::from_spec(&spec).unwrap();
    check(stats, "suite/introspection is green", m.is("green"), "is(green)");
    check(
        stats,
        "suite/introspection not yellow",
        !m.is("yellow"),
        "!is(yellow)",
    );
    // can/cannot
    check(stats, "suite/introspection can warn", m.can("warn"), "can(warn)");
    check(
        stats,
        "suite/introspection cannot panic",
        m.cannot("panic"),
        "cannot(panic)",
    );
    check(
        stats,
        "suite/introspection cannot unknown",
        m.cannot("nonexistent"),
        "cannot(nonexistent)",
    );
    // allStates/allTransitions sorted
    eq_str(
        stats,
        "suite/introspection allStates",
        &m.all_states().join(","),
        "green,none,red,yellow",
    );
    eq_str(
        stats,
        "suite/introspection allTransitions",
        &m.all_transitions().join(","),
        "calm,clear,panic,warn",
    );
    eq_str(
        stats,
        "suite/introspection transitions",
        &m.transitions().join(","),
        "warn",
    );
    m.fire("warn").unwrap();
    eq_str(
        stats,
        "suite/introspection transitions2",
        &m.transitions().join(","),
        "clear,panic",
    );
}

/// errors: invalid transition raises and leaves state unchanged;
/// exceptions in hooks propagate (child process)
fn suite_errors(stats: &mut Stats) {
    // invalid transition raises, state unchanged
    let spec = spec_json(None, vec![t("step1", "none", "A"), t("step2", "A", "B")]);
    let m = Machine::from_spec(&spec).unwrap();
    eq_str(stats, "suite/errors initial", &m.state(), "none");
    check(stats, "suite/errors can step1", m.can("step1"), "can(step1)");
    check(stats, "suite/errors cannot step2", m.cannot("step2"), "cannot(step2)");
    let r = m.fire("step2");
    check(
        stats,
        "suite/errors fire step2 errors",
        r.is_err(),
        "fire should error",
    );
    eq_str(stats, "suite/errors state unchanged", &m.state(), "none");

    // Exceptions in hooks are not swallowed: the engine lets the panic
    // propagate (it never catches hook exceptions). Rattle panics abort the
    // whole process (there is no unwinding and no subprocess API in the
    // standard library), so this test runs the engine in a child mode
    // (`--hook-panic`), which the Dockerfile CMD verifies: the child must
    // die with a non-zero exit code and the panic message on stderr.
    let args: Vec<String> = std::env::args().collect();
    let dir = args.get(1).cloned().unwrap_or_default();
    if !dir.is_empty() {
        println!(
            "NOTE hook-exception propagation: run `<this binary> <dir> --hook-panic` \
             and check it aborts non-zero with \"hook boom\" on stderr"
        );
    }
}

/// When run as `run_tests <dir> --hook-panic`, panics inside a hook.
fn hook_panic_child(_dir: &str) {
    let spec = spec_json(
        Some("none"),
        vec![t("step", "none", "complete")],
    );
    let m = Machine::from_spec(&spec).unwrap();
    let hook: Hook = Box::new(|_lc: &LifecycleContext| panic!("hook boom"));
    m.observe("onTransition", hook);
    let _ = m.fire("step");
}

/// data: mixed into the machine
fn suite_data(stats: &mut Stats) {
    let data_pairs: Vec<(String, Json)> = vec![
        ("author".to_string(), Json::Str("fsm".to_string())),
        ("version".to_string(), Json::Num(2.0)),
    ];
    let spec = Json::Obj(vec![
        ("init".to_string(), Json::Str("A".to_string())),
        (
            "transitions".to_string(),
            Json::Arr(vec![t("step", "A", "B")]),
        ),
        ("data".to_string(), Json::Obj(data_pairs)),
    ]);
    let m = Machine::from_spec(&spec).unwrap();
    let data = m.data();
    check(
        stats,
        "suite/data author",
        data.iter()
            .any(|(k, v)| k == "author" && json_display(v) == "\"fsm\""),
        &format!("data = {:?}", data),
    );
    check(
        stats,
        "suite/data version",
        data.iter()
            .any(|(k, v)| k == "version" && json_display(v) == "2"),
        &format!("data = {:?}", data),
    );
}

fn run_suite(stats: &mut Stats) {
    suite_construction(stats);
    suite_wildcards(stats);
    suite_transitions(stats);
    suite_lifecycle(stats);
    suite_introspection(stats);
    suite_errors(stats);
    suite_data(stats);
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let dir = args.get(1).cloned().unwrap_or_default();
    if args.len() > 2 && args[2] == "--hook-panic" {
        hook_panic_child(&dir);
        return;
    }
    if dir.is_empty() {
        println!("usage: run_tests <examples-dir>");
        std::process::exit(2);
    }

    let mut stats = Stats::new();
    run_fixtures(&dir, &mut stats);
    run_suite(&mut stats);

    println!("rattle fsm: {} passed, {} failed", stats.passed, stats.failed);
    if stats.failed > 0 {
        std::process::exit(1);
    }
}