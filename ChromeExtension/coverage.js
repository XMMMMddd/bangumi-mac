globalThis.BangumiMacCoverage = (() => {
  const uploadEpisodeDuration = 24 * 60;
  const watchThreshold = Object.freeze({ key: 'watchPercent', min: 10, max: 95, step: 5, defaultPercent: 50 });

  function watchPercent(value) {
    const { min, max, step, defaultPercent } = watchThreshold;
    return Number.isInteger(value) && value >= min && value <= max && (value - min) % step === 0
      ? value : defaultPercent;
  }

  function countedDuration(duration, useEpisodeLimit) {
    return useEpisodeLimit === true ? Math.min(duration, uploadEpisodeDuration) : duration;
  }

  function merge(ranges, duration) {
    const valid = ranges
      .filter(range => Array.isArray(range) && range.length === 2 && range.every(Number.isFinite))
      .map(([from, to]) => [Math.max(0, from), Math.min(duration, to)])
      .filter(([from, to]) => to > from)
      .sort(([a], [b]) => a - b);
    const merged = [];
    for (const [from, to] of valid) {
      const last = merged.at(-1);
      if (last && last[1] >= from) last[1] = Math.max(last[1], to);
      else merged.push([from, to]);
    }
    return merged;
  }

  function complete(ranges, duration, useEpisodeLimit, percent = watchThreshold.defaultPercent) {
    const limit = countedDuration(duration, useEpisodeLimit);
    const elapsed = ranges.reduce((total, [from, to]) => total + Math.max(0, Math.min(to, limit) - from), 0);
    return elapsed >= limit * percent / 100;
  }

  function playbackRange(previous, current) {
    if (!previous || !previous.playing || previous.key !== current.key || current.seeking) return null;
    const elapsed = (current.clock - previous.clock) / 1000;
    const advanced = current.position - previous.position;
    if (elapsed <= 0 || elapsed > 4 || advanced <= 0) return null;
    if (advanced > elapsed * previous.rate + 0.6) return null;
    return [previous.position, current.position];
  }

  return { watchThreshold, watchPercent, countedDuration, merge, complete, playbackRange };
})();
