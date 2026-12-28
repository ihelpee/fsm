"""ihelpee_fsm: Python implementation of the fsm state machine.

Reads the language-neutral specification in ``spec/`` and must pass the
contract tests in ``contracts/``. This is a placeholder; the real engine is
being ported from the TypeScript core.
"""

__version__ = "0.1.0"


class NotImplementedError_(NotImplementedError):
    """Raised until the engine is ported."""


class Machine:
    """A finite state machine. Not implemented yet."""

    def __init__(self, spec: dict) -> None:
        raise NotImplementedError_("fsm: Python implementation not implemented yet")

    @property
    def state(self) -> str:
        return ""