/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * node --test scripts/check-functional-coverage.test.mjs
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { names, stripComments, uncovered } from './check-functional-coverage.mjs';

const workflow = `
jobs:
  test:
    steps:
      - run: |
          ./tests/functional/listed-test.sh
          bash "tests/functional/$t"
    matrix:
      functional: >-
        matrix-test.sh
        other-test.sh
      # commented-test.sh is disabled
`;

test('a script named in a run step or a matrix list is covered', () => {
  assert.equal(names(workflow, 'listed-test.sh'), true);
  assert.equal(names(workflow, 'matrix-test.sh'), true);
  assert.equal(names(workflow, 'other-test.sh'), true);
});

test('an unlisted script is reported', () => {
  assert.deepEqual(uncovered(['listed-test.sh', 'unlisted-test.sh'], [workflow]), ['unlisted-test.sh']);
});

test('a script named only in a comment is not covered', () => {
  assert.equal(names(workflow, 'commented-test.sh'), false);
  assert.ok(!stripComments(workflow).includes('commented-test.sh'));
});

test('a script named only in a trailing comment is not covered', () => {
  assert.equal(names('run: ./other.sh # trailing-test.sh is off', 'trailing-test.sh'), false);
  assert.equal(names('run: echo "${#arr[@]}" ./kept-test.sh', 'kept-test.sh'), true);
});

test('a name inside a longer name does not count', () => {
  assert.equal(names(workflow, 'test.sh'), false);
  assert.equal(names(workflow, 'her-test.sh'), false);
  assert.equal(names('run: ./a-sql-test.sh', 'a-test.sh'), false);
});

test('removing the only workflow line for a script makes it uncovered', () => {
  const without = workflow.replace('          ./tests/functional/listed-test.sh\n', '');
  assert.deepEqual(uncovered(['listed-test.sh', 'matrix-test.sh'], [without]), ['listed-test.sh']);
});

test('a script covered by any one of several workflows passes', () => {
  assert.deepEqual(uncovered(['x-test.sh'], ['run: other', 'run: ./tests/functional/x-test.sh']), []);
});
