import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';

const scene = await readFile(new URL('../app/OMHSceneDelegate.m', import.meta.url), 'utf8');
const dashboard = scene.split('@implementation OMHDashboardViewController')[1].split('@end')[0];
const launch = scene.split('@implementation OMHLaunchGateController')[1].split('@end')[0];

test('first-run gate does not ask for a provider or create dashboard early', () => {
  assert.doesNotMatch(launch, /Configure provider|configureProvider|promptForKey|configureButton/);
  assert.match(launch, /OMHBootPhaseReady && server.state == OMHHarnessStateReady/);
  assert.match(launch, /Open dashboard/);
  assert.match(scene, /self.window.rootViewController = gate/);
  assert.match(scene, /gate.onReady = \^\{/);
});

test('dashboard exposes optional universal provider configuration', () => {
  assert.match(dashboard, /omh\.native\.settings/);
  assert.match(dashboard, /actionWithTitle:@"Providers"/);
  assert.match(dashboard, /\[weakSelf configureProvider\]/);
  for (const name of ['OpenAI', 'Anthropic', 'Gemini', 'DeepSeek', 'GLM \/ Z.AI', 'Kimi \/ Moonshot', 'Qwen'])
    assert.ok(dashboard.includes(name), name);
  assert.match(dashboard, /OMHProviderCredentials saveToken/);
  assert.match(dashboard, /secureTextEntry = YES/);
});

test('native brand header keeps the logo beside a compact phone title', async () => {
  const swift = await readFile(new URL('../app/OMHReferenceDashboard.swift', import.meta.url), 'utf8');
  assert.match(dashboard, /OMHReferenceDashboardFactory makeWithBaseURL:/);
  const header = swift.slice(swift.indexOf('private func header(wide: Bool)'));
  assert.match(header, /brand\.frame\([^)]*\)\.accessibilityIdentifier\("omh.native.brand.logo"\)/);
  assert.match(header, /Text\(wide \? "OpenMind Harness" : "OMH"\)/);
  assert.match(swift, /Image\("OMHBrandMark"\)/);
  assert.doesNotMatch(dashboard, /self\.navigationItem\.titleView = identity;/);
});
