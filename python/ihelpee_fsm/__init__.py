"""ihelpee_fsm: Python implementation of the fsm state machine.

Reads the language-neutral specification (spec/) and passes the contract
tests (contracts/). Contract v1 is documented in contracts/README.md.
"""

from __future__ import annotations

from typing import Any, Dict, List, Union

__version__ = "0.1.0"

WILDCARD = "*"


class InvalidTransition(Exception):
    """Raised when firing an event unavailable in the current state."""

    def __init__(self, event: str, from_state: str) -> None:
        self.event = event
        self.from_state = from_state
        super().__init__(
            f"transition is invalid in current state: {event} from {from_state}"
        )


class Machine:
    """A finite state machine built from a specification dict."""

    def __init__(self, spec: Dict[str, Any]) -> None:
        init = spec.get("init")
        if not init:
            raise ValueError("fsm: init state is required")
        self._init: str = init
        self.state: str = init
        self._states: set = {init}
        # map[state][event] = destination
        self._map: Dict[str, Dict[str, str]] = {}
        # wildcard event -> destination
        self._wildcard: Dict[str, str] = {}

        for transition in spec.get("transitions", []):
            name = transition["name"]
            to = transition.get("to")
            if not to:
                raise ValueError(f"fsm: transition {name}: to state is required")
            from_spec: Union[str, List[str]] = transition.get("from", WILDCARD)
            froms: List[str] = (
                [from_spec] if isinstance(from_spec, str) else list(from_spec)
            )
            if not froms:
                raise ValueError(f"fsm: transition {name}: from list is empty")
            for from_state in froms:
                self._add_state(from_state)
                if from_state == WILDCARD:
                    self._wildcard[name] = to
                else:
                    self._map.setdefault(from_state, {})[name] = to

    def _add_state(self, name: str) -> None:
        self._states.add(name)

    def can(self, event: str) -> bool:
        """Whether the event is available from the current state."""
        if event in self._map.get(self.state, {}):
            return True
        return event in self._wildcard

    def cannot(self, event: str) -> bool:
        """The negation of can()."""
        return not self.can(event)

    def fire(self, event: str) -> bool:
        """Runs the event. Raises InvalidTransition when unavailable."""
        to = self._map.get(self.state, {}).get(event)
        if to is None:
            to = self._wildcard.get(event)
        if to is None:
            raise InvalidTransition(event, self.state)
        self._add_state(to)
        self.state = to
        return True

    def transitions(self) -> List[str]:
        """Events available from the current state, sorted."""
        names = set(self._map.get(self.state, {}).keys())
        names.update(self._wildcard.keys())
        return sorted(names)

    def all_states(self) -> List[str]:
        """Every state known to the machine, sorted."""
        return sorted(self._states)

    def all_transitions(self) -> List[str]:
        """Every event declared, sorted."""
        names: set = set()
        for events in self._map.values():
            names.update(events.keys())
        names.update(self._wildcard.keys())
        return sorted(names)