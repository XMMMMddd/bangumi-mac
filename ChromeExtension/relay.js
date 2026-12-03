const { watchThreshold, watchPercent } = globalThis.BangumiMacCoverage;

function sendWatchPercent(value) {
  document.dispatchEvent(new CustomEvent('bangumi-mac:watch-percent', { detail: watchPercent(value) }));
}

document.addEventListener('bangumi-mac:watch-percent-request', async () => {
  try {
    const settings = await chrome.storage.local.get(watchThreshold.key);
    sendWatchPercent(settings[watchThreshold.key]);
  } catch {
    // The page still uses its default if the extension is no longer available.
  }
});

chrome.storage.onChanged.addListener((changes, area) => {
  if (area === 'local' && watchThreshold.key in changes) {
    sendWatchPercent(changes[watchThreshold.key].newValue);
  }
});

document.addEventListener('bangumi-mac:bilibili-progress', event => {
  if (typeof event.detail !== 'string' || event.detail.length > 40000) return;
  try {
    chrome.runtime.sendMessage({ kind: 'progress', progress: JSON.parse(event.detail) }).catch(() => {});
  } catch {
    // The extension may have been reloaded while this page was open.
  }
});

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message?.kind !== 'current-episode' || sender.id !== chrome.runtime.id) return false;

  const eventName = 'bangumi-mac:current-episode-response';
  let episode = null;
  function receive(event) {
    if (typeof event.detail !== 'string' || event.detail.length > 500) return;
    try { episode = JSON.parse(event.detail); } catch { /* Ignore invalid page data. */ }
  }
  document.addEventListener(eventName, receive, { once: true });
  document.dispatchEvent(new Event('bangumi-mac:current-episode-request'));
  document.removeEventListener(eventName, receive);
  reply(episode);
  return false;
});
