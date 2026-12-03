importScripts('coverage.js', 'bilibili-video.js', 'history.js');

const host = 'io.github.xmmmmddd.bangumi_mac';
const retryAlarm = 'retry-watch-events';
const historyAlarm = 'scan-bilibili-history';
const coverage = globalThis.BangumiMacCoverage;
const history = globalThis.BangumiMacHistory;
const thresholdKey = coverage.watchThreshold.key;
let work = Promise.resolve();
let followImport;
let historyScan;
let lastScanStarted = 0;

async function askActiveTab(kind) {
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (tab?.id == null) return null;
  return chrome.tabs.sendMessage(tab.id, { kind }, { frameId: 0 }).catch(() => null);
}

async function importFollows() {
  const result = await askActiveTab('read-follow-list');
  if (!result?.snapshot) return { error: result?.error ?? '请刷新 B 站「追番追剧」页面后重试。' };
  const response = await chrome.runtime.sendNativeMessage(host, {
    kind: 'follow-list', version: 1, ...result.snapshot,
  });
  if (!response?.ok) return { error: 'Mac App 未收到列表，请更新 App 后重试。' };
  return { count: result.snapshot.items.length };
}

function serial(action) {
  const result = work.then(action);
  work = result.catch(() => {});
  return result;
}

function validMedia(progress) {
  if (!progress || !Number.isSafeInteger(progress.cid) || progress.cid <= 0 ||
      !Number.isFinite(progress.duration) || progress.duration < 30 || progress.duration > 21600) return false;
  if (progress.videoID != null) {
    return /^(?:BV[0-9A-Za-z]{10}|av[1-9]\d{0,15})$/.test(progress.videoID) &&
      Number.isSafeInteger(progress.page) && progress.page >= 1 && progress.page <= 10000;
  }
  return [progress.seasonID, progress.episodeID].every(id => Number.isSafeInteger(id) && id > 0);
}

async function scanHistory() {
  const { watches = {}, historyForwarded = {}, ...settings } =
    await chrome.storage.local.get(['watches', 'historyForwarded', thresholdKey]);
  const percent = coverage.watchPercent(settings[thresholdKey]);
  const { items, scanned, failed } = await history.read(percent,
    key => historyForwarded[key] != null || watches[key]?.delivered === true);
  const candidates = items.filter(validMedia);
  let added = 0;
  if (candidates.length) {
    const payload = candidates.map(({ title, label, position, completed, mobile, useEpisodeLimit, ...media }) => ({
      ...media, version: 2, site: 'bilibili',
      history: { title, label, position, completed, mobile },
    }));
    const result = await chrome.runtime.sendNativeMessage(host, { kind: 'review-history', version: 1, items: payload })
      .catch(() => null);
    if (!result?.ok) throw new Error('观看历史已识别。请打开新版 Mac App 注册扩展连接。');
    added = result.added;
    const now = Date.now();
    for (const item of candidates) historyForwarded[history.key(item)] = now;
    const retained = Object.entries(historyForwarded).sort(([, a], [, b]) => b - a).slice(0, 600);
    await chrome.storage.local.set({ historyForwarded: Object.fromEntries(retained) });
  }
  return { added, scanned, failed };
}

function scheduleHistoryScan() {
  if (historyScan || Date.now() - lastScanStarted < 60_000) return;
  lastScanStarted = Date.now();
  historyScan = scanHistory()
    .catch(error => ({
      error: error instanceof TypeError || error instanceof DOMException || error instanceof SyntaxError
        ? '暂时无法读取 B 站历史，稍后自动重试。' : error.message,
    }))
    .then(historyResult => chrome.storage.session.set({ historyResult }))
    .catch(() => {})
    .finally(() => { historyScan = undefined; });
}

async function startHistoryScan() {
  scheduleHistoryScan();
  if (!await chrome.alarms.get(historyAlarm)) {
    await chrome.alarms.create(historyAlarm, { periodInMinutes: 5 });
  }
}

async function activeEpisode() {
  const episode = await askActiveTab('current-episode');
  return validMedia(episode) ? episode : null;
}

function readyToDeliver(watch) {
  // Older builds qualified watches at 80%. Keep their retries without backfilling partial watches.
  return watch.manual || (watch.ready ?? coverage.complete(watch.ranges, watch.duration, watch.useEpisodeLimit, 80));
}

async function record(progress, manual = false) {
  if (!validMedia(progress) || (!manual && (!Array.isArray(progress.ranges) || progress.ranges.length > 600))) return false;
  const settings = await chrome.storage.local.get(['watches', thresholdKey]);
  const { watches = {} } = settings;
  const key = history.key(progress);
  const old = watches[key];
  if (!manual && (old?.delivered || old?.manual)) return true;
  const sameMedia = old?.cid === progress.cid && Math.abs(old.duration - progress.duration) <= 2;
  const useEpisodeLimit = Boolean(progress.videoID) && progress.useEpisodeLimit === true;
  const storedRanges = sameMedia ? old.ranges ?? [] : [];
  const ranges = coverage.merge([...storedRanges, ...(manual ? [] : progress.ranges)], progress.duration).slice(-600);
  if (!manual && !ranges.length) return false;
  const percent = coverage.watchPercent(settings[thresholdKey]);
  const ready = manual || (sameMedia && readyToDeliver(old)) ||
    coverage.complete(ranges, progress.duration, useEpisodeLimit, percent);
  watches[key] = {
    seasonID: progress.seasonID, episodeID: progress.episodeID, cid: progress.cid,
    videoID: progress.videoID, page: progress.page,
    duration: progress.duration, ranges, manual, useEpisodeLimit, ready, updated: Date.now(),
  };
  const keep = Object.entries(watches)
    .sort(([, a], [, b]) => b.updated - a.updated)
    .slice(0, 120);
  await chrome.storage.local.set({ watches: Object.fromEntries(keep) });
  return ready ? deliver(key) : true;
}

async function deliver(episodeKey) {
  const { watches = {} } = await chrome.storage.local.get('watches');
  const pending = Object.entries(watches).filter(([key, watch]) =>
    (!episodeKey || key === episodeKey) && !watch.delivered && readyToDeliver(watch));
  if (!pending.length) return true;
  for (const [key, watch] of pending) {
    try {
      const result = await chrome.runtime.sendNativeMessage(host, {
        kind: 'watched', version: 1, site: 'bilibili', seasonID: watch.seasonID,
        episodeID: watch.episodeID, videoID: watch.videoID, page: watch.page,
        cid: watch.cid, duration: watch.duration, manual: watch.manual === true,
      });
      if (!result?.ok) throw new Error('Mac App 未收下观看记录');
      const storage = await chrome.storage.local.get('watches');
      storage.watches[key] = { updated: Date.now(), delivered: true };
      await chrome.storage.local.set({ watches: storage.watches, lastDelivery: Date.now() });
    } catch {
      await chrome.alarms.create(retryAlarm, { delayInMinutes: 1 });
      return false;
    }
  }
  return true;
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message?.kind === 'progress' && sender.frameId === 0 && sender.url) {
    const url = new URL(sender.url);
    const progress = message.progress;
    const matches = progress?.videoID ?
      (url.pathname === '/video/' + progress.videoID || url.pathname === '/video/' + progress.videoID + '/') :
      url.pathname.startsWith('/bangumi/play/');
    if (url.origin !== 'https://www.bilibili.com' || !matches) return false;
    serial(() => record(progress)).then(ok => reply({ ok }), () => reply({ ok: false }));
    return true;
  }
  if (sender.url !== chrome.runtime.getURL('popup.html')) return false;
  if (message?.kind === 'episode-status') {
    activeEpisode().then(episode => {
      if (!episode) return reply({ detected: false });
      const limit = coverage.countedDuration(episode.duration, episode.useEpisodeLimit);
      const countedMinutes = episode.eligible && limit < episode.duration ? limit / 60 : undefined;
      reply({ detected: true, page: episode.page, countedMinutes, manualOnly: episode.eligible === false });
    }, () => reply({ detected: false }));
    return true;
  }
  if (message?.kind === 'status') {
    serial(async () => {
      const [connected, canImport] = await Promise.all([
        chrome.runtime.sendNativeMessage(host, { kind: 'ping', version: 1 })
          .then(result => result?.ok === true, () => false),
        askActiveTab('follow-available'),
      ]);
      if (connected) await deliver();
      const { lastDelivery } = await chrome.storage.local.get('lastDelivery');
      const { followResult, historyResult } = await chrome.storage.session.get(['followResult', 'historyResult']);
      return { connected, lastDelivery, canImport: canImport === true, historyResult,
        importing: Boolean(followImport), followResult };
    }).then(reply, () => reply({ connected: false }));
    return true;
  }
  if (message?.kind === 'import-follows') {
    followImport ??= importFollows()
      .catch(() => ({ error: '无法送达 Mac App，请检查连接后重试。' }))
      .then(async result => {
        await chrome.storage.session.set({ followResult: result });
        return result;
      })
      .finally(() => { followImport = undefined; });
    followImport.then(reply, () => reply({ error: '读取失败，请重试。' }));
    return true;
  }
  if (message?.kind === 'mark-current') {
    serial(async () => {
      const episode = await activeEpisode();
      if (!episode) return { status: 'unavailable' };
      return { status: await record(episode, true) ? 'sent' : 'queued' };
    }).then(reply, () => reply({ status: 'failed' }));
    return true;
  }
  return false;
});

chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name === retryAlarm) serial(deliver).catch(() => {});
  if (alarm.name === historyAlarm) scheduleHistoryScan();
});

chrome.runtime.onStartup.addListener(() => {
  serial(deliver).catch(() => {});
  startHistoryScan().catch(() => {});
});
chrome.runtime.onInstalled.addListener(() => { startHistoryScan().catch(() => {}); });
chrome.windows.onCreated.addListener(window => {
  if (!window.incognito && window.type === 'normal') startHistoryScan().catch(() => {});
});
