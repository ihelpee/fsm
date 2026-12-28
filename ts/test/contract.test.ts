import { readFileSync, readdirSync } from 'fs';
import { join } from 'path';
import StateMachine from '../src/index';

/**
 * Contract runner: every fixture in spec/examples/ must pass the same
 * behaviour for every implementation. Contract v1 is documented in
 * contracts/README.md.
 */

interface Transition {
  name: string;
  from: string | string[];
  to: string;
}

interface Case {
  setup: string[];
  event: string;
  to?: string;
  state?: string;
}

interface Expect {
  initialState: string;
  cases: Case[];
  invalid: Case[];
}

interface Fixture {
  name: string;
  spec: { init: string; transitions: Transition[] };
  expect: Expect;
}

const examplesDir = join(__dirname, '..', '..', 'spec', 'examples');
const fixtures: Fixture[] = readdirSync(examplesDir)
  .filter((f) => f.endsWith('.json'))
  .map((f) => JSON.parse(readFileSync(join(examplesDir, f), 'utf-8')));

function buildMachine(spec: Fixture['spec']) {
  return new StateMachine({
    init: spec.init,
    transitions: spec.transitions.map((t) => ({ name: t.name, from: t.from, to: t.to })),
  }) as any;
}

describe('fsm contract v1', () => {
  test('there are fixtures to run', () => {
    expect(fixtures.length).toBeGreaterThan(0);
  });

  fixtures.forEach((fixture) => {
    describe(fixture.name, () => {
      test('initial state', () => {
        const fsm = buildMachine(fixture.spec);
        expect(fsm.state).toBe(fixture.expect.initialState);
      });

      fixture.expect.cases.forEach((c, i) => {
        test(`case ${i}: ${c.setup.join(' → ')} + ${c.event} → ${c.to}`, () => {
          const fsm = buildMachine(fixture.spec);
          c.setup.forEach((event) => {
            expect((fsm as any)[event]()).toBe(true);
          });
          expect(fsm.can(c.event)).toBe(true);
          expect((fsm as any)[c.event]()).toBe(true);
          expect(fsm.state).toBe(c.to);
        });
      });

      fixture.expect.invalid.forEach((c, i) => {
        test(`invalid ${i}: ${c.setup.join(' → ')} + ${c.event} rejected`, () => {
          const fsm = buildMachine(fixture.spec);
          c.setup.forEach((event) => {
            expect((fsm as any)[event]()).toBe(true);
          });
          // can() is false for unavailable events; the event method throws
          // (onInvalidTransition) and must leave the state unchanged
          expect(fsm.can(c.event)).toBe(false);
          expect(fsm.cannot(c.event)).toBe(true);
          expect(() => (fsm as any)[c.event]()).toThrow();
          expect(fsm.state).toBe(c.state);
        });
      });
    });
  });
});