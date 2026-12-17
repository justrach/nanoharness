(() => {
  const base = "https://edge.codegraff.com/releases/";
  // Versioned Windows EXEs before 0.2.284 were launchers without the app.
  const installerSince = "0.2.284";
  const fallback = "0.2.283";
  const atLeast = (version, minimum) => {
    const a = version.split(".").map(Number), b = minimum.split(".").map(Number);
    const first = a.findIndex((value, i) => value !== b[i]);
    return first === -1 || a[first] > b[first];
  };
  const ua = navigator.userAgent || "";
  const platform = navigator.userAgentData?.platform || navigator.platform || "";
  const mobile = /Android|iPhone|iPad|iPod/i.test(ua) || navigator.userAgentData?.mobile
    || (/Mac/i.test(platform) && navigator.maxTouchPoints > 1);
  const os = mobile ? null : /Win/i.test(platform) ? "windows"
    : /Mac/i.test(platform) ? "macos" : /Linux/i.test(platform)
    ? (/aarch64|arm64/i.test(`${platform} ${ua}`) ? "linux-arm" : "linux") : null;
  const apply = (version) => {
    const installer = atLeast(version, installerSince);
    const releases = {
      macos: ["macos-arm64.dmg", "Download for macOS", "Apple silicon"],
      windows: installer
        ? ["windows-x86_64.exe", "Download for Windows", "Windows x64 · Installer"]
        : ["windows-x86_64.zip", "Download for Windows", "Windows x64 · Portable ZIP"],
      linux: ["linux-x86_64.tar.gz", "Download for Linux", "Linux x64"],
      "linux-arm": ["linux-aarch64.tar.gz", "Download for Linux", "Linux ARM64"],
    };
    const prefix = `${base}harness-${version}-`;
    // Pin the branded installer to the same release as the displayed version.
    const download = file => file === "windows-x86_64.exe"
      ? `https://github.com/justrach/nanoharness/releases/download/v${version}/CodeGraff-${file}`
      : prefix + file;
    for (const link of document.querySelectorAll("[data-platform-download]")) {
      const target = link.dataset.platformDownload;
      const release = releases[target];
      if (!release) continue;
      link.href = download(release[0]);
      if (target === "windows") link.textContent = installer ? "Installer" : "Portable ZIP";
    }
    const zip = document.getElementById("windows-zip");
    if (zip) {
      zip.href = prefix + "windows-x86_64.zip";
      zip.hidden = !installer;
    }
    for (const id of ["nav-download", "hero-download", "closing-download"]) {
      const link = document.getElementById(id);
      if (!link || !os) continue;
      const [file, label, detail] = releases[os];
      link.href = download(file);
      link.textContent = id === "nav-download" ? "Download" : label;
      link.setAttribute("aria-label", `${label} (${detail})`);
      link.title = detail;
    }
    document.getElementById("ver").textContent = `v${version}`;
  };
  // latest.txt redirects to a cross-origin asset without CORS. Read just
  // the public tag from GitHub and keep the artifact host fixed.
  apply(fallback);
  fetch("https://api.github.com/repos/justrach/nanoharness/releases/latest", { credentials: "omit", referrerPolicy: "no-referrer" })
    .then((r) => r.ok ? r.json() : Promise.reject())
    .then(({ tag_name }) => {
      const version = /^v(\d+\.\d+\.\d+)$/.exec(tag_name)?.[1];
      if (version && atLeast(version, fallback)) apply(version);
    }).catch(() => {});
})();
