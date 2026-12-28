"""Contract v1 runner: reads spec/examples/*.json and asserts the shared
behaviour documented in contracts/README.md."""

import json
from pathlib import Path

import pytest

from ihelpee_fsm import InvalidTransition, Machine

EXAMPLES = Path(__file__).parent.parent.parent / "spec" / "examples"


def load_fixtures():
    fixtures = []
    for path in sorted(EXAMPLES.glob("*.json")):
        with open(path) as f:
            fixtures.append((path.stem, json.load(f)))
    assert fixtures, "no fixtures found"
    return fixtures


FIXTURES = load_fixtures()


def build(fixture):
    return Machine(fixture["spec"])


def setup(machine, events):
    for event in events:
        assert machine.fire(event), f"setup event {event} failed"


@pytest.mark.parametrize("name,fixture", FIXTURES, ids=[n for n, _ in FIXTURES])
def test_contract(name, fixture):
    expect = fixture["expect"]

    # initial state
    machine = build(fixture)
    assert machine.state == expect["initialState"]

    for i, case in enumerate(expect["cases"]):
        machine = build(fixture)
        setup(machine, case["setup"])
        assert machine.can(case["event"]), f"{name} case {i}: can({case['event']}) is False"
        assert machine.fire(case["event"])
        assert machine.state == case["to"], f"{name} case {i}: state"

    for i, case in enumerate(expect["invalid"]):
        machine = build(fixture)
        setup(machine, case["setup"])
        with pytest.raises(InvalidTransition):
            machine.fire(case["event"])
        assert machine.state == case["state"], f"{name} invalid {i}: state unchanged"
        if case["event"] == "nonexistent":
            assert machine.cannot(case["event"])


def test_transitions_sorted():
    machine = Machine(
        {
            "init": "a",
            "transitions": [
                {"name": "zeta", "from": "a", "to": "b"},
                {"name": "alpha", "from": "a", "to": "c"},
                {"name": "mid", "from": "*", "to": "a"},
            ],
        }
    )
    assert machine.transitions() == ["alpha", "mid", "zeta"]


def test_invalid_spec():
    with pytest.raises(ValueError):
        Machine({"init": "", "transitions": []})
    with pytest.raises(ValueError):
        Machine(
            {
                "init": "a",
                "transitions": [{"name": "x", "from": "a", "to": ""}],
            }
        )