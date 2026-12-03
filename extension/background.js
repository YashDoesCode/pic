// @ts-check
import {
  HELPER_WS_URL,
  decodeTextMessage,
  encodeTextMessage,
  selectBestVideo,
} from './shared/protocol.js';

/** @type {WebSocket | null} */
let controlWs = null;
/** @type {ReturnType<typeof setInterval> | null} */
let heartbeatTimer = null;
/** @type {ReturnType<typeof setTimeout> | null} */
let reconnectTimer = null;
let reconnectAttempt = 0;
let helperConnected = false;

/** @type {{ pairingToken: string, skipSeconds: number }} */
let settings = {
  pairingToken: '',
  skipSeconds: 10,
};

async function loadSettings() {
  const stored = await chrome.storage.local.get(['pairingToken', 'skipSeconds']);
  settings.pairingToken = typeof stored.pairingToken === 'string' ? stored.pairingToken.trim() : '';
  settings.skipSeconds =
    typeof stored.skipSeconds === 'number' && stored.skipSeconds > 0 ? stored.skipSeconds : 10;
}

function stopHeartbeat() {
  if (heartbeatTimer !== null) {
    clearInterval(heartbeatTimer);
    heartbeatTimer = null;
  }
}

function scheduleReconnect() {
  if (reconnectTimer !== null) return;
  const delayMs = Math.min(30000, 1000 * Math.pow(2, reconnectAttempt));
  reconnectAttempt = Math.min(reconnectAttempt + 1, 5);
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    connectControlSocket();
  }, delayMs);
}

async function connectControlSocket() {
  await loadSettings();
  if (!settings.pairingToken) {
    helperConnected = false;
    await chrome.storage.local.set({ helperStatus: 'missing_token' });
    return;
  }

  if (controlWs && (controlWs.readyState === WebSocket.OPEN || controlWs.readyState === WebSocket.CONNECTING)) {
    return;
  }

  try {
    const ws = new WebSocket(HELPER_WS_URL);
    controlWs = ws;

    ws.addEventListener('open', () => {
      reconnectAttempt = 0;
      ws.send(
        encodeTextMessage({
          type: 'hello',
          token: settings.pairingToken,
          role: 'control',
          skipSeconds: settings.skipSeconds,
        })
      );
      stopHeartbeat();
      heartbeatTimer = setInterval(() => {
        if (ws.readyState === WebSocket.OPEN) {
          ws.send(encodeTextMessage({ type: 'state', keepAlive: true }));
        }
      }, 20000);
    });

    ws.addEventListener('message', async (event) => {
      if (typeof event.data !== 'string') return;
      let msg;
      try {
        msg = decodeTextMessage(event.data);
      } catch {
        return;
      }

      if (msg.type === 'hello') {
        helperConnected = true;
        await chrome.storage.local.set({ helperStatus: 'connected' });
      } else if (msg.type === 'state' && typeof msg.skipSeconds === 'number' && msg.skipSeconds > 0) {
        settings.skipSeconds = msg.skipSeconds;
        await chrome.storage.local.set({ skipSeconds: msg.skipSeconds });
      } else if (msg.type === 'hotkey' && msg.action === 'toggle') {
        await handleToggleRequest(true);
      } else if (msg.type === 'error' && msg.code === 'unauthorized') {
        helperConnected = false;
        await chrome.storage.local.set({ helperStatus: 'unauthorized' });
      }
    });

    ws.addEventListener('close', async () => {
      stopHeartbeat();
      controlWs = null;
      helperConnected = false;
      await chrome.storage.local.set({ helperStatus: 'disconnected' });
      scheduleReconnect();
    });

    ws.addEventListener('error', () => {
      // Close event handles cleanup and backoff.
    });
  } catch {
    helperConnected = false;
    scheduleReconnect();
  }
}

/**
 * Picks target tab: first an audible tab, otherwise the active tab of the last-focused window.
 * @returns {Promise<chrome.tabs.Tab | null>}
 */
async function pickTargetTab() {
  const audibleTabs = await chrome.tabs.query({ audible: true });
  const audiblePlayable = audibleTabs.find((t) => typeof t.id === 'number' && t.url && !t.url.startsWith('chrome://'));
  if (audiblePlayable) return audiblePlayable;

  const activeTabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  const active = activeTabs.find((t) => typeof t.id === 'number');
  return active ?? null;
}

/**
 * @param {boolean} helperReachable
 */
async function handleToggleRequest(helperReachable) {
  await loadSettings();
  const tab = await pickTargetTab();
  if (!tab || typeof tab.id !== 'number') return;
  const tabId = tab.id;

  try {
    await chrome.scripting.executeScript({
      target: { tabId, allFrames: true },
      files: ['content.js'],
    });
  } catch {
    return;
  }

  let probeResults = [];
  try {
    probeResults = await chrome.scripting.executeScript({
      target: { tabId, allFrames: true },
      func: () => {
        // @ts-ignore
        return typeof window.__pipProbeVideo === 'function' ? window.__pipProbeVideo() : null;
      },
    });
  } catch {
    return;
  }

  const activeFrame = probeResults.find((r) => r.result && r.result.active === true);
  if (activeFrame) {
    await chrome.tabs.sendMessage(tabId, { type: 'PIP_STOP' }, { frameId: activeFrame.frameId });
    return;
  }

  const candidates = probeResults
    .filter((r) => r.result && r.result.readyState > 0 && r.result.visibleArea > 0)
    .map((r) => ({
      index: r.frameId,
      playing: Boolean(r.result.playing),
      visibleArea: Number(r.result.visibleArea),
      readyState: Number(r.result.readyState),
    }));

  const winner = selectBestVideo(candidates);
  if (!winner) return;

  await chrome.tabs.sendMessage(
    tabId,
    {
      type: 'PIP_START',
      token: settings.pairingToken,
      skipSeconds: settings.skipSeconds,
      helperReachable: helperReachable && Boolean(settings.pairingToken),
    },
    { frameId: winner.index }
  );
}

chrome.runtime.onInstalled.addListener(() => {
  connectControlSocket();
});

chrome.runtime.onStartup.addListener(() => {
  connectControlSocket();
});

chrome.storage.onChanged.addListener((changes, areaName) => {
  if (areaName !== 'local') return;
  if (changes.pairingToken) {
    if (controlWs) {
      controlWs.close();
      controlWs = null;
    }
    reconnectAttempt = 0;
    connectControlSocket();
  }
  if (changes.skipSeconds && typeof changes.skipSeconds.newValue === 'number') {
    settings.skipSeconds = changes.skipSeconds.newValue;
    if (controlWs && controlWs.readyState === WebSocket.OPEN) {
      controlWs.send(encodeTextMessage({ type: 'state', skipSeconds: settings.skipSeconds }));
    }
  }
});

chrome.commands.onCommand.addListener((command) => {
  if (command === 'toggle-pip') {
    handleToggleRequest(helperConnected);
  }
});

chrome.action.onClicked.addListener(() => {
  chrome.runtime.openOptionsPage();
});

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type === 'GET_STATUS') {
    sendResponse({ connected: helperConnected });
    return false;
  }
  if (message?.type === 'RECONNECT') {
    if (controlWs) {
      controlWs.close();
      controlWs = null;
    }
    reconnectAttempt = 0;
    connectControlSocket();
    sendResponse({ ok: true });
    return false;
  }
  return false;
});

connectControlSocket();
