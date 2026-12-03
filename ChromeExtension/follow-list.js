(() => {
  function spaceUser() {
    const match = location.pathname.match(/^\/(\d+)\/bangumi\/?$/);
    const user = Number(match?.[1]);
    return Number.isSafeInteger(user) && user > 0 ? user : null;
  }

  async function get(path, query = {}) {
    const url = new URL(path, 'https://api.bilibili.com');
    url.search = new URLSearchParams(query);
    const response = await fetch(url, { credentials: 'include', signal: AbortSignal.timeout(12000) });
    if (!response.ok) throw new Error(`B 站暂时无法读取（HTTP ${response.status}）。`);
    const result = await response.json();
    if (result.code === -101 || result.code === 53013) {
      throw new Error('请登录 B 站，并打开自己的「追番追剧」页面。');
    }
    if (result.code !== 0 || !result.data) {
      throw new Error(`B 站暂时无法读取（${result.code ?? '响应异常'}），请稍后重试。`);
    }
    return result.data;
  }

  async function readFollowList(userID) {
    const account = await get('/x/web-interface/nav');
    if (account.isLogin !== true || account.mid !== userID) {
      throw new Error('请登录 B 站，并打开自己的「追番追剧」页面。');
    }

    const items = new Map();
    const pageSize = 24;
    let total;
    for (let page = 1; ; page += 1) {
      const data = await get('/x/space/bangumi/follow/list', {
        type: 1, follow_status: 0, pn: page, ps: pageSize, vmid: userID,
      });
      total ??= data.total;
      const expected = Math.min(pageSize, total - (page - 1) * pageSize);
      if (!Number.isSafeInteger(total) || total < 0 || total > 2000 || data.total !== total ||
          data.pn !== page || data.ps !== pageSize || !Array.isArray(data.list) || data.list.length !== expected) {
        throw new Error('B 站返回的追番列表不完整或已发生变化，请重新读取。');
      }
      for (const entry of data.list) {
        const { season_id: seasonID, media_id: media, follow_status: status } = entry;
        const title = typeof entry.title === 'string' ? entry.title.trim() : '';
        if (!Number.isSafeInteger(seasonID) || seasonID <= 0 || items.has(seasonID) || !title ||
            ![1, 2, 3].includes(status)) {
          throw new Error('B 站返回的追番条目有异常，请重新读取。');
        }
        items.set(seasonID, {
          seasonID, mediaID: Number.isSafeInteger(media) && media > 0 ? media : null,
          title: Array.from(title).slice(0, 120).join(''), status,
        });
      }
      if (items.size === total) return { id: crypto.randomUUID(), userID, items: [...items.values()] };
    }
  }

  chrome.runtime.onMessage.addListener((message, sender, reply) => {
    if (sender.id !== chrome.runtime.id || sender.url !== chrome.runtime.getURL('background.js')) return false;
    const userID = spaceUser();
    if (message?.kind === 'follow-available') {
      reply(userID !== null);
      return false;
    }
    if (message?.kind !== 'read-follow-list' || userID === null) return false;
    readFollowList(userID).then(snapshot => reply({ snapshot }), error => {
      reply({ error: error instanceof TypeError || error instanceof SyntaxError || error instanceof DOMException
        ? '读取 B 站追番列表超时或失败，请刷新页面后重试。' : error.message });
    });
    return true;
  });
})();
