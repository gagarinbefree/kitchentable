import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const page = readFileSync(new URL('../web/index.html', import.meta.url), 'utf8');
const appearance = [...page.matchAll(/<script>([\s\S]*?)<\/script>/g)]
  .find(([, source]) => source.includes('appearance.spectrumTheme'))[1];

test('seasonal splash follows local dates each year, independently of storage and theme', () => {
  for (const year of [2026, 2027, 2031]) {
    for (const [month, day, winter] of [
      [12, 19, false], [12, 20, true], [12, 31, true],
      [1, 1, true], [1, 14, true], [1, 15, false], [7, 5, false],
    ]) {
      for (const mode of ['light', 'dark', null]) {
        const classList = new Set();
        vm.runInNewContext(appearance, {
          Date: class extends Date { constructor() { super(year, month - 1, day); } },
          document: { documentElement: { classList }, querySelector: () => ({}) },
          localStorage: { getItem() {
            if (!mode) throw new Error('Storage unavailable');
            return JSON.stringify(mode);
          } },
        });
        assert.equal(classList.has('startup-winter'), winter);
        assert.equal(classList.has('startup-light'), mode === 'light');
      }
    }
  }
});
