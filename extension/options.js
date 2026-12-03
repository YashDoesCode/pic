// @ts-check

const tokenInput = /** @type {HTMLInputElement} */ (document.getElementById('token'));
const skipInput = /** @type {HTMLInputElement} */ (document.getElementById('skipSeconds'));
const saveBtn = /** @type {HTMLButtonElement} */ (document.getElementById('saveBtn'));
const statusText = /** @type {HTMLElement} */ (document.getElementById('statusText'));

/**
 * @param {string} status
 */
function renderStatus(status) {
  switch (status) {
    case 'connected':
      statusText.textContent = 'Connected to pip Helper';
      break;
    case 'unauthorized':
      statusText.textContent = 'Invalid pairing token';
      break;
    case 'missing_token':
      statusText.textContent = 'Paste pairing token from pip Helper menu';
      break;
    default:
      statusText.textContent = 'Helper not connected';
      break;
  }
}

async function init() {
  const stored = await chrome.storage.local.get(['pairingToken', 'skipSeconds', 'helperStatus']);
  if (typeof stored.pairingToken === 'string') {
    tokenInput.value = stored.pairingToken;
  }
  if (typeof stored.skipSeconds === 'number') {
    skipInput.value = String(stored.skipSeconds);
  }
  renderStatus(typeof stored.helperStatus === 'string' ? stored.helperStatus : 'disconnected');

  chrome.runtime.sendMessage({ type: 'GET_STATUS' }, (res) => {
    if (res && res.connected) {
      renderStatus('connected');
    }
  });
}

saveBtn.addEventListener('click', async () => {
  const pairingToken = tokenInput.value.trim();
  const parsed = Number.parseInt(skipInput.value, 10);
  const skipSeconds = Number.isFinite(parsed) && parsed > 0 ? parsed : 10;

  await chrome.storage.local.set({ pairingToken, skipSeconds });
  chrome.runtime.sendMessage({ type: 'RECONNECT' });
  statusText.textContent = 'Saved. Reconnecting...';
});

chrome.storage.onChanged.addListener((changes, areaName) => {
  if (areaName === 'local' && changes.helperStatus) {
    renderStatus(String(changes.helperStatus.newValue || 'disconnected'));
  }
});

init();
