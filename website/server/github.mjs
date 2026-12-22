// 开源仓库的运营数据：Star、Fork、关注、Issue、Release 下载量，以及（有令牌时）访问量、克隆量和来源。
// GitHub 的访问量只保留 14 天，所以服务端每 6 小时存一次快照，看板才能看更长的趋势。
//
//   GITHUB_REPO   默认 wdb-123/myteam-oss，设为空字符串关闭
//   GITHUB_TOKEN  可选。访问量和克隆量需要仓库管理权限：建一个只授权这个仓库、
//                 「Administration」只读的 fine-grained token。没有令牌时其他数据照常显示。

const API = 'https://api.github.com';

export function createGithub({ repo, token, fetchImpl = globalThis.fetch, ttlMs = 15 * 60_000 } = {}) {
  let cache = null;
  let pending = null;

  async function get(path, { optional = false } = {}) {
    const headers = { Accept: 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28', 'User-Agent': 'myteam-site' };
    if (token) headers.Authorization = `Bearer ${token}`;
    const r = await fetchImpl(API + path, { headers, signal: AbortSignal.timeout(10_000) });
    if (!r.ok) {
      if (optional) return null;
      throw new Error(`GitHub ${r.status}${r.status === 403 || r.status === 429 ? '（请求次数超限，稍后再试或设置 GITHUB_TOKEN）' : ''}`);
    }
    return r.json();
  }

  async function collect() {
    const [info, releases] = await Promise.all([
      get(`/repos/${repo}`),
      get(`/repos/${repo}/releases?per_page=30`),
    ]);
    const rel = (releases || []).map((r) => ({
      tag: r.tag_name,
      name: r.name || r.tag_name,
      published: r.published_at,
      draft: !!r.draft,
      prerelease: !!r.prerelease,
      downloads: (r.assets || []).reduce((n, a) => n + (a.download_count || 0), 0),
      assets: (r.assets || []).map((a) => ({ name: a.name, downloads: a.download_count || 0, size: a.size || 0 })),
    }));
    let traffic = null;
    if (token) {
      const [views, clones, referrers, paths] = await Promise.all([
        get(`/repos/${repo}/traffic/views`, { optional: true }),
        get(`/repos/${repo}/traffic/clones`, { optional: true }),
        get(`/repos/${repo}/traffic/popular/referrers`, { optional: true }),
        get(`/repos/${repo}/traffic/popular/paths`, { optional: true }),
      ]);
      if (views || clones) {
        const day = (t) => String(t).slice(0, 10);
        traffic = {
          views: (views?.views || []).map((v) => ({ day: day(v.timestamp), count: v.count, uniques: v.uniques })),
          clones: (clones?.clones || []).map((v) => ({ day: day(v.timestamp), count: v.count, uniques: v.uniques })),
          views14: { count: views?.count || 0, uniques: views?.uniques || 0 },
          clones14: { count: clones?.count || 0, uniques: clones?.uniques || 0 },
          referrers: (referrers || []).map((r) => ({ ref: r.referrer, count: r.count, uniques: r.uniques })),
          paths: (paths || []).map((p) => ({ path: p.path, title: p.title, count: p.count, uniques: p.uniques })),
        };
      }
    }
    return {
      repo,
      url: info.html_url,
      stars: info.stargazers_count,
      forks: info.forks_count,
      watchers: info.subscribers_count ?? info.watchers_count,
      openIssues: info.open_issues_count,
      pushedAt: info.pushed_at,
      releases: rel,
      releaseDownloads: rel.reduce((n, r) => n + r.downloads, 0),
      traffic,
      hasToken: !!token,
      fetchedAt: Date.now(),
    };
  }

  return {
    enabled: !!repo,
    /** 读取（15 分钟缓存）。force 时跳过缓存。 */
    async read({ force = false } = {}) {
      if (!repo) return null;
      if (!force && cache && Date.now() - cache.fetchedAt < ttlMs) return cache;
      pending ??= collect().then((d) => (cache = d)).finally(() => { pending = null; });
      return pending;
    },
  };
}

/** 把一次读取拆成按天的快照行（北京时间当天记 Star 等总数；访问量和克隆量按 GitHub 给的日期）。 */
export function snapshotRows(data, today) {
  const rows = new Map();
  const row = (day) => rows.get(day) || rows.set(day, { day }).get(day);
  Object.assign(row(today), {
    stars: data.stars, forks: data.forks, watchers: data.watchers,
    open_issues: data.openIssues, release_downloads: data.releaseDownloads,
  });
  for (const v of data.traffic?.views || []) Object.assign(row(v.day), { views: v.count, view_uniques: v.uniques });
  for (const c of data.traffic?.clones || []) Object.assign(row(c.day), { clones: c.count, clone_uniques: c.uniques });
  return [...rows.values()];
}
