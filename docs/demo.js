"use strict";

const english = document.documentElement.lang === "en";
const percent = new Intl.NumberFormat(document.documentElement.lang, { style: "percent" });
const controls = document.querySelector("#device");
const brightness = document.querySelector("#brightness");
const percentage = document.querySelector("#percentage");
const devices = {
  "monitor-art": { value: 86, symbol: "#display", pixels: "3840 × 2160" },
  "book-art": { value: 72, symbol: "#laptop", pixels: "3024 × 1964" }
};

function render() {
  const active = devices[controls.value];
  document.querySelector("#screen-icon").setAttribute("href", active.symbol);
  document.querySelector("#resolution").textContent = active.pixels;
  percentage.value = percent.format(active.value / 100);
  brightness.value = active.value;
  brightness.style.setProperty("--filled", ((active.value - 10) / 90) * 100 + "%");
  brightness.setAttribute("aria-valuetext", percent.format(active.value / 100));
  for (const [id, entry] of Object.entries(devices)) {
    document.getElementById(id).style.filter = "brightness(" + (0.13 + entry.value / 100) + ")";
  }
}
controls.addEventListener("change", render);
brightness.addEventListener("input", () => {
  devices[controls.value].value = brightness.valueAsNumber;
  render();
});
render();

const digest = document.querySelector("#digest");
const copy = document.querySelector("#copy-hash");
if (navigator.clipboard && /^[\da-f]{64}$/i.test(digest.textContent.trim())) {
  copy.hidden = false;
  copy.addEventListener("click", async () => {
    const status = copy.querySelector("span");
    try {
      await navigator.clipboard.writeText(digest.textContent.trim());
      status.textContent = english ? "Copied" : "Скопировано";
    } catch {
      const area = document.createRange();
      area.selectNodeContents(digest);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(area);
      status.textContent = english ? "Press ⌘C" : "Нажмите ⌘C";
    }
    window.setTimeout(() => { status.textContent = english ? "Copy" : "Скопировать"; }, 2800);
  });
}
