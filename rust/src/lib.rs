//! `ihelpee-fsm` is the Rust implementation of the fsm state machine.
//!
//! It reads the language-neutral specification (spec/) and passes the
//! contract tests (contracts/). Contract v1 is documented in contracts/README.md.

use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// One entry of the machine specification.
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct Transition {
    pub name: String,
    /// A single state or a list of states. "*" means any state.
    pub from: FromSpec,
    pub to: String,
}

/// The `from` field: one state or a list of states.
#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(untagged)]
pub enum FromSpec {
    One(String),
    Many(Vec<String>),
}

/// The machine specification.
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct Spec {
    pub init: String,
    pub transitions: Vec<Transition>,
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
    /// map[state][event] = destination
    map: BTreeMap<String, BTreeMap<String, String>>,
    /// wildcard event -> destination
    wildcard: BTreeMap<String, String>,
    states: BTreeSet<String>,
}

const WILD: &str = "*";

impl Machine {
    /// Builds a Machine from a specification.
    pub fn new(spec: &Spec) -> Result<Machine, String> {
        if spec.init.is_empty() {
            return Err("fsm: init state is required".into());
        }
        let mut m = Machine {
            state: spec.init.clone(),
            map: BTreeMap::new(),
            wildcard: BTreeMap::new(),
            states: BTreeSet::new(),
        };
        m.add_state(&spec.init);
        for t in &spec.transitions {
            if t.to.is_empty() {
                return Err(format!("fsm: transition {}: to state is required", t.name));
            }
            let froms: Vec<String> = match &t.from {
                FromSpec::One(s) => vec![s.clone()],
                FromSpec::Many(v) => {
                    if v.is_empty() {
                        return Err(format!("fsm: transition {}: from list is empty", t.name));
                    }
                    v.clone()
                }
            };
            for from in froms {
                m.add_state(&from);
                if from == WILD {
                    m.wildcard.insert(t.name.clone(), t.to.clone());
                } else {
                    m.map
                        .entry(from)
                        .or_default()
                        .insert(t.name.clone(), t.to.clone());
                }
            }
        }
        Ok(m)
    }

    fn add_state(&mut self, name: &str) {
        self.states.insert(name.to_string());
    }

    /// Returns the current state.
    pub fn state(&self) -> &str {
        &self.state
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

    /// Runs the event. Returns Err(InvalidTransition) when the event is not
    /// available, without changing state.
    pub fn fire(&mut self, event: &str) -> Result<bool, InvalidTransition> {
        let to = self
            .map
            .get(&self.state)
            .and_then(|m| m.get(event))
            .cloned()
            .or_else(|| self.wildcard.get(event).cloned());
        match to {
            Some(to) => {
                self.add_state(&to);
                self.state = to;
                Ok(true)
            }
            None => Err(InvalidTransition {
                event: event.to_string(),
                from: self.state.clone(),
            }),
        }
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