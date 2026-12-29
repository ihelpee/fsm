<?php

declare(strict_types=1);

namespace Ihelpee\Fsm;

use InvalidArgumentException;

/**
 * A finite state machine built from a specification array.
 *
 * Reads the language-neutral specification (spec/) and passes the contract
 * tests (contracts/). Contract v2 is documented in contracts/README.md and
 * adds, on top of the v1 core:
 *
 * - the full lifecycle hook queue (spec.callbacks) with its fixed order;
 * - halt semantics: a hook returning the boolean false stops the transition
 *   and fire() returns false (the state has already changed when the halt
 *   happens after the state-change step — parity with the TypeScript core);
 * - is(target): true when the current state equals target;
 * - data: the key/value pairs of spec.data, readable as a public property;
 * - transitions may omit `to` (or set it to '*') for no-op transitions:
 *   the machine stays in its current state and the lifecycle runs with
 *   from == to (parity with the TypeScript core's wildcard destination);
 * - observe(hookId, callable): registers a hook by its generated id
 *   (e.g. 'onBeforeOpen', 'onLeaveClosed') for logging or vetoing.
 */
final class Machine
{
    private const WILDCARD = '*';

    /** @var array<string, true> */
    private array $states = [];

    /** @var array<string, array<string, string>> state => event => destination */
    private array $map = [];

    /** @var array<string, string> event => destination, from the '*' mapping */
    private array $wildcard = [];

    /**
     * Lifecycle hook registration: family => target => list of events.
     * @var array<string, array<string, list<string>>>
     */
    private array $callbacks = [];

    /**
     * Observers registered through observe(): hook id => callables, in
     * registration order.
     * @var array<string, list<callable>>
     */
    private array $observers = [];

    /** Current state of the machine; starts at spec.init. */
    public string $state;

    /** The key/value pairs of spec.data, readable by consumers. */
    public array $data = [];

    /**
     * @param array<string, mixed> $spec
     */
    public function __construct(array $spec)
    {
        $init = $spec['init'] ?? null;
        if (is_array($init)) {
            // custom init transition: { name, from, to } — the construction
            // fires it as a real (named) transition, parity with the
            // TypeScript core's object-shaped init
            $initName = $init['name'] ?? '';
            $initFrom = $init['from'] ?? '';
            $initTo = $init['to'] ?? '';
            if (!is_string($initName) || $initName === ''
                || !is_string($initFrom) || $initFrom === ''
                || !is_string($initTo) || $initTo === ''
            ) {
                throw new InvalidArgumentException(
                    'fsm: custom init requires name, from and to states'
                );
            }
            $this->state = $initFrom;
            $this->addState($initFrom);
            $this->addState($initTo);
            $this->map[$initFrom][$initName] = $initTo;
            // keep for the construction-time transition below
            $initTransition = [$initName, $initFrom, $initTo];
        } else {
            if (!is_string($init) || $init === '') {
                throw new InvalidArgumentException('fsm: init state is required');
            }
            $this->state = $init;
            $this->states[$init] = true;
            $initTransition = null;
        }

        foreach (($spec['transitions'] ?? []) as $transition) {
            $name = $transition['name'] ?? '';
            // a missing 'to' behaves as the wildcard destination '*'
            $to = $transition['to'] ?? self::WILDCARD;
            if (!is_string($to) || $to === '') {
                throw new InvalidArgumentException("fsm: transition {$name}: to state is required");
            }

            // '*' as destination resolves to the current state at fire time
            // (no-op transition), so it is not a declared state
            if ($to !== self::WILDCARD) {
                $this->addState($to);
            }

            $fromSpec = $transition['from'] ?? self::WILDCARD;
            $froms = is_array($fromSpec) ? $fromSpec : [$fromSpec];
            if ($froms === []) {
                throw new InvalidArgumentException("fsm: transition {$name}: from list is empty");
            }

            foreach ($froms as $fromState) {
                $this->addState($fromState);
                if ($fromState === self::WILDCARD) {
                    $this->wildcard[$name] = $to;
                } else {
                    $this->map[$fromState][$name] = $to;
                }
            }
        }

        $this->data = is_array($spec['data'] ?? null) ? $spec['data'] : [];

        foreach (($spec['callbacks'] ?? []) as $family => $targets) {
            if (!is_array($targets)) {
                continue;
            }
            foreach ($targets as $target => $events) {
                $this->callbacks[$family][(string) $target] = is_array($events)
                    ? array_values(array_map('strval', $events))
                    : [(string) $events];
            }
        }

        // The construction fires the init transition. With a string init it
        // is the implicit 'init' transition (from a pseudo-state to
        // spec.init); hooks only run if they list 'init'. With an object
        // init (custom) the named transition fires like a regular event.
        if ($initTransition !== null) {
            [$initName, $initFrom, $initTo] = $initTransition;
            $this->transit($initName, $initFrom, $initTo);
        } else {
            $this->transit('init', null, $init);
        }
    }

    /**
     * is verifies the current state: true when it equals the given target,
     * or when the target is a list containing the current state (parity
     * with the TypeScript core's is(string|string[])).
     *
     * @param string|string[] $target
     */
    public function is(string|array $target): bool
    {
        return is_array($target)
            ? in_array($this->state, $target, true)
            : $this->state === $target;
    }

    public function can(string $event): bool
    {
        return isset($this->map[$this->state][$event])
            || isset($this->wildcard[$event]);
    }

    public function cannot(string $event): bool
    {
        return !$this->can($event);
    }

    /**
     * Runs the event through the full lifecycle.
     *
     * Throws InvalidTransition when the event is unavailable — the state is
     * left unchanged. When a mapping exists, runs the lifecycle hook queue
     * and moves to the destination, returning true; returns false when a
     * hook halts the transition by returning the boolean false. A halt
     * before the state-change step leaves the state unchanged; after it,
     * the state has already changed (parity with the TypeScript core).
     */
    public function fire(string $event): bool
    {
        $to = $this->map[$this->state][$event] ?? $this->wildcard[$event] ?? null;
        if ($to === null) {
            throw new InvalidTransition($event, $this->state);
        }

        // wildcard destination: stay in the current state (no-op transition)
        if ($to === self::WILDCARD) {
            $to = $this->state;
        }

        $this->addState($to);
        return $this->transit($event, $this->state, $to);
    }

    /**
     * observe registers a hook by its generated id (e.g. 'onBeforeOpen',
     * 'onLeaveClosed', 'onTransition'). The callable receives the lifecycle
     * context ['event', 'from', 'to', 'transition'] and may return the
     * boolean false to halt the transition.
     */
    public function observe(string $hookId, callable $hook): void
    {
        if ($hookId === '') {
            throw new InvalidArgumentException('fsm: observe: the hook id must be a non-empty string');
        }
        $this->observers[$hookId][] = $hook;
    }

    /**
     * @return string[] events available from the current state, sorted
     */
    public function transitions(): array
    {
        $names = array_merge(
            array_keys($this->map[$this->state] ?? []),
            array_keys($this->wildcard),
        );
        $names = array_values(array_unique($names));
        sort($names);
        return $names;
    }

    /**
     * @return string[] every state known to the machine, sorted
     */
    public function allStates(): array
    {
        $names = array_keys($this->states);
        sort($names);
        return $names;
    }

    /**
     * @return string[] every event declared, sorted
     */
    public function allTransitions(): array
    {
        $names = [];
        foreach ($this->map as $events) {
            $names = array_merge($names, array_keys($events));
        }
        $names = array_merge($names, array_keys($this->wildcard));
        $names = array_values(array_unique($names));
        sort($names);
        return $names;
    }

    private function addState(string $name): void
    {
        $this->states[$name] = true;
    }

    /**
     * Camelize the target into the hook id: event 'open' -> 'onBeforeOpen'
     * with the given family prefix; state 'closed' -> 'onLeaveClosed'.
     * Names with dashes or underscores are camelized like the TypeScript
     * core: 'do-with-dash' -> 'onBeforeDoWithDash', 'SECOND_STATE' ->
     * 'onLeaveSecondState' (the first word is lowercased and subsequent
     * words are capitalised; a single word whose first character is already
     * lowercase is kept untouched).
     */
    private static function hookId(string $family, string $target): string
    {
        return $family . ucfirst(self::camelize($target));
    }

    /**
     * Camelizes an event or state name into hook-id form — exact parity with
     * the TypeScript core's camelize (ts/src/util/camelize.ts):
     *
     *  - empty label is returned untouched;
     *  - splits on '_' and '-';
     *  - a single word whose first character is ALREADY lowercase is
     *    returned untouched ('go' -> 'go');
     *  - otherwise the first word is lowercased and each subsequent word is
     *    capitalised with the remainder lowercased ('GO' -> 'go',
     *    'SECOND_STATE' -> 'secondState', 'do-with-dash' -> 'doWithDash').
     */
    private static function camelize(string $label): string
    {
        if ($label === '') {
            return $label;
        }
        $words = preg_split('/[_-]/', $label);
        if (count($words) === 1 && $words[0][0] === strtolower($words[0][0])) {
            return $label;
        }
        $result = strtolower($words[0]);
        foreach (array_slice($words, 1) as $word) {
            $result .= ucfirst(strtolower($word));
        }
        return $result;
    }

    /**
     * Runs the fixed lifecycle queue for one transition. The order mirrors
     * contracts/README.md (and the TypeScript core's observeEvents queue):
     *
     *  1. onBeforeTransition   (always)
     *  2. onBefore<Event>      (always)
     *  3. onLeaveState         (from != to)
     *  4. onLeave<FromState>   (from != to)
     *  5. onTransition         (always)
     *  6. — state change —     (from != to)
     *  7. onEnterState         (from != to)
     *  8. onEnter<ToState>     (from != to)
     *  9. on<ToState>          (from != to)
     * 10. onAfterTransition    (always)
     * 11. onAfter<Event>       (always)
     * 12. on<Event>            (always)
     *
     * @param string|null $from null for the implicit init transition
     * @return array{event: string, from: string|null, to: string, transition: string}
     */
    private function transit(string $event, ?string $from, string $to): bool
    {
        $changed = $from !== $to;
        /** @var array{event: string, from: string|null, to: string, transition: string} $context */
        $context = [
            'event' => $event,
            'from' => $from,
            'to' => $to,
            'transition' => $event,
        ];

        if (!$this->runHook('onBeforeTransition', $this->eventListed('onBeforeTransition', $event), $context)) {
            return false;
        }
        if (!$this->runHook(self::hookId('onBefore', $event), $this->eventListed('onBefore', $event), $context)) {
            return false;
        }
        if ($changed && !$this->runHook('onLeaveState', $this->eventListed('onLeaveState', $event), $context)) {
            return false;
        }
        if ($changed && $from !== null
            && !$this->runHook(self::hookId('onLeave', $from), $this->stateListed('onLeave', $from, $event), $context)
        ) {
            return false;
        }
        if (!$this->runHook('onTransition', $this->eventListed('onTransition', $event), $context)) {
            return false;
        }

        // 6. the state change itself: a halt after this point leaves the
        // state already changed (parity with the TypeScript core)
        if ($changed) {
            $this->state = $to;
        }

        if ($changed && !$this->runHook('onEnterState', $this->eventListed('onEnterState', $event), $context)) {
            return false;
        }
        if ($changed && !$this->runHook(self::hookId('onEnter', $to), $this->stateListed('onEnter', $to, $event), $context)) {
            return false;
        }
        if ($changed && !$this->runHook(self::hookId('on', $to), $this->stateListed('onState', $to, $event), $context)) {
            return false;
        }
        if (!$this->runHook('onAfterTransition', $this->eventListed('onAfterTransition', $event), $context)) {
            return false;
        }
        if (!$this->runHook(self::hookId('onAfter', $event), $this->eventListed('onAfter', $event), $context)) {
            return false;
        }
        if (!$this->runHook(self::hookId('on', $event), $this->eventListed('on', $event), $context)) {
            return false;
        }

        return true;
    }

    /**
     * Runs every observer registered for the hook id, in registration order.
     * Returns false when one of them halts the transition by returning the
     * boolean false; anything else (including true and null) continues.
     *
     * @param array{event: string, from: string|null, to: string, transition: string} $context
     */
    private function runHook(string $hookId, bool $listed, array $context): bool
    {
        if (!$listed) {
            return true;
        }
        foreach ($this->observers[$hookId] ?? [] as $observer) {
            if ($observer($context) === false) {
                return false;
            }
        }
        return true;
    }

    /**
     * Event-target families (onBeforeTransition, onBefore, onLeaveState,
     * onTransition, onEnterState, onAfterTransition, onAfter, on): the hook
     * fires when the event is listed under any of the family's targets
     * ('*' matches any event in its list).
     */
    private function eventListed(string $family, string $event): bool
    {
        foreach ($this->callbacks[$family] ?? [] as $events) {
            if (in_array($event, $events, true)) {
                return true;
            }
        }
        return false;
    }

    /**
     * State-target families (onLeave, onEnter, onState): the hook fires when
     * the state is a target of the family and the event is listed under it.
     */
    private function stateListed(string $family, ?string $state, string $event): bool
    {
        if ($state === null || $state === self::WILDCARD) {
            return false;
        }
        foreach ($this->callbacks[$family][$state] ?? [] as $listed) {
            if ($listed === $event) {
                return true;
            }
        }
        return false;
    }
}
