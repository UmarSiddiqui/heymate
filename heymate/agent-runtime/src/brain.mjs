import { speedNames } from './model-speeds.mjs';
import path from 'node:path';
import { clampThinkingLevel, getSupportedThinkingLevels } from '@earendil-works/pi-ai';
import { readJSON, saveJSON } from './store.mjs';

// Brain offers exactly three choices: a ChatGPT subscription, a Claude subscription, or a custom API.
export const brainProviders = [
  { id: 'openai-codex', name: 'ChatGPT', auth: 'oauth', preferred: ['gpt-6.2-sol', 'gpt-6-sol'] },
  { id: 'anthropic', name: 'Claude', auth: 'oauth', preferred: ['claude-sonnet-5-5', 'claude-sonnet-5'] },
  { id: 'heymate-custom', name: 'Custom API', auth: 'api_key', preferred: [] },
];
export const brainProvider = id => brainProviders.find(p => p.id === id);
// The picker shows each model once. Pi lists an undated pointer ("Claude Haiku 4.5 (latest)")
// beside its dated snapshot; keep the pointer, drop the twin, and drop the misleading "(latest)".
export function pickerModels(models = []) {
  const ids = new Set(models.map(m => m.id));
  return models
    .filter(m => !(/-\d{8}$/.test(m.id) && ids.has(m.id.replace(/-\d{8}$/, ''))))
    .map(m => ({ ...m, name: (m.name ?? m.id).replace(/\s*\(latest\)$/i, '') }));
}
export const brainEfforts = ['off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'];
export const modelEfforts = model => getSupportedThinkingLevels(model);
export async function hasBrainCredential(access, id) {
  const provider = brainProvider(id), credential = await access.credentials.read(id);
  return !!provider && credential?.type === provider.auth;
}
function modelID(value) {
  return typeof value === 'string' && value.trim() && value.length <= 256 && !/[\r\n\x00-\x1f]/.test(value) ? value.trim() : null;
}
function customEndpoint(value) {
  const url = new URL(value);
  const loopback = ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname);
  if ((url.protocol !== 'https:' && !(url.protocol === 'http:' && loopback))
    || url.username || url.password || url.search || url.hash) throw new Error('Invalid API endpoint.');
  return url.href.replace(/\/+$/, '');
}
export async function configureBrain(harness, p) {
  if ([...harness.sessions.values()].some(s => s.running)) throw new Error('Finish current work before changing Brain.');
  const provider = brainProvider(p.provider);
  if (!provider) throw new Error('Unsupported Brain provider.');
  const key = typeof p.api_key === 'string' ? p.api_key.trim() : '';
  if (key.length > 16384 || /[\r\n]/.test(key) || (provider.auth === 'oauth' && key)) throw new Error('Invalid credential.');
  const selectedID = p.model ? modelID(p.model) : null;
  if (p.model && !selectedID) throw new Error('Invalid model.');
  if (p.effort !== undefined && !brainEfforts.includes(p.effort)) throw new Error('Unsupported effort.');
  if (p.speed !== undefined && !Object.hasOwn(speedNames, p.speed)) throw new Error('Unsupported speed.');
  let custom;
  if (provider.id === 'heymate-custom') {
    if (!selectedID) throw new Error('Enter the API model ID.');
    const endpoint = customEndpoint(p.base_url);
    const api = p.api_format ?? 'openai-completions';
    if (!['openai-completions', 'openai-responses', 'anthropic-messages', 'google-generative-ai'].includes(api)) throw new Error('Unsupported API format.');
    const prior = await readJSON(path.join(harness.home, 'models.json'), { providers: {} });
    // Changing destinations cannot silently reuse a different provider's secret.
    if (prior.providers?.['heymate-custom']?.baseUrl !== endpoint && !key) throw new Error('Enter a key for this API endpoint.');
    custom = { prior, endpoint, api, id: selectedID };
  } else if (selectedID && !harness.access.runtime.getModel(provider.id, selectedID)) {
    throw new Error('Unsupported model for this provider.');
  }
  if (key) await harness.access.credentials.modify(provider.id, async () => ({ type: 'api_key', key }));
  if (!await hasBrainCredential(harness.access, provider.id)) throw new Error('Connect this provider first.');
  if (custom) {
    const entry = { name: 'HeyMate custom API', baseUrl: custom.endpoint, api: custom.api,
      // A custom model is treated as reasoning-capable only when the user asks for effort.
      models: [{ id: custom.id, name: custom.id, reasoning: !!p.effort && p.effort !== 'off', input: ['text'],
        contextWindow: 32768, maxTokens: 4096 }] };
    await saveJSON(path.join(harness.home, 'models.json'), { ...custom.prior,
      providers: { ...custom.prior.providers, 'heymate-custom': entry } });
  }
  if (key || custom) await harness.access.runtime.refresh({ allowNetwork: false });
  const models = harness.access.runtime.getModels(provider.id);
  const current = await readJSON(path.join(harness.home, 'model.json'), {});
  const preferred = provider.preferred;
  const model = selectedID ? harness.access.runtime.getModel(provider.id, selectedID)
    : (current.provider === provider.id && harness.access.runtime.getModel(provider.id, current.model))
      || preferred.map(id => models.find(m => m.id === id)).find(Boolean) || models[0];
  if (!model) throw new Error('No supported chat model available.');
  const requested = p.effort ?? (current.provider === provider.id && current.model === model.id ? current.effort : null) ?? 'medium';
  const effort = clampThinkingLevel(model, requested);
  const sameModel = current.provider === provider.id && current.model === model.id;
  const speed = p.speed ?? (sameModel ? current.speed : undefined) ?? 'default';
  if (speed !== 'default' && (provider.id !== 'openai-codex' || !harness.modelSpeeds?.[model.id]?.includes(speed))) {
    throw new Error('Speed is not available for this model. Refresh models and try again.');
  }
  const config = { provider: provider.id, model: model.id, effort, speed,
    ...(custom ? { base_url: custom.endpoint, api_format: custom.api } : {}) };
  await saveJSON(path.join(harness.home, 'model.json'), config);
  for (const state of harness.sessions.values()) { state.session?.dispose(); state.session = null; }
  return { ok: true, ...config };
}

/// Resolves a per-chat brain override without mutating global model.json or
/// disposing other running sessions. Falls back cleanly to baseConfig when the
/// requested provider is unauthenticated or unavailable.
export async function resolveSessionBrain(access, baseConfig, override, modelSpeeds = {}) {
  if (!override || typeof override !== 'object' || !override.provider) return baseConfig;
  const provider = brainProvider(override.provider);
  if (!provider || !await hasBrainCredential(access, provider.id)) return baseConfig;
  const models = access.runtime.getModels(provider.id) ?? [];
  const requestedID = override.model ? modelID(override.model) : null;
  const model = (requestedID && access.runtime.getModel(provider.id, requestedID))
    || (baseConfig?.provider === provider.id && baseConfig?.model && access.runtime.getModel(provider.id, baseConfig.model))
    || provider.preferred.map(id => models.find(m => m.id === id)).find(Boolean)
    || models[0];
  if (!model) return baseConfig;
  const rawEffort = brainEfforts.includes(override.effort)
    ? override.effort
    : (baseConfig?.provider === provider.id ? baseConfig?.effort : null) ?? 'medium';
  const effort = clampThinkingLevel(model, rawEffort);
  const rawSpeed = override.speed && Object.hasOwn(speedNames, override.speed) ? override.speed : 'default';
  const speed = rawSpeed !== 'default' && provider.id === 'openai-codex' && modelSpeeds?.[model.id]?.includes(rawSpeed)
    ? rawSpeed : 'default';
  return {
    provider: provider.id,
    model: model.id,
    effort,
    speed,
    ...(provider.id === 'heymate-custom' && baseConfig?.base_url ? { base_url: baseConfig.base_url, api_format: baseConfig.api_format } : {})
  };
}
export function validBrainOverride(value) {
  if (value === undefined || value === null) return true;
  if (typeof value !== 'object' || Array.isArray(value)) return false;
  if (!brainProvider(value.provider)) return false;
  if (value.model !== undefined && value.model !== null && value.model !== '' && !modelID(value.model)) return false;
  if (value.effort !== undefined && value.effort !== null && value.effort !== '' && !brainEfforts.includes(value.effort)) return false;
  if (value.speed !== undefined && value.speed !== null && value.speed !== '' && !Object.hasOwn(speedNames, value.speed)) return false;
  return true;
}
