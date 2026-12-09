import assert from 'node:assert/strict';
import test from 'node:test';
import vm from 'node:vm';
import { createPage } from './harness.mjs';

test('manual restart clears the handicap, automatic restart preserves it', async () => {
    const page = await createPage();
    await page.ready;
    const context = page.context, indicator = page.element('handicapIndicator');
    vm.runInContext('BALANCING.active = true; BALANCING.handicapType = TYPES.ROCK', context);
    indicator.style.display = 'inline';
    vm.runInContext('startSimulation(true)', context);
    assert.equal(vm.runInContext('BALANCING.active', context), false);
    assert.equal(vm.runInContext('BALANCING.handicapType', context), null);
    assert.equal(indicator.style.display, 'none');

    vm.runInContext('BALANCING.active = true; BALANCING.handicapType = TYPES.ROCK', context);
    indicator.style.display = 'inline';
    vm.runInContext('startSimulation(false)', context);
    assert.equal(vm.runInContext('BALANCING.active', context), true);
    assert.equal(vm.runInContext('BALANCING.handicapType', context), 0);
    assert.equal(indicator.style.display, 'inline');
});
