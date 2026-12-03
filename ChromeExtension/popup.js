const statusText = document.querySelector('#status');
const last = document.querySelector('#last');
const refresh = document.querySelector('#refresh');
const mark = document.querySelector('#mark');
const markStatus = document.querySelector('#mark-status');
const episodeStatus = document.querySelector('#episode-status');
const followSection = document.querySelector('#follow-section');
const importButton = document.querySelector('#import-follows');
const followStatus = document.querySelector('#follow-status');
const historyStatus = document.querySelector('#history-status');
const thresholdSlider = document.querySelector('#watch-percent');
const thresholdValue = document.querySelector('#watch-percent-value');
const thresholdError = document.querySelector('#watch-percent-error');
const { watchThreshold, watchPercent } = globalThis.BangumiMacCoverage;
let episodeCheck = 0;

function showWatchPercent() {
  const label = `${thresholdSlider.value}%`;
  thresholdValue.value = label;
  thresholdSlider.setAttribute('aria-valuetext', label);
}

async function loadWatchPercent() {
  const { key, min, max, step } = watchThreshold;
  Object.assign(thresholdSlider, { min, max, step });
  try {
    const settings = await chrome.storage.local.get(key);
    thresholdSlider.value = watchPercent(settings[key]);
    showWatchPercent();
    thresholdSlider.disabled = false;
  } catch {
    thresholdError.textContent = '无法读取观看比例。';
    thresholdError.hidden = false;
  }
}

async function saveWatchPercent() {
  thresholdError.hidden = true;
  try {
    await chrome.storage.local.set({ [watchThreshold.key]: watchPercent(thresholdSlider.valueAsNumber) });
  } catch {
    thresholdError.textContent = '无法保存观看比例，请重试。';
    thresholdError.hidden = false;
  }
}

async function checkEpisode() {
  const checkID = ++episodeCheck;
  mark.disabled = true;
  episodeStatus.textContent = '正在识别当前分集…';
  for (let attempt = 0; attempt < 12 && checkID === episodeCheck; attempt++) {
    const result = await chrome.runtime.sendMessage({ kind: 'episode-status' }).catch(() => null);
    if (checkID !== episodeCheck) return;
    if (result?.detected) {
      episodeStatus.textContent = result.page ? `已识别投稿分 P：P${result.page}` : '已识别当前番剧分集。';
      if (result.manualOnly) {
        episodeStatus.textContent += '（可手动提交）';
      } else if (result.countedMinutes) {
        episodeStatus.textContent += `（按前 ${result.countedMinutes} 分钟计算）`;
      }
      mark.disabled = false;
      return;
    }
    if (attempt < 11) await new Promise(resolve => setTimeout(resolve, 1000));
  }
  if (checkID === episodeCheck) {
    episodeStatus.textContent = '未识别到分集。请打开 B 站播放页，或刷新当前播放页后重试。';
  }
}

function showImportResult(result) {
  followStatus.hidden = !result;
  if (result) {
    followStatus.textContent = result.error ?? `已读取 ${result.count} 部。请到 Mac App 的「导入 B 站追番」核对。`;
  }
}

async function check() {
  refresh.disabled = true;
  try {
    const result = await chrome.runtime.sendMessage({ kind: 'status' });
    statusText.textContent = result.connected ? '已连接 Mac App。' : '未连接。请先注册 Mac App，再回来检查连接。';
    last.textContent = result.lastDelivery ? '最近送达 Mac：' + new Date(result.lastDelivery).toLocaleString() : '';
    followSection.hidden = !result.canImport;
    if (result.historyResult?.error) historyStatus.textContent = result.historyResult.error;
    else historyStatus.textContent = 'B 站历史候选会送到 Mac App 的「待确认」。';
    importButton.disabled = !result.connected || result.importing;
    if (result.importing) {
      followStatus.hidden = false;
      followStatus.textContent = '正在读取 B 站追番列表…';
      setTimeout(check, 1500);
    } else {
      showImportResult(result.followResult);
    }
  } catch {
    statusText.textContent = '无法检查连接，请重试。';
  } finally {
    refresh.disabled = false;
  }
}

async function importFollows() {
  importButton.disabled = true;
  followStatus.hidden = false;
  followStatus.textContent = '正在读取 B 站追番列表…';
  try {
    showImportResult(await chrome.runtime.sendMessage({ kind: 'import-follows' }));
  } catch {
    showImportResult({ error: '读取失败，请刷新追番页后重试。' });
  } finally {
    importButton.disabled = false;
  }
}

async function markCurrent() {
  mark.disabled = true;
  refresh.disabled = true;
  markStatus.hidden = false;
  markStatus.textContent = '正在提交当前分集…';
  try {
    const result = await chrome.runtime.sendMessage({ kind: 'mark-current' });
    switch (result.status) {
    case 'sent':
      markStatus.textContent = '已送达 Mac App，可在「自动同步」查看结果。';
      await check();
      break;
    case 'queued':
      markStatus.textContent = '已保存，连接 Mac App 后会自动重试。';
      break;
    case 'unavailable':
      markStatus.textContent = '未识别到当前分集，请等播放器载入后再试。';
      checkEpisode();
      break;
    default:
      markStatus.textContent = '提交失败，请重试。';
      mark.disabled = false;
    }
  } catch {
    markStatus.textContent = '提交失败，请重试。';
    mark.disabled = false;
  } finally {
    refresh.disabled = false;
  }
}

refresh.addEventListener('click', () => {
  check();
  checkEpisode();
});
mark.addEventListener('click', markCurrent);
importButton.addEventListener('click', importFollows);
thresholdSlider.addEventListener('input', showWatchPercent);
thresholdSlider.addEventListener('change', saveWatchPercent);
loadWatchPercent();
check();
checkEpisode();
