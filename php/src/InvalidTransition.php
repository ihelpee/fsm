<?php

declare(strict_types=1);

namespace Ihelpee\Fsm;

use RuntimeException;

/**
 * Raised when firing an event unavailable in the current state.
 */
class InvalidTransition extends RuntimeException
{
    public function __construct(
        public readonly string $event,
        public readonly string $fromState,
    ) {
        parent::__construct(
            "transition is invalid in current state: {$event} from {$fromState}"
        );
    }
}