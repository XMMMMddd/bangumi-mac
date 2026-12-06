globalThis.BangumiMacBilibiliVideo = (() => {
  const metadata = new Map();
  const positive = value => Number.isSafeInteger(value) && value > 0;
  const clip = /预告|預告|解说|解說|吐槽|速看|一口气|一口氣|剪辑|剪輯|混剪|片段|试看|試看|二创|二創|总集篇|總集篇|総集編|点赞关注|點讚關注|感谢观看|感謝觀看|(?:^|\W)(?:PV|CM|OP|ED|MAD|AMV|recap|trailer)(?:\W|$)/i;
  const episode = /第\s*[0-9０-９]+\s*[集话話]|(?:^|[\s【〖[(（])EP[ ._-]*[0-9０-９]+(?![0-9０-９])/i;
  const episodeTotal = /(?:全|共)\s*([0-9]+)\s*[集话話]/;
  const movie = /剧场版|劇場版|电影|電影|映画|长片|長片|全片|\b(?:movie|film)\b/i;
  const numberedPart = /^\s*(?:(?:P\s*)?[0-9０-９]+|[（(]\s*[0-9０-９]{1,4}\s*[)）])\s*$/i;
  const updateNotice = /^\s*(?:[周週]更|[（(]\s*[周週]更\s*[)）])\s*$/;

  function hasEpisodeHint(title, part) {
    return !clip.test(title) && !clip.test(part) && !updateNotice.test(part) &&
      (episode.test(title) || episode.test(part) || numberedPart.test(part) ||
        episodeTotal.test(title.normalize('NFKC')));
  }

  function detail(id) {
    const initial = window.__INITIAL_STATE__?.videoData;
    if (initial?.bvid === id || ('av' + initial?.aid) === id) {
      if (Array.isArray(initial.pages) && initial.pages.length) return initial;
    }
    const known = metadata.get(id);
    if (known && Date.now() < known.retryAt) return known.value;
    if (metadata.size >= 12) metadata.delete(metadata.keys().next().value);
    const pending = { retryAt: Date.now() + 30_000, value: null };
    metadata.set(id, pending);
    const url = new URL('https://api.bilibili.com/x/web-interface/view');
    url.searchParams.set(id.startsWith('av') ? 'aid' : 'bvid', id.startsWith('av') ? id.slice(2) : id);
    fetch(url, { credentials: 'omit', signal: AbortSignal.timeout(10_000) })
      .then(response => response.ok ? response.json() : null)
      .then(result => {
        const data = result?.data;
        if (result?.code === 0 && (data?.bvid === id || ('av' + data?.aid) === id) && Array.isArray(data.pages)) {
          pending.value = data;
          pending.retryAt = Date.now() + 10 * 60_000;
        }
      })
      .catch(() => {});
    return null;
  }

  function read(player, manifest) {
    const id = location.pathname.match(/^\/video\/(BV[0-9A-Za-z]{10}|av[1-9]\d{0,15})\/?$/)?.[1];
    if (!id) return null;
    const pageNumber = Number(new URLSearchParams(location.search).get('p') ?? 1);
    const data = detail(id);
    if (!positive(pageNumber) || pageNumber > 10000 || !data) return null;
    const page = data.pages.find(part => part.page === pageNumber);
    if (!page || !positive(page.cid)) return null;

    let currentCID = Number(manifest?.cid);
    if (!positive(currentCID)) {
      try { currentCID = Number(player?.getUserParams?.()?.cid); } catch { /* Player is changing parts. */ }
    }
    if (positive(currentCID) && currentCID !== page.cid) return null;

    return { videoID: id, page: pageNumber, cid: page.cid, ...classify(data, page),
      confirmed: currentCID === page.cid };
  }

  function classify(data, page) {
    const title = data.title ?? '';
    const part = page.part ?? '';
    const multipart = data.pages.length > 1;
    const feature = [title, part, data.tname ?? ''].some(label => movie.test(label));
    const declaredEpisodes = Number(title.normalize('NFKC').match(episodeTotal)?.[1]);
    const explicitPart = numberedPart.test(part) || episode.test(part);
    const namedPart = declaredEpisodes > 1 && (part.match(/\p{L}/gu)?.length ?? 0) >= 2;
    const eligible = !clip.test(title) && !clip.test(part) && !updateNotice.test(part) && !(feature && multipart) &&
      (multipart ? explicitPart || namedPart : episode.test(title) || episode.test(part));
    const numberedEpisodes = episode.test(part) &&
      data.pages.some(other => other !== page && episode.test(other.part ?? ''));
    const useEpisodeLimit = eligible && multipart && !feature && (declaredEpisodes > 1 || numberedEpisodes);
    return { eligible, useEpisodeLimit };
  }

  return { read, classify, hasEpisodeHint };
})();
