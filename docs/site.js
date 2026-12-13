// VMShare 안내 사이트 — 아래 CONFIG 두 가지만 채우면 됩니다.
const CONFIG = {
  // GitHub 저장소 주소 (예: "https://github.com/계정/VMShare").
  // 비워 두면, 사이트가 GitHub Pages(계정.github.io/저장소)에 있을 때 자동으로 알아냅니다.
  repo: "https://github.com/janghwansangai/VMShare",
  // 유튜브 영상 주소 (예: "https://youtu.be/AbCdEfGhIjK"). 비워 두면 '영상 준비 중'이 보입니다.
  youtube: "https://youtu.be/Dj4hnYVUz5M",
};

(function () {
  "use strict";

  function repoUrl() {
    const r = String(CONFIG.repo || "").trim().replace(/\/+$/, "");
    if (/^https:\/\/github\.com\/[A-Za-z0-9-]+\/[A-Za-z0-9._-]+$/.test(r)) return r;
    const host = location.hostname.match(/^([A-Za-z0-9-]+)\.github\.io$/);
    const first = location.pathname.split("/").filter(Boolean)[0];
    if (host && first && /^[A-Za-z0-9._-]+$/.test(first)) return "https://github.com/" + host[1] + "/" + first;
    return "";
  }

  function youtubeId(u) {
    const s = String(u || "").trim();
    if (/^[A-Za-z0-9_-]{11}$/.test(s)) return s;
    const m = s.match(/^https:\/\/(?:www\.|m\.)?(?:youtube\.com\/(?:watch\?(?:.*&)?v=|embed\/|shorts\/|live\/)|youtu\.be\/)([A-Za-z0-9_-]{11})(?:[?&#/].*)?$/);
    return m ? m[1] : "";
  }

  // 내려받기·저장소 링크
  const repo = repoUrl();
  const paths = { zip: "/archive/refs/heads/main.zip", repo: "", issues: "/issues", design: "/blob/main/docs/DESIGN.md" };
  document.querySelectorAll("[data-link]").forEach(function (a) {
    const p = paths[a.getAttribute("data-link")];
    if (repo && p !== undefined) {
      a.href = repo + p;
      if (a.getAttribute("data-link") !== "zip") a.rel = "noopener";
    } else {
      a.classList.add("is-disabled");
      a.setAttribute("aria-disabled", "true");
      a.title = "곧 공개됩니다";
      a.addEventListener("click", function (e) { e.preventDefault(); });
    }
  });

  // 영상: 누르기 전에는 유튜브를 불러오지 않음 (빠르고, 방문 기록이 유튜브로 가지 않음)
  const box = document.getElementById("video-box");
  const id = youtubeId(CONFIG.youtube);
  if (box) {
    const btn = box.querySelector("button");
    if (!id) {
      box.classList.add("is-pending");
      btn.disabled = true;
    } else {
      btn.addEventListener("click", function () {
        const f = document.createElement("iframe");
        f.src = "https://www.youtube-nocookie.com/embed/" + id + "?autoplay=1&rel=0";
        f.title = "VMShare 설치·사용법 영상";
        f.allow = "accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share";
        f.referrerPolicy = "strict-origin-when-cross-origin";
        f.allowFullscreen = true;
        box.replaceChildren(f);
      });
    }
  }

  // 명령어 복사 단추
  document.querySelectorAll("pre[data-copy]").forEach(function (pre) {
    const b = document.createElement("button");
    b.type = "button";
    b.className = "copy";
    b.textContent = "복사";
    b.addEventListener("click", function () {
      const text = pre.querySelector("code").textContent;
      navigator.clipboard.writeText(text).then(function () {
        b.textContent = "복사됨";
        setTimeout(function () { b.textContent = "복사"; }, 1500);
      }, function () { b.textContent = "직접 선택해 복사하세요"; });
    });
    pre.appendChild(b);
  });
})();
