//! `ihelpee-fsm` is the Rust implementation of the fsm state machine.
//!
//! It reads the language-neutral specification in `spec/` and must pass the
//! contract tests in `contracts/`. This is a placeholder; the real engine is
//! being ported from the TypeScript core.

/// A finite state machine.
pub struct Machine {
    state: String,
}

impl Machine {
    /// Creates a Machine from a specification. Not implemented yet.
    pub fn new(_spec: &serde_json::Value) -> Result<Machine, &'static str> {
        Err("fsm: Rust implementation not implemented yet")
    }

    /// Returns the current state.
    pub fn state(&self) -> &str {
        &self.state
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn placeholder_returns_not_implemented() {
        assert!(Machine::new(&serde_json::json!({})).is_err());
    }
}