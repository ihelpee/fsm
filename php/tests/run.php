<?php

declare(strict_types=1);

// Minimal test runner that does not require PHPUnit or Composer installed.
// Run: php tests/run.php
// (CI uses `composer install && vendor/bin/phpunit`; this is a fallback.)

require __DIR__ . '/../src/InvalidTransition.php';
require __DIR__ . '/../src/Machine.php';

use Ihelpee\Fsm\InvalidTransition;
use Ihelpee\Fsm\Machine;

$failures = 0;

function check(string $label, bool $ok): void
{
    global $failures;
    if ($ok) {
        echo "ok - {$label}\n";
    } else {
        fwrite(STDERR, "FAIL - {$label}\n");
        $failures++;
    }
}

// basic behaviour
$m = new Machine([
    'init' => 'green',
    'transitions' => [
        ['name' => 'warn', 'from' => 'green', 'to' => 'yellow'],
        ['name' => 'panic', 'from' => 'yellow', 'to' => 'red'],
    ],
]);
check('initial state', $m->state === 'green');
check('can(warn)', $m->can('warn'));
check('fire(warn)', $m->fire('warn') === true && $m->state === 'yellow');
check('cannot(panic) after warn is false', $m->cannot('panic') === false);

try {
    $m->fire('warn');
    check('invalid fire throws', false);
} catch (InvalidTransition) {
    check('invalid fire throws', true);
}
check('state unchanged after invalid fire', $m->state === 'yellow');

// wildcard
$w = new Machine([
    'init' => 'closed',
    'transitions' => [
        ['name' => 'open', 'from' => 'closed', 'to' => 'opened'],
        ['name' => 'break', 'from' => '*', 'to' => 'broken'],
    ],
]);
check('wildcard can(break) from init', $w->can('break'));
$w->fire('break');
check('wildcard fire(break)', $w->state === 'broken');

// sorted transitions
$s = new Machine([
    'init' => 'a',
    'transitions' => [
        ['name' => 'zeta', 'from' => 'a', 'to' => 'b'],
        ['name' => 'alpha', 'from' => 'a', 'to' => 'c'],
        ['name' => 'mid', 'from' => '*', 'to' => 'a'],
    ],
]);
check('transitions sorted', $s->transitions() === ['alpha', 'mid', 'zeta']);

// invalid spec
try {
    new Machine(['init' => '', 'transitions' => []]);
    check('empty init rejected', false);
} catch (InvalidArgumentException) {
    check('empty init rejected', true);
}

exit($failures > 0 ? 1 : 0);