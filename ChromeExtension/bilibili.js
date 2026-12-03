(() => {
  const eventName = 'bangumi-mac:bilibili-progress';
  const coverage = globalThis.BangumiMacCoverage;
  let video = null;
  let active = null;
  let previous = null;
  let listener = null;
  let watchPercent = coverage.watchThreshold.defaultPercent;

  function reading() {
    try {
      const player = window.player;
      const isVideo = location.pathname.startsWith('/video/');
      const media = player?.mediaElement?.() ?? (isVideo &&
        document.querySelector('#bilibili-player video, .bpx-player-container video'));
      if (!(media instanceof HTMLVideoElement)) return null;
      const duration = media.duration;
      if (!Number.isFinite(duration) || duration < 30 || duration > 21600 ||
          media.readyState < HTMLMediaElement.HAVE_METADATA || !media.currentSrc) return null;
      let manifest;
      try { manifest = player?.getManifest?.(); } catch { /* Player is loading. */ }
      if (isVideo) {
        const part = globalThis.BangumiMacBilibiliVideo.read(player, manifest);
        if (!part) return null;
        const { eligible, confirmed, ...identity } = part;
        const id = identity.videoID + ':' + identity.cid;
        if (active?.identity.videoID && active.id !== id && active.media === media &&
            active.src === media.currentSrc && !confirmed) return null;
        return { media, identity, duration, id, src: media.currentSrc,
          key: id + ':' + media.currentSrc, eligible };
      }
      if (!location.pathname.startsWith('/bangumi/play/') || !manifest) return null;
      const ids = [manifest.seasonId, manifest.episodeId, manifest.cid].map(Number);
      if (!ids.every(id => Number.isSafeInteger(id) && id > 0)) return null;
      const [seasonID, episodeID, cid] = ids;
      return { media, identity: { seasonID, episodeID, cid }, duration,
        key: ids.join(':') + ':' + media.currentSrc, eligible: true };
    } catch {
      return null;
    }
  }

  function flush() {
    if (!active?.dirty) return;
    const { identity, duration, ranges } = active;
    document.dispatchEvent(new CustomEvent(eventName, {
      detail: JSON.stringify({ ...identity, duration, ranges }),
    }));
    active.dirty = false;
    active.lastSent = performance.now();
  }

  function sample() {
    const now = reading();
    if (!now?.eligible) {
      previous = null;
      flush();
      return;
    }
    if (video !== now.media) {
      listener?.abort();
      listener = new AbortController();
      video = now.media;
      const options = { signal: listener.signal };
      const interrupt = () => { previous = null; flush(); };
      for (const event of ['seeking', 'seeked', 'emptied', 'loadstart']) {
        video.addEventListener(event, interrupt, options);
      }
      for (const event of ['pause', 'ended', 'ratechange']) {
        video.addEventListener(event, () => { sample(); previous = null; flush(); }, options);
      }
    }
    if (!active || active.key !== now.key || active.identity.useEpisodeLimit !== now.identity.useEpisodeLimit ||
        Math.abs(active.duration - now.duration) > 2) {
      flush();
      active = { ...now, ranges: [], dirty: false, lastSent: performance.now(), completed: false };
      previous = null;
    }

    const current = {
      key: active.key,
      clock: performance.now(),
      position: Math.min(video.currentTime, now.duration),
      playing: !video.paused && !video.ended && !video.seeking && video.playbackRate > 0,
      seeking: video.seeking,
      rate: video.playbackRate,
    };
    const range = coverage.playbackRange(previous, current);
    previous = current;
    if (!range) return;
    active.ranges = coverage.merge([...active.ranges, range], active.duration).slice(-600);
    active.dirty = true;
    const finished = coverage.complete(active.ranges, active.duration, active.identity.useEpisodeLimit, watchPercent);
    if (current.clock - active.lastSent >= 15000 || (finished && !active.completed)) flush();
    active.completed = finished;
  }

  document.addEventListener('bangumi-mac:watch-percent', event => {
    const percent = coverage.watchPercent(event.detail);
    if (watchPercent === percent) return;
    watchPercent = percent;
    if (active) active.completed = false;
  });
  document.dispatchEvent(new Event('bangumi-mac:watch-percent-request'));
  window.setInterval(sample, 1000);
  document.addEventListener('bangumi-mac:current-episode-request', () => {
    const current = reading();
    if (!current) return;
    const { identity, duration, eligible } = current;
    document.dispatchEvent(new CustomEvent('bangumi-mac:current-episode-response', {
      detail: JSON.stringify({ ...identity, duration, eligible }),
    }));
  });
  window.addEventListener('pagehide', flush);
  document.addEventListener('visibilitychange', () => { if (document.hidden) flush(); });
})();
