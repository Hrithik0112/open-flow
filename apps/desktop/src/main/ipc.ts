import { BrowserWindow, ipcMain, type IpcMainInvokeEvent } from 'electron';
import {
  loadDictionary,
  loadSettings,
  saveDictionary,
  saveSettings,
  deleteHistory,
  listHistory,
} from './store.js';
import { MODEL_MANIFEST, downloadBase, getModelStatus, isModelInstalled, setModelStatus } from './models.js';
import { getStatus, openSettingsPane, promptAccessibility, requestMicrophone } from './permissions.js';
import { openRoute } from './windows.js';
import type { DictionaryRule, Settings, WhisperModelId } from '@open-flow/shared';
import type { Sidecar } from './sidecar.js';
import { hideHud } from './hud.js';
import type { ModelStatus } from '@open-flow/shared';

export function publishModelStatus(status: ModelStatus): void {
  setModelStatus(status);
  forwardSidecarEventToRenderers('model:status', status);
}

export function loadModel(sidecar: Sidecar, id: WhisperModelId): void {
  if (sidecar.send({ type: 'loadModel', modelName: id, downloadBase: downloadBase() })) {
    publishModelStatus({ id, state: 'loading', fraction: 0, message: 'Preparing model…' });
  } else {
    publishModelStatus({ id, state: 'error', message: 'The dictation helper is unavailable. Try again in a moment.' });
  }
}

export function registerRendererIpc(sidecar: Sidecar): void {
  ipcMain.handle('settings:load', () => loadSettings());
  ipcMain.handle('settings:save', (_e: IpcMainInvokeEvent, settings: Settings) => {
    const previous = loadSettings();
    // Model changes are handled by models:install so they always start a load.
    saveSettings({ ...settings, model: previous.model });
    const { hotkey } = settings;
    if (hotkey.keycode !== previous.hotkey.keycode || hotkey.modifiers !== previous.hotkey.modifiers || hotkey.mode !== previous.hotkey.mode) {
      sidecar.send({ type: 'setHotkey', hotkey });
    }
    if (settings.maxRecordingSeconds !== previous.maxRecordingSeconds) {
      sidecar.send({ type: 'setRecordingLimit', seconds: settings.maxRecordingSeconds });
    }
    if (!settings.showRecordingHud) hideHud();
    return true;
  });

  ipcMain.handle('dictionary:load', () => loadDictionary());
  ipcMain.handle('dictionary:save', (_e: IpcMainInvokeEvent, rules: DictionaryRule[]) => {
    saveDictionary(rules);
    sidecar.send({ type: 'setDictionary', rules });
    return true;
  });

  ipcMain.handle('history:list', (_e: IpcMainInvokeEvent, limit?: number) => listHistory(limit));
  ipcMain.handle('history:delete', (_e: IpcMainInvokeEvent, ids: number[]) => deleteHistory(ids));

  ipcMain.handle('models:list', () =>
    MODEL_MANIFEST.map((m) => ({ ...m, installed: isModelInstalled(m.id) })),
  );
  ipcMain.handle('models:status', () => getModelStatus(loadSettings().model));

  ipcMain.handle('models:install', (_e: IpcMainInvokeEvent, id: WhisperModelId) => {
    if (!MODEL_MANIFEST.some((model) => model.id === id)) return false;
    const current = getModelStatus(id);
    if (current.state === 'loading' || current.state === 'ready') return true;
    saveSettings({ ...loadSettings(), model: id });
    loadModel(sidecar, id);
    return true;
  });

  ipcMain.handle('permissions:status', () => getStatus());
  ipcMain.handle('permissions:requestMicrophone', () => requestMicrophone());
  ipcMain.handle('permissions:promptAccessibility', () => {
    promptAccessibility();
    return true;
  });
  ipcMain.handle('permissions:openPane', (_e, kind: 'microphone' | 'inputMonitoring' | 'accessibility') => {
    openSettingsPane(kind);
    return true;
  });
  ipcMain.handle('sidecar:permissions:check', () => sidecar.send({ type: 'permissions.check' }));
  ipcMain.handle('sidecar:permissions:requestMicrophone', () => {
    sidecar.send({ type: 'permissions.requestMicrophone' });
    return true;
  });
  ipcMain.handle('sidecar:permissions:requestInputMonitoring', () => {
    sidecar.send({ type: 'permissions.requestInputMonitoring' });
    return true;
  });
  ipcMain.handle('sidecar:permissions:promptAccessibility', () => {
    sidecar.send({ type: 'permissions.promptAccessibility' });
    return true;
  });

  ipcMain.handle('window:open', (_e, route: 'status' | 'onboarding' | 'settings' | 'dictionary' | 'history') => {
    openRoute(route);
    return true;
  });
}

// Forward selected sidecar events to all renderer windows.
export function forwardSidecarEventToRenderers(channel: string, payload: unknown): void {
  for (const win of BrowserWindow.getAllWindows()) {
    if (!win.isDestroyed()) win.webContents.send(channel, payload);
  }
}
