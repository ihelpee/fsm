"""ihelpee_fsm: Python implementation of the fsm state machine.

Reads the language-neutral specification (spec/) and passes the contract
tests (contracts/). Contract v2 is documented in contracts/README.md.
"""

from __future__ import annotations

import re
from typing import Any, Callable, Dict, List, Optional, Union

__version__ = "0.3.1"

WILDCARD = "*"


class InvalidTransition(Exception):
    """Raised when firing an event unavailable in the current state."""

    def __init__(self, event: str, from_state: str) -> None:
        self.event = event
        self.from_state = from_state
        super().__init__(
            f"transition is invalid in current state: {event} from {from_state}"
        )


def _cap(s: str) -> str:
    return s[:1].upper() + s[1:] if s else s


def _camel(label: str) -> str:
    """Camelizes event/state names for hook ids (TS core parity): splits on
    dashes and underscores, lowercases the first word and capitalizes the
    rest. 'do-with-dash' -> 'doWithDash'; 'SECOND_STATE' -> 'secondState'.
    """
    if not label:
        return label
    words = re.split(r"[_-]", label)
    if len(words) == 1 and words[0][:1].islower():
        return label
    result = words[0].lower()
    for word in words[1:]:
        if word:
            result += word[:1].upper() + word[1:].lower()
    return result


class Machine:
    """A finite state machine built from a specification dict."""

    def __init__(
        self,
        spec: Dict[str, Any],
        hooks: Optional[Dict[str, Callable]] = None,
    ) -> None:
        self._states: set = set()

        # init is either a state name or a custom init transition
        # {name, from?, to} — the latter fires a full lifecycle transition
        # during construction (parity with the TypeScript core; `from`
        # defaults to the 'none' pseudo-state). Unlike the TS core, the
        # Python spec requires an explicit `init` (parity with the Go/Ruby
        # ports): no implicit 'init' transition runs at construction.
        self._init_transition: Optional[tuple] = None
        init = spec.get("init")
        if isinstance(init, dict):
            name = init.get("name") or "init"
            to = init.get("to")
            if not to:
                raise ValueError("fsm: init transition requires a to state")
            from_state = init.get("from") or "none"
            self._init_transition = (name, from_state, to)
        elif init:
            # TS parity: configureInitTransition runs mapTransition for a
            # string init (config.ts), and mapTransition calls addState(to) —
            # so the init state is always declared, even when it never
            # appears as a `from`. Register it explicitly (no implicit
            # 'none' pseudo-state in Python; that is the documented parity
            # decision).
            self._add_state(init)
            self.state = init
        else:
            raise ValueError("fsm: init state is required")

        self.data: Dict[str, Any] = dict(spec.get("data") or {})
        # map[state][event] = destination
        self._map: Dict[str, Dict[str, str]] = {}
        # wildcard event -> destination
        self._wildcard: Dict[str, str] = {}
        # hook id -> list of hooks
        self._hooks: Dict[str, List[Callable]] = {}

        for transition in spec.get("transitions", []):
            name = transition["name"]
            to = transition.get("to")
            if to is None:
                # missing `to` is a no-op transition (stay in the current state)
                to = WILDCARD
            if not to:
                raise ValueError(f"fsm: transition {name}: to state is required")
            from_spec: Union[str, List[str]] = transition.get("from", WILDCARD)
            froms: List[str] = (
                [from_spec] if isinstance(from_spec, str) else list(from_spec)
            )
            if not froms:
                raise ValueError(f"fsm: transition {name}: from list is empty")
            for from_state in froms:
                if from_state != WILDCARD:
                    # TS parity: the wildcard pseudo-state itself is never
                    # exposed by all_states()
                    self._add_state(from_state)
                # destination states are declared by the transition itself,
                # even when they never appear as a `from`
                if to != WILDCARD:
                    self._add_state(to)
                if from_state == WILDCARD:
                    self._wildcard[name] = to
                else:
                    self._map.setdefault(from_state, {})[name] = to

        self._register_callbacks(spec.get("callbacks") or {})
        for hook_id, hook in (hooks or {}).items():
            self.observe(hook_id, hook)

        if self._init_transition is not None:
            name, from_state, to = self._init_transition
            self._add_state(from_state)
            self._add_state(to)
            self._map.setdefault(from_state, {})[name] = to
            # the custom init transition runs the full lifecycle at construction
            self.state = to
            self._run_lifecycle(name, from_state, to)

    def _add_state(self, name: str) -> None:
        self._states.add(name)

    def _register_callbacks(self, callbacks: Dict[str, Dict[str, Any]]) -> None:
        """Translates the callbacks JSON into the fixed lifecycle queue
        (contract v2, see contracts/README.md)."""

        def events_of(targets: Dict[str, Any]) -> List[str]:
            events: set = set()
            for lst in targets.values():
                if isinstance(lst, str):
                    events.add(lst)
                else:
                    events.update(lst)
            return sorted(events)

        def states_of(targets: Dict[str, Any]) -> List[str]:
            return sorted(s for s in targets if s != WILDCARD)

        noop = lambda ctx: None  # noqa: E731

        for family, targets in callbacks.items():
            events = events_of(targets)
            if family == "onBeforeTransition":
                if WILDCARD in targets or events:
                    self._hooks.setdefault("onBeforeTransition", []).append(noop)
            elif family == "onBefore":
                for e in events:
                    self._hooks.setdefault(f"onBefore{_cap(_camel(e))}", []).append(noop)
            elif family == "onLeaveState":
                self._hooks.setdefault("onLeaveState", []).append(noop)
            elif family == "onLeave":
                for s in states_of(targets):
                    self._hooks.setdefault(f"onLeave{_cap(_camel(s))}", []).append(noop)
            elif family == "onTransition":
                self._hooks.setdefault("onTransition", []).append(noop)
            elif family == "onEnterState":
                self._hooks.setdefault("onEnterState", []).append(noop)
            elif family == "onEnter":
                for s in states_of(targets):
                    self._hooks.setdefault(f"onEnter{_cap(_camel(s))}", []).append(noop)
            elif family == "onState":
                for s in states_of(targets):
                    self._hooks.setdefault(f"on{_cap(_camel(s))}", []).append(noop)
            elif family == "onAfterTransition":
                self._hooks.setdefault("onAfterTransition", []).append(noop)
            elif family == "onAfter":
                for e in events:
                    self._hooks.setdefault(f"onAfter{_cap(_camel(e))}", []).append(noop)
            elif family == "on":
                for e in events:
                    self._hooks.setdefault(f"on{_cap(_camel(e))}", []).append(noop)
            else:
                raise ValueError(f"fsm: unknown callbacks family {family!r}")

    def observe(self, hook_id: str, hook: Callable) -> None:
        """Registers an extra hook for a hook id (used by contract runners
        to log hook firing order)."""
        self._hooks.setdefault(hook_id, []).append(hook)

    def can(self, event: str) -> bool:
        """Whether the event is available from the current state."""
        if event in self._map.get(self.state, {}):
            return True
        return event in self._wildcard

    def cannot(self, event: str) -> bool:
        """The negation of can()."""
        return not self.can(event)

    def is_state(self, target) -> bool:
        """Whether the current state equals the target.

        A list (or any iterable of states) matches when the current
        state is included in it — TS parity: the TS core accepts
        ``is(string)`` OR ``is(array)`` (jsm.ts:49). An empty list
        matches nothing.
        """
        if isinstance(target, (list, tuple, set, frozenset)):
            return self.state in target
        return self.state == target

    def fire(self, event: str) -> bool:
        """Runs the event.

        Raises InvalidTransition when the event is unavailable (state
        unchanged); returns False when a hook halted the transition.
        """
        to = self._map.get(self.state, {}).get(event)
        if to is None:
            to = self._wildcard.get(event)
        if to is None:
            raise InvalidTransition(event, self.state)
        if to == WILDCARD:
            # `to: '*'` is a no-op: the machine stays in its current state
            to = self.state
        from_state = self.state
        if self._run_lifecycle(event, from_state, to):
            return False
        return True

    def _run_lifecycle(self, event: str, from_state: str, to: str) -> bool:
        """Executes the fixed hook queue (contract v2). Returns True when a
        hook halted the transition. The state changes in the middle of the
        queue, exactly like the TypeScript core."""
        changed = from_state != to
        ctx = {"event": event, "from": from_state, "to": to, "transition": event}

        steps: List[Optional[tuple]] = [
            ("onBeforeTransition", False),
            (f"onBefore{_cap(_camel(event))}", False),
            ("onLeaveState", True),
            (f"onLeave{_cap(_camel(from_state))}", True),
            ("onTransition", False),
            (None, False),  # doTransit
            ("onEnterState", True),
            (f"onEnter{_cap(_camel(to))}", True),
            (f"on{_cap(_camel(to))}", True),
            ("onAfterTransition", False),
            (f"onAfter{_cap(_camel(event))}", False),
            (f"on{_cap(_camel(event))}", False),
        ]

        for step, only_when_changed in steps:
            if step is None:
                if changed:
                    self.state = to
                    self._add_state(to)
                continue
            if only_when_changed and not changed:
                continue
            for hook in self._hooks.get(step, []):
                if hook(ctx) is False:
                    return True
        return False

    def transitions(self) -> List[str]:
        """Events available from the current state, sorted."""
        names = set(self._map.get(self.state, {}).keys())
        names.update(self._wildcard.keys())
        return sorted(names)

    def all_states(self) -> List[str]:
        """Every state known to the machine, sorted."""
        return sorted(s for s in self._states if s != WILDCARD)

    def all_transitions(self) -> List[str]:
        """Every event declared, sorted."""
        names: set = set()
        for events in self._map.values():
            names.update(events.keys())
        names.update(self._wildcard.keys())
        return sorted(names)
