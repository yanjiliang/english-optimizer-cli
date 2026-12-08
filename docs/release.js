const REPOSITORY = "yanjiliang/english-optimizer-cli";
const GITHUB = "https://github.com";
const RELEASES_URL = `${GITHUB}/${REPOSITORY}/releases`;
const API_URL = `https://api.github.com/repos/${REPOSITORY}/releases?per_page=100`;
const RELEASE_TAG = /^umic-v((0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?)$/;
const HISTORY_LIMIT = 4;
const initializations = new WeakMap();

const COPY = {
  zh: {
    locale: "zh-CN",
    source: "查看源码构建指南",
    download: (format) => `下载 UMic（${format}）`,
    loading: "正在检查 GitHub 上的 macOS 安装包。",
    empty: "当前没有可下载的 macOS 安装包。",
    failed: "暂时无法获取 GitHub 版本信息，可以查看源码构建指南。",
    notes: "发布说明",
    checksums: "SHA-256 校验文件",
  },
  en: {
    locale: "en-US",
    source: "View the build guide",
    download: (format) => `Download UMic (${format})`,
    loading: "Checking GitHub for macOS installers.",
    empty: "No macOS installer is available yet.",
    failed: "Couldn't load release information from GitHub. The build guide is still available.",
    notes: "Release notes",
    checksums: "SHA-256 checksums",
  },
};

function findAsset(assets, tag, name) {
  const asset = assets.find((item) => item?.name === name && item.state !== "new");
  if (typeof asset?.browser_download_url !== "string") return null;

  try {
    const url = new URL(asset.browser_download_url);
    const expectedPath = `/${REPOSITORY}/releases/download/${tag}/${name}`;
    if (url.origin !== GITHUB || url.username || url.password || url.search || url.hash ||
        decodeURIComponent(url.pathname) !== expectedPath) {
      return null;
    }
    return { url: url.href, size: asset.size };
  } catch {
    return null;
  }
}

function readRelease(release) {
  if (release?.draft !== false || release.prerelease !== false) return null;
  const tag = release.tag_name;
  const version = typeof tag === "string" && tag.match(RELEASE_TAG);
  if (!version || version[0] !== tag || !Array.isArray(release.assets)) return null;

  const assetBase = `UMic-${version[1]}-macos-universal`;
  const dmg = findAsset(release.assets, tag, `${assetBase}.dmg`);
  const zip = findAsset(release.assets, tag, `${assetBase}.zip`);
  if (!dmg && !zip) return null;

  return {
    title: `UMic v${version[1]}`,
    version: version.slice(2, 5).map(Number),
    date: Date.parse(release.published_at),
    notes: `${RELEASES_URL}/tag/${encodeURIComponent(tag)}`,
    checksums: findAsset(release.assets, tag, "SHA256SUMS.txt"),
    dmg,
    zip,
  };
}

function compareReleases(a, b) {
  return b.version[0] - a.version[0] || b.version[1] - a.version[1] ||
    b.version[2] - a.version[2] || (b.date || 0) - (a.date || 0);
}

function releaseDetails(release, asset, locale) {
  const details = [release.title];
  if (Number.isFinite(asset.size) && asset.size > 0) {
    const megabytes = new Intl.NumberFormat(locale, { maximumFractionDigits: 1 });
    details.push(`${megabytes.format(asset.size / 1_000_000)} MB`);
  }
  if (Number.isFinite(release.date)) {
    details.push(new Intl.DateTimeFormat(locale, { dateStyle: "medium", timeZone: "UTC" }).format(release.date));
  }
  return details.join(" · ");
}

function releaseCard(document, release, copy) {
  const card = document.createElement("article");
  card.className = "release-item";
  const detail = document.createElement("p");
  detail.className = "release-detail";
  detail.textContent = releaseDetails(release, release.dmg || release.zip, copy.locale);

  const links = document.createElement("div");
  links.className = "release-links";
  for (const [url, label] of [
    [release.dmg?.url, "DMG"],
    [release.zip?.url, "ZIP"],
    [release.notes, copy.notes],
    [release.checksums?.url, copy.checksums],
  ]) {
    if (!url) continue;
    const link = document.createElement("a");
    link.href = url;
    link.textContent = label;
    links.append(link);
  }

  card.append(detail, links);
  return card;
}

export function initReleases(container, { getLanguage }) {
  if (initializations.has(container)) return initializations.get(container);
  const download = container.querySelector("[data-release-download]");
  const label = container.querySelector("[data-release-label]");
  const arrow = container.querySelector("[data-release-arrow]");
  const status = container.querySelector("[data-release-status]");
  const empty = container.querySelector("[data-release-empty]");
  const list = container.querySelector("[data-release-list]");
  const buildGuide = download.getAttribute("href");
  let state = "loading";
  let releases = [];

  function render() {
    const copy = getLanguage() === "en" ? COPY.en : COPY.zh;
    const latest = releases[0];
    const installer = latest?.dmg || latest?.zip;
    arrow.textContent = installer ? "↓" : "↗";
    if (installer) {
      download.href = installer.url;
      label.textContent = copy.download(latest.dmg ? "DMG" : "ZIP");
      status.textContent = releaseDetails(latest, installer, copy.locale);
    } else {
      download.setAttribute("href", buildGuide);
      label.textContent = copy.source;
      status.textContent = copy[state];
    }

    empty.hidden = Boolean(latest);
    empty.textContent = latest ? "" : copy[state];
    list.replaceChildren(...releases.map((release) => releaseCard(container, release, copy)));
  }

  async function load() {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 8_000);
    try {
      const response = await fetch(API_URL, {
        headers: { Accept: "application/vnd.github+json" },
        signal: controller.signal,
      });
      if (!response.ok) throw new Error(`GitHub Releases returned ${response.status}`);
      const data = await response.json();
      if (!Array.isArray(data)) throw new TypeError("GitHub Releases response must be an array");
      releases = data.map(readRelease).filter(Boolean).sort(compareReleases).slice(0, HISTORY_LIMIT);
      state = "empty";
    } catch {
      state = "failed";
    } finally {
      clearTimeout(timeout);
    }
    render();
  }

  initializations.set(container, render);
  render();
  void load();
  return render;
}
