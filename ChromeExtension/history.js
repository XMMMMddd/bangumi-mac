globalThis.BangumiMacHistory = (() => {
  const coverage = globalThis.BangumiMacCoverage;
  const uploads = globalThis.BangumiMacBilibiliVideo;
  const pageSize = 30;
  const historyPages = 3;
  const positive = value => Number.isSafeInteger(value) && value > 0;
  const animeLabel = /番剧|国创|动画|番劇|國創|動畫/;

  function key(episode) {
    return episode.videoID ? `video:${episode.videoID}:${episode.cid}` : String(episode.episodeID);
  }

  async function get(path, query, credentials = 'omit') {
    const url = new URL(path, 'https://api.bilibili.com');
    url.search = new URLSearchParams(query);
    const response = await fetch(url, { credentials, signal: AbortSignal.timeout(10000) });
    if (!response.ok) throw new Error(`B 站读取失败（HTTP ${response.status}）。`);
    const result = await response.json();
    if (result.code === -101) throw new Error('请在 Chrome 登录手机上使用的 B 站账号。');
    if (result.code !== 0) throw new Error(`B 站读取失败（${result.code ?? '响应异常'}）。`);
    return result.data ?? result.result;
  }

  async function entries() {
    let query = { type: 'all', ps: pageSize };
    const rows = [];
    for (let page = 0; page < historyPages; page++) {
      const data = await get('/x/web-interface/history/cursor', query, 'include');
      if (!Array.isArray(data?.list)) throw new Error('B 站返回的历史记录格式异常。');
      rows.push(...data.list);
      const cursor = data.cursor;
      if (!data.list.length || !positive(cursor?.max) || !positive(cursor?.view_at) ||
          typeof cursor.business !== 'string' ||
          (cursor.max === query.max && cursor.view_at === query.view_at && cursor.business === query.business)) break;
      query = { ...query, max: cursor.max, view_at: cursor.view_at, business: cursor.business };
    }
    return rows;
  }

  function candidate(row, identity, duration, title, label, percent) {
    if (!Number.isFinite(duration) || duration < 30 || duration > 21600 || typeof title !== 'string' || !title.trim()) return null;
    const limit = coverage.countedDuration(duration, identity.useEpisodeLimit);
    const completed = row.progress === -1;
    if (!completed && (row.progress > duration + 5 || row.progress < limit * percent / 100)) return null;
    return {
      ...identity, duration, completed, position: completed ? null : row.progress,
      title: title.slice(0, 160), label: typeof label === 'string' ? label.slice(0, 80) : '',
      mobile: [1, 3, 5, 7].includes(row.history.dt),
    };
  }

  function lookup(metadata, key, path, query) {
    if (!metadata.has(key)) metadata.set(key, get(path, query));
    return metadata.get(key);
  }

  async function animation(row, percent, metadata) {
    const { epid: episodeID, cid } = row.history;
    const seasonID = Number(/^https?:\/\/www\.bilibili\.com\/bangumi\/play\/ss(\d+)(?:[/?#]|$)/i.exec(row.uri)?.[1]);
    if (!positive(episodeID) || !positive(seasonID)) return null;
    const item = candidate(row, { seasonID, episodeID, cid }, row.duration, row.title || '', row.show_title || '', percent);
    if (!item || animeLabel.test(row.badge ?? '')) return item;
    if (!/电影|電影|剧场版|劇場版/.test(row.badge ?? '')) return null;
    const season = await lookup(metadata, 'ss' + seasonID, '/pgc/view/web/season', { season_id: seasonID });
    const animated = [1, 4].includes(season?.type) ||
      (season?.type === 2 && Array.isArray(season.styles) && season.styles.some(style => animeLabel.test(style)));
    return season?.season_id === seasonID && animated ? item : null;
  }

  async function upload(row, percent, metadata) {
    const { bvid: videoID, page: pageNumber, cid, part: partTitle } = row.history;
    if (!/^BV[0-9A-Za-z]{10}$/.test(videoID) || !positive(pageNumber) ||
        !uploads.hasEpisodeHint(row.title || '', partTitle || '')) return null;
    const data = await lookup(metadata, videoID, '/x/web-interface/view', { bvid: videoID });
    if (data?.bvid !== videoID || !Array.isArray(data.pages)) return null;
    const part = data.pages.find(item => item.page === pageNumber && item.cid === cid);
    if (!part) return null;
    const { eligible, useEpisodeLimit } = uploads.classify(data, part);
    if (!eligible || (!useEpisodeLimit && !animeLabel.test(`${row.badge || ''} ${data.tname || ''}`))) return null;
    return candidate(row, { videoID, page: pageNumber, cid, useEpisodeLimit },
      part.duration, data.title || '', `P${pageNumber}`, percent);
  }

  async function readHistory(percent, known) {
    const rows = await entries();
    const videos = rows.filter(row => {
      const record = row?.history;
      if (!positive(record?.cid) || !['pgc', 'archive'].includes(record.business) ||
          (row.progress !== -1 && !positive(row.progress))) return false;
      const id = record.business === 'pgc'
        ? key({ episodeID: record.epid })
        : key({ videoID: record.bvid, cid: record.cid });
      return !known(id);
    });
    const metadata = new Map();
    const items = new Map();
    let failed = 0;
    for (let offset = 0; offset < videos.length; offset += 4) {
      const batch = await Promise.allSettled(videos.slice(offset, offset + 4).map(async row =>
        row.history.business === 'pgc' ? animation(row, percent, metadata) : upload(row, percent, metadata)));
      for (const result of batch) {
        if (result.status === 'rejected') {
          failed++;
        } else if (result.value) {
          const item = result.value;
          const id = key(item);
          if (!items.has(id)) items.set(id, item);
        }
      }
    }
    return { items: [...items.values()], scanned: rows.length, failed };
  }

  return { key, read: readHistory };
})();
