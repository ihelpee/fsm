//! `ihelpee-fsm` is the Rust implementation of the fsm state machine.
//!
//! It reads the language-neutral specification (spec/) and passes the
//! contract tests (contracts/). Contract v2 is documented in contracts/README.md.

use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// One entry of the machine specification.
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct Transition {
    pub name: String,
    /// A single state or a list of states. "*" means any state.
    /// When omitted, the transition applies from any state (wildcard).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<FromSpec>,
    /// Destination state. "*" (or omitted) means the current state: a no-op
    /// transition that runs the lifecycle but never changes state.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
}

/// The `from` field: one state or a list of states.
#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(untagged)]
pub enum FromSpec {
    One(String),
    Many(Vec<String>),
}

/// Lifecycle context handed to every hook.
#[derive(Debug, Clone)]
pub struct Lifecycle<'a> {
    pub event: &'a str,
    pub from: &'a str,
    pub to: &'a str,
    pub transition: &'a str,
}

/// A lifecycle hook. Returning `Some(false)` halts the transition.
pub type Hook<'a> = Box<dyn Fn(&Lifecycle) -> Option<bool> + 'a>;

/// The machine specification.
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct Spec {
    /// Initial state name, or an object `{ name?, from?, to? }` describing a
    /// custom init transition fired at construction (mirrors the TypeScript
    /// core's `init` option; contract v2, TS parity).
    pub init: InitSpec,
    pub transitions: Vec<Transition>,
    /// callbacks: family -> target -> event or list of events
    #[serde(default)]
    pub callbacks: BTreeMap<String, BTreeMap<String, Vec<String>>>,
    #[serde(default)]
    pub data: BTreeMap<String, serde_json::Value>,
}

/// The `init` field: a plain state name, or an object describing a custom
/// init transition (TypeScript parity: `{ name, from?, to? }`).
#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(untagged)]
pub enum InitSpec {
    Name(String),
    Transition {
        /// Init transition name (defaults to "init").
        name: Option<String>,
        /// State to fire from (defaults to "none").
        from: Option<String>,
        /// Destination state (the resulting initial state).
        to: Option<String>,
    },
}

/// Error returned when firing an event unavailable in the current state.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InvalidTransition {
    pub event: String,
    pub from: String,
}

impl std::fmt::Display for InvalidTransition {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "transition is invalid in current state: {} from {}",
            self.event, self.from
        )
    }
}

impl std::error::Error for InvalidTransition {}

/// A finite state machine.
pub struct Machine {
    state: String,
    data: BTreeMap<String, serde_json::Value>,
    hooks: BTreeMap<String, Vec<Hook<'static>>>,
    states: BTreeSet<String>,
    /// map[state][event] = destination
    map: BTreeMap<String, BTreeMap<String, String>>,
    /// wildcard event -> destination
    wildcard: BTreeMap<String, String>,
}

const WILD: &str = "*";

/// Camelizes a label the same way the TypeScript core does: splits on `_`
/// and `-`, lowercases the first word and capitalizes the rest (single-word
/// labels starting lowercase are untouched).
fn camelize(label: &str) -> String {
    if label.is_empty() {
        return String::new();
    }
    let words: Vec<&str> = label.split(['_', '-']).collect();
    if words.len() == 1 {
        let first = words[0].chars().next().unwrap();
        if first.is_lowercase() {
            return label.to_string();
        }
    }
    let mut result = words[0].to_lowercase();
    for word in &words[1..] {
        let mut chars = word.chars();
        if let Some(first) = chars.next() {
            result.push_str(&first.to_uppercase().to_string());
            result.push_str(&chars.as_str().to_lowercase());
        }
    }
    result
}

/// Builds a camelized hook id by prepending a prefix, e.g. `hook_id("onBefore", "open")`
/// -> `onBeforeOpen`, `hook_id("on", "do_with_dash")` -> `onDoWithDash`.
fn hook_id(prefix: &str, label: &str) -> String {
    let camel = camelize(label);
    let mut chars = camel.chars();
    match chars.next() {
        Some(first) => format!("{}{}{}", prefix, first.to_uppercase().collect::<String>(), chars.as_str()),
        None => prefix.to_string(),
    }
}

impl Machine {
    /// Builds a Machine from a specification.
    pub fn new(spec: &Spec) -> Result<Machine, String> {
        let mut m = Machine {
            state: String::new(),
            data: spec.data.clone(),
            hooks: BTreeMap::new(),
            states: BTreeSet::new(),
            map: BTreeMap::new(),
            wildcard: BTreeMap::new(),
        };
        match &spec.init {
            InitSpec::Name(name) => {
                if name.is_empty() {
                    return Err("fsm: init state is required".into());
                }
                m.add_state(name);
                m.state = name.clone();
                m.register_callbacks(&spec.callbacks)?;
                // implicit init transition: hooks registered for "init" only
                m.run_lifecycle("init", name, name);
            }
            InitSpec::Transition { name, from, to } => {
                // custom init transition (TypeScript parity): fires at
                // construction with the given name, from `from` (default
                // "none") to `to` (required).
                let name = name.clone().unwrap_or_else(|| "init".to_string());
                let from = from.clone().unwrap_or_else(|| "none".to_string());
                let to = match to.as_deref() {
                    Some(t) if !t.is_empty() => t.to_string(),
                    _ => return Err(format!("fsm: init transition {}: to state is required", name)),
                };
                m.add_state(&from);
                m.map.entry(from.clone()).or_default().insert(name.clone(), to.clone());
                m.state = from.clone();
                m.register_callbacks(&spec.callbacks)?;
                m.run_lifecycle(&name, &from, &to);
            }
        }
        for t in &spec.transitions {
            // a missing `to` means the current state (no-op), mirroring the
            // TypeScript core (`transition.to || wildcard`); an explicit
            // empty string is still a specification error.
            let to = match &t.to {
                Some(s) if s.is_empty() => {
                    return Err(format!("fsm: transition {}: to state is required", t.name));
                }
                Some(s) => s.clone(),
                None => WILD.to_string(),
            };
            // a missing `from` means any state (wildcard)
            let froms: Vec<String> = match &t.from {
                None => vec![WILD.to_string()],
                Some(FromSpec::One(s)) => vec![s.clone()],
                Some(FromSpec::Many(v)) => {
                    if v.is_empty() {
                        return Err(format!("fsm: transition {}: from list is empty", t.name));
                    }
                    v.clone()
                }
            };
            for from in froms {
                if from != WILD {
                    m.add_state(&from);
                }
                // destination states are declared at construction too
                // (TypeScript parity: addState(to) while mapping)
                if to != WILD {
                    m.add_state(&to);
                }
                if from == WILD {
                    m.wildcard.insert(t.name.clone(), to.clone());
                } else {
                    m.map.entry(from).or_default().insert(t.name.clone(), to.clone());
                }
            }
        }
        Ok(m)
    }

    fn add_state(&mut self, name: &str) {
        self.states.insert(name.to_string());
    }

    /// Translates the callbacks JSON into the fixed lifecycle queue
    /// (contract v2, see contracts/README.md).
    fn register_callbacks(&mut self, callbacks: &BTreeMap<String, BTreeMap<String, Vec<String>>>) -> Result<(), String> {
        let events_of = |targets: &BTreeMap<String, Vec<String>>| -> Vec<String> {
            let mut set: BTreeSet<String> = BTreeSet::new();
            for list in targets.values() {
                for e in list {
                    set.insert(e.clone());
                }
            }
            set.into_iter().collect()
        };
        let states_of = |targets: &BTreeMap<String, Vec<String>>| -> Vec<String> {
            targets.keys().filter(|s| s.as_str() != WILD).cloned().collect()
        };
        let has_wildcard = |targets: &BTreeMap<String, Vec<String>>| targets.contains_key(WILD);

        fn noop() -> Hook<'static> {
            Box::new(|_| None)
        }

        for (family, targets) in callbacks {
            let events = events_of(targets);
            match family.as_str() {
                "onBeforeTransition" => {
                    if has_wildcard(targets) || !events.is_empty() {
                        self.hooks.entry("onBeforeTransition".into()).or_default().push(noop());
                    }
                }
                "onBefore" => {
                    for e in &events {
                        let id = hook_id("onBefore", e);
                        self.hooks.entry(id).or_default().push(noop());
                    }
                }
                "onLeaveState" => {
                    self.hooks.entry("onLeaveState".into()).or_default().push(noop());
                }
                "onLeave" => {
                    for s in states_of(targets) {
                        let id = hook_id("onLeave", &s);
                        self.hooks.entry(id).or_default().push(noop());
                    }
                }
                "onTransition" => {
                    self.hooks.entry("onTransition".into()).or_default().push(noop());
                }
                "onEnterState" => {
                    self.hooks.entry("onEnterState".into()).or_default().push(noop());
                }
                "onEnter" => {
                    for s in states_of(targets) {
                        let id = hook_id("onEnter", &s);
                        self.hooks.entry(id).or_default().push(noop());
                    }
                }
                "onState" => {
                    for s in states_of(targets) {
                        let id = hook_id("on", &s);
                        self.hooks.entry(id).or_default().push(noop());
                    }
                }
                "onAfterTransition" => {
                    self.hooks.entry("onAfterTransition".into()).or_default().push(noop());
                }
                "onAfter" => {
                    for e in &events {
                        let id = hook_id("onAfter", e);
                        self.hooks.entry(id).or_default().push(noop());
                    }
                }
                "on" => {
                    for e in &events {
                        let id = hook_id("on", e);
                        self.hooks.entry(id).or_default().push(noop());
                    }
                }
                other => return Err(format!("fsm: unknown callbacks family {}", other)),
            }
        }
        Ok(())
    }

    /// Registers an extra hook for a hook id (used by contract runners to
    /// log hook firing order). Hook ids are camelized: "onBeforeOpen".
    pub fn observe(&mut self, hook_id: &str, hook: Hook<'static>) {
        self.hooks.entry(hook_id.to_string()).or_default().push(hook);
    }

    /// Returns the current state.
    pub fn state(&self) -> &str {
        &self.state
    }

    /// Reports whether the current state equals the target.
    pub fn is(&self, target: &str) -> bool {
        self.state == target
    }

    /// Reports whether the current state is included in `targets`
    /// (TS parity: the TS core accepts `is(string)` OR `is(array)`;
    /// `is_any` is the list form. Probes: `is_any(&["A","B"])` = true
    /// with state 'A', `is_any(&["Z"])` = false). An empty slice
    /// matches nothing.
    pub fn is_any(&self, targets: &[&str]) -> bool {
        targets.contains(&self.state.as_str())
    }

    /// Returns a copy of the machine data.
    pub fn data(&self) -> BTreeMap<String, serde_json::Value> {
        self.data.clone()
    }

    /// Reports whether the event is available from the current state.
    pub fn can(&self, event: &str) -> bool {
        self.map.get(&self.state).map_or(false, |m| m.contains_key(event))
            || self.wildcard.contains_key(event)
    }

    /// The negation of `can`.
    pub fn cannot(&self, event: &str) -> bool {
        !self.can(event)
    }

    /// Runs the event.
    ///
    /// - `Err(InvalidTransition)` when the event is not available (state
    ///   unchanged);
    /// - `Ok(false)` when a hook halted the transition;
    /// - `Ok(true)` on success.
    pub fn fire(&mut self, event: &str) -> Result<bool, InvalidTransition> {
        let to = self
            .map
            .get(&self.state)
            .and_then(|m| m.get(event))
            .cloned()
            .or_else(|| self.wildcard.get(event).cloned());
        let to = match to {
            Some(to) => {
                // destination "*" (or omitted) resolves to the current state:
                // a no-op transition (TypeScript parity)
                if to == WILD {
                    self.state.clone()
                } else {
                    to
                }
            }
            None => {
                return Err(InvalidTransition {
                    event: event.to_string(),
                    from: self.state.clone(),
                })
            }
        };
        let from = self.state.clone();
        if self.run_lifecycle(event, &from, &to) {
            return Ok(false);
        }
        Ok(true)
    }

    /// Executes the fixed hook queue (contract v2). Returns true when a hook
    /// halted the transition. The state changes in the middle of the queue,
    /// exactly like the TypeScript core.
    fn run_lifecycle(&mut self, event: &str, from: &str, to: &str) -> bool {
        let changed = from != to;
        let event = event.to_string();
        let from = from.to_string();
        let to = to.to_string();

        let steps: Vec<(Option<String>, bool)> = vec![
            (Some(format!("onBeforeTransition")), false),
            (Some(hook_id("onBefore", &event)), false),
            (Some("onLeaveState".into()), true),
            (Some(hook_id("onLeave", &from)), true),
            (Some("onTransition".into()), false),
            (None, false), // doTransit
            (Some("onEnterState".into()), true),
            (Some(hook_id("onEnter", &to)), true),
            (Some(hook_id("on", &to)), true),
            (Some("onAfterTransition".into()), false),
            (Some(hook_id("onAfter", &event)), false),
            (Some(hook_id("on", &event)), false),
        ];

        for (id, only_when_changed) in steps {
            match id {
                None => {
                    if changed {
                        self.state = to.clone();
                        self.add_state(&to);
                    }
                }
                Some(id) => {
                    if only_when_changed && !changed {
                        continue;
                    }
                    if let Some(hooks) = self.hooks.get(&id) {
                        for hook in hooks {
                            let lc = Lifecycle {
                                event: &event,
                                from: &from,
                                to: &to,
                                transition: &event,
                            };
                            if hook(&lc) == Some(false) {
                                return true;
                            }
                        }
                    }
                }
            }
        }
        false
    }

    /// Returns the events available from the current state, sorted.
    pub fn transitions(&self) -> Vec<String> {
        let mut set: BTreeSet<String> = BTreeSet::new();
        if let Some(m) = self.map.get(&self.state) {
            for name in m.keys() {
                set.insert(name.clone());
            }
        }
        for name in self.wildcard.keys() {
            set.insert(name.clone());
        }
        set.into_iter().collect()
    }

    /// Returns every state known to the machine, sorted.
    pub fn all_states(&self) -> Vec<String> {
        self.states.iter().cloned().collect()
    }

    /// Returns every event declared, sorted.
    pub fn all_transitions(&self) -> Vec<String> {
        let mut set: BTreeSet<String> = BTreeSet::new();
        for m in self.map.values() {
            for name in m.keys() {
                set.insert(name.clone());
            }
        }
        for name in self.wildcard.keys() {
            set.insert(name.clone());
        }
        set.into_iter().collect()
    }
}