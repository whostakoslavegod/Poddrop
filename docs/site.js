"use strict";

const views = {
  albums: ["The Albums view in Poddrop showing artwork and file sizes on a demo iPod",
    "Browse the artwork already on your player. Filter albums by size to find space for your next transfer."],
  artists: ["The Artists view with album and song counts",
    "Open an artist to see their albums. Go back and the list returns to the same spot."],
  tracks: ["All Songs with square album covers, running times and file sizes",
    "Search by song or artist. If a song has no artwork of its own, Poddrop shows its album cover."],
  settings: ["Poddrop settings with English selected and FLAC conversion set to MP3 at 320 kbps",
    "Choose a language, a format for new FLAC imports and whether to keep audio backups on your Mac."]
};

function select(button) {
  for (const other of button.parentElement.querySelectorAll("button")) {
    other.setAttribute("aria-pressed", String(button === other));
  }
}

for (const button of document.querySelectorAll("[data-view]")) {
  button.addEventListener("click", () => {
    const view = button.dataset.view;
    const image = document.querySelector("#preview");
    select(button);
    image.alt = views[view][0];
    image.classList.toggle("settings", view === "settings");
    image.src = "assets/" + view + ".png";
    document.querySelector(".caption").textContent = views[view][1];
  });
}
for (const button of document.querySelectorAll("[data-model]")) {
  button.addEventListener("click", () => {
    select(button);
    const model = button.dataset.model;
    document.querySelector(".player").src = "assets/" + model + ".png";
    document.querySelector(".cases span").textContent = model === "touch" ? "iPod touch · browse only" : "iPod Classic";
  });
}

// Keep project sites and forks pointed at their own source on GitHub Pages.
if (location.hostname.endsWith(".github.io")) {
  const owner = location.hostname.split(".")[0];
  const repo = location.pathname.split("/")[1];
  if (/^[\w.-]+$/.test(repo)) {
    for (const link of document.querySelectorAll(".repo")) {
      link.href = "https://github.com/" + owner + "/" + repo;
    }
  }
}
