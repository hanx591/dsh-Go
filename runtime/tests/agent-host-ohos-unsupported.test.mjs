// OpenHarmony's local engine runs inside the App sandbox: no npm, no child
// processes, no interactive terminal. Every external Agent must be refused with
// that reason instead of failing later on "npm was not found".
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

// Node keeps process.platform configurable so a host can be simulated.
Object.defineProperty(process, 'platform', { configurable: true, value: 'openharmony' });

const { OHOS_UNSUPPORTED, installPackages } = await import('../agent-host/lib/agents/package-install.js');
const { installationOf, installAgent } = await import('../agent-host/lib/agents/agent-install.js');
const { AgentError, AgentHub } = await import('../agent-host/lib/agents/hub.js');

test('the phone host has nothing to install for any external Agent', async () => {
  for (const id of ['claude', 'codex', 'acp:pi', 'acp:agy']) {
    assert.equal(installationOf(id, { CLAUDE_SDK_VERSION: '0.0.0' }), undefined, id);
  }
  const packages = await installPackages([{ name: '@openai/codex', version: '0.177.4' }], { global: true });
  assert.equal(packages.code, null);
  assert.deepEqual(packages.tail, [OHOS_UNSUPPORTED]);
  assert.match(OHOS_UNSUPPORTED, /SSH/);
});

test('installing or listing Agents on the phone host says why and how to proceed', async () => {
  const dataRoot = mkdtempSync(join(tmpdir(), 'ohos-agents-'));
  try {
    const install = await installAgent('codex', {}, dataRoot, {});
    assert.equal(install.ok, false);
    assert.deepEqual(install.tail, [OHOS_UNSUPPORTED]);
    const hub = new AgentHub({ dataRoot });
    const why = error => error instanceof AgentError && error.code === 'unsupported' && error.message === OHOS_UNSUPPORTED;
    await assert.rejects(() => hub.list({ locale: 'zh' }), why);
    await assert.rejects(() => hub.install('codex'), why);
    await hub.dispose?.();
  } finally {
    rmSync(dataRoot, { recursive: true, force: true });
  }
});
