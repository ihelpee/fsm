<?php

declare(strict_types=1);

namespace Ihelpee\Fsm;

use InvalidArgumentException;

/**
 * A finite state machine built from a specification array.
 *
 * Reads the language-neutral specification (spec/) and passes the contract
 * tests (contracts/). Contract v1 is documented in contracts/README.md.
 */
final class Machine
{
    private const WILDCARD = '*';

    public string $state;

    /** @var array<string, true> */
    private array $states = [];

    /** @var array<string, array<string, string>> state => event => destination */
    private array $map = [];

    /** @var array<string, string> event => destination */
    private array $wildcard = [];

    /**
     * @param array<string, mixed> $spec
     */
    public function __construct(array $spec)
    {
        $init = $spec['init'] ?? null;
        if (!is_string($init) || $init === '') {
            throw new InvalidArgumentException('fsm: init state is required');
        }

        $this->state = $init;
        $this->states[$init] = true;

        foreach (($spec['transitions'] ?? []) as $transition) {
            $name = $transition['name'] ?? '';
            $to = $transition['to'] ?? '';
            if (!is_string($to) || $to === '') {
                throw new InvalidArgumentException("fsm: transition {$name}: to state is required");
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
     * Runs the event. Throws InvalidTransition when unavailable.
     */
    public function fire(string $event): bool
    {
        $to = $this->map[$this->state][$event] ?? $this->wildcard[$event] ?? null;
        if ($to === null) {
            throw new InvalidTransition($event, $this->state);
        }

        $this->addState($to);
        $this->state = $to;
        return true;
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
}