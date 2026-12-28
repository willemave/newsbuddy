// Screenshot slides as an upright iPhone reader sees them and build JPEG contact sheets.
// The host `look` tool runs this; it is not an agent command.
// usage: node look.mjs <viewer.html> <max-sheets> [from-to]
//        node look.mjs --frames <frame.png>...   (one sheet of PNGs the agent captured itself)
// Slides render with reduced motion, so figures that honor it are shown in their settled state.
// Without a range, only slides whose content (authored HTML without Reveal's runtime state,
// plus referenced local files) has not been shown before are captured. Prints one JSON line
// describing the sheets written under .deckkit/look/. The seen set is written to
// .deckkit/look-state.pending.json; the host commits it only after it has read every sheet.
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

const require = createRequire(import.meta.url);
const { chromium } = require("/opt/newsly-agent/node_modules/playwright");

// 4x2 cells of 240x519 keep each sheet near 1.1 MP, under the ~1.15 MP size at which the model
// provider downscales images, so slide text stays as legible as the pixels allow.
const PER_SHEET = 8;
const COLS = 4;
const THUMB = { width: 240, height: 519 };
const FRAME_MAX_BYTES = 5_000_000;
const [viewer, maxSheetsArg, range] = process.argv.slice(2);
const maxSheets = Math.max(0, Number.parseInt(maxSheetsArg, 10) || 0);
const outDir = ".deckkit/look";
const statePath = ".deckkit/look-state.json";
const pendingPath = ".deckkit/look-state.pending.json";

function localFileDigest(src) {
  if (!src || /^(https?:|data:)/.test(src)) return "";
  const file = path.resolve(path.dirname(viewer), src.split(/[?#]/)[0]);
  try {
    return crypto.createHash("sha1").update(fs.readFileSync(file)).digest("hex");
  } catch {
    return "missing";
  }
}

// Tile PNG frames into one sheet with the same cell geometry as slide sheets.
async function writeSheet(page, cells, file) {
  const rows = Math.ceil(cells.length / COLS);
  const width = COLS * (THUMB.width + 12) + 12;
  const height = rows * (THUMB.height + 36) + 12;
  const html = cells
    .map(
      (cell) =>
        `<figure><figcaption>${cell.label.replace(/[<&]/g, "")}</figcaption>` +
        `<img src="data:image/png;base64,${cell.data}"></figure>`,
    )
    .join("");
  await page.setViewportSize({ width, height });
  await page.setContent(
    `<style>body{margin:0;padding:12px 0 0 12px;background:#d9d4c8;display:grid;` +
      `grid-template-columns:repeat(${COLS},${THUMB.width}px);gap:0 12px;font:13px monospace}` +
      `figure{margin:0 0 12px}figcaption{height:22px;color:#1c1b18;overflow:hidden;white-space:nowrap}` +
      `img{width:${THUMB.width}px;height:${THUMB.height}px;display:block;object-fit:contain;background:#fff}</style>${html}`,
    { waitUntil: "load" },
  );
  await page.screenshot({ path: file, type: "jpeg", quality: 72 });
}

if (viewer === "--frames") {
  const frames = process.argv.slice(3);
  if (frames.length === 0 || frames.length > PER_SHEET) {
    console.error(`--frames takes 1 to ${PER_SHEET} PNG files`);
    process.exit(2);
  }
  const cells = frames.map((file) => {
    // lstat: a symlink could point the host at files outside the workspace.
    const stat = fs.lstatSync(file, { throwIfNoEntry: false });
    if (!stat || !stat.isFile()) throw new Error(`frame is not a regular file: ${file}`);
    if (stat.size > FRAME_MAX_BYTES) throw new Error(`frame is larger than 5 MB: ${file}`);
    const bytes = fs.readFileSync(file);
    if (!bytes.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) {
      throw new Error(`frame is not a PNG: ${file}`);
    }
    return { label: path.basename(file), data: bytes.toString("base64") };
  });
  fs.rmSync(outDir, { recursive: true, force: true });
  fs.mkdirSync(outDir, { recursive: true });
  const browser = await chromium.launch();
  try {
    const file = `${outDir}/sheet-1.jpg`;
    await writeSheet(await browser.newPage({ deviceScaleFactor: 1 }), cells, file);
    console.log(
      JSON.stringify({ slide_count: 0, captured: [], unchanged: 0, deferred: [], sheets: [{ file, slides: [] }], page_errors: [] }),
    );
  } finally {
    await browser.close();
  }
  process.exit(0);
}

const seenBefore = (() => {
  try {
    return new Set(JSON.parse(fs.readFileSync(statePath, "utf8")).seen || []);
  } catch {
    return new Set();
  }
})();
fs.rmSync(outDir, { recursive: true, force: true });
fs.mkdirSync(outDir, { recursive: true });

const browser = await chromium.launch();
const errors = [];
try {
  const page = await browser.newPage({
    viewport: { width: 390, height: 844 },
    deviceScaleFactor: 1,
    isMobile: true,
    hasTouch: true,
    reducedMotion: "reduce",
  });
  page.setDefaultTimeout(15000);
  page.on("pageerror", (error) => errors.push(String(error).slice(0, 300)));
  page.on("requestfailed", (request) => errors.push(`failed: ${request.url()}`.slice(0, 300)));
  await page.goto(pathToFileURL(path.resolve(viewer)).href, { waitUntil: "load" });
  await page.waitForFunction(() => window.Reveal && Reveal.isReady());
  await page.evaluate(() => document.fonts.ready);
  await page.waitForTimeout(500);

  // Hash authored content only: Reveal adds position-dependent state (present/past/future,
  // display styles, hidden, aria-hidden, index attributes) that would mark unchanged slides.
  const slides = await page.evaluate(() => {
    const runtimeClasses = ["present", "past", "future", "visible", "current-fragment", "stack"];
    const slideRuntimeAttributes = ["style", "hidden", "aria-hidden", "data-index-h", "data-index-v", "data-previous-indexv"];
    return Reveal.getSlides().map((slide) => {
      const clone = slide.cloneNode(true);
      clone.querySelectorAll("section").forEach((nested) => nested.remove());
      slideRuntimeAttributes.forEach((name) => clone.removeAttribute(name));
      for (const node of [clone, ...clone.querySelectorAll("*")]) {
        runtimeClasses.forEach((name) => node.classList.remove(name));
        if (node.getAttribute("class") === "") node.removeAttribute("class");
        if (node.hasAttribute("data-src")) node.removeAttribute("src");
        if (node.classList.contains("fragment")) node.removeAttribute("style");
      }
      return {
        id: slide.id || "",
        html: clone.outerHTML,
        srcs: Array.from(clone.querySelectorAll("[src],[data-src]"), (node) => node.getAttribute("src") || node.getAttribute("data-src")),
      };
    });
  });
  const hashes = slides.map((slide) => {
    const digest = crypto.createHash("sha1").update(slide.html);
    slide.srcs.forEach((src) => digest.update(localFileDigest(src)));
    return digest.digest("hex");
  });

  let wanted;
  if (range) {
    const [from, to] = range.split("-").map(Number);
    wanted = slides.map((_, i) => i + 1).filter((n) => n >= from && n <= (to || from));
  } else {
    wanted = slides.map((_, i) => i + 1).filter((n) => !seenBefore.has(hashes[n - 1]));
  }
  const limit = maxSheets * PER_SHEET;
  const captured = wanted.slice(0, limit);
  const deferred = wanted.slice(limit);

  const shots = [];
  for (const n of captured) {
    const frags = await page.evaluate(async (index) => {
      const slide = Reveal.getSlides()[index];
      const at = Reveal.getIndices(slide);
      const count = slide.querySelectorAll(".fragment").length;
      Reveal.slide(at.h, at.v, count ? 999 : undefined);
      await new Promise((resolve) => setTimeout(resolve, 150));
      return count;
    }, n - 1);
    const png = await page.screenshot({ type: "png" });
    shots.push({ n, id: slides[n - 1].id, frags, data: png.toString("base64") });
  }

  const sheets = [];
  const sheetPage = await browser.newPage({ deviceScaleFactor: 1 });
  for (let start = 0; start < shots.length; start += PER_SHEET) {
    const batch = shots.slice(start, start + PER_SHEET);
    const file = `${outDir}/sheet-${sheets.length + 1}.jpg`;
    await writeSheet(sheetPage, batch.map((shot) => ({ label: `${shot.n} #${shot.id}`, data: shot.data })), file);
    sheets.push({ file, slides: batch.map((shot) => shot.n) });
  }

  // Propose only what the model is about to see; deferred slides stay unseen. Keep the set
  // bounded to hashes still present in the deck.
  const current = new Set(hashes);
  const seen = [...seenBefore].filter((hash) => current.has(hash));
  captured.forEach((n) => seen.push(hashes[n - 1]));
  fs.writeFileSync(pendingPath, JSON.stringify({ seen: [...new Set(seen)] }));

  console.log(
    JSON.stringify({
      slide_count: slides.length,
      captured,
      unchanged: range ? 0 : slides.length - wanted.length,
      deferred,
      sheets,
      page_errors: errors.slice(0, 10),
    }),
  );
} finally {
  await browser.close();
}
