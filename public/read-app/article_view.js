import { getContent, SignedOutError } from "api";
import { sanitize, toArticle } from "extract";
import { assert, logger } from "log";
import { loadContent, saveContent } from "store";

const log = logger("article");
const MIN_ZOOM = 0.45;

// How long the server remembers a failed download: ArticlePage::RETRY_FAILED_AFTER
const RETRY_FAILED_MS = 60 * 60 * 1000;
const idle = () => new Promise((resolve) => (window.requestIdleCallback ?? setTimeout)(resolve));

// From this device if it's there, else from the server. Returns null when
// prefetching something the server hasn't downloaded yet.
export async function readArticle(article, { prefetch = false } = {}) {
  const saved = await loadContent(article.id);
  if (saved && !(saved.retryAt < Date.now())) return saved;

  let content;
  try {
    content = await getContent(article.id, { prefetch });
  } catch (error) {
    if (!saved || error instanceof SignedOutError) throw error;
    log.warn("showing the older copy of", article.id, error.message);
    return saved;
  }
  if (content.kind === "pending") return null;
  if (prefetch) await idle(); // extracting takes a moment
  const result = await toArticle(content, article.url);
  // A failed download may work later
  if (result.reason) result.retryAt = Date.now() + RETRY_FAILED_MS;
  await saveContent(article.id, result);
  return result;
}

export function articleElement(content) {
  assert(content.kind === "article", `an article, got ${content.kind}`);
  const element = document.createElement("div");
  element.className = "article-body";
  element.append(sanitize(content.html));
  return element;
}

function emailDocument(html) {
  // Plain text emails are stored as they came
  if (!/<[a-z][^>]*>/i.test(html)) {
    const doc = document.implementation.createHTMLDocument("");
    const text = doc.createElement("pre");
    text.style.cssText = "white-space: pre-wrap; font: 16px/1.6 system-ui, sans-serif; margin: 24px;";
    text.textContent = html;
    doc.body.append(text);
    return doc.documentElement.outerHTML;
  }
  const doc = new DOMParser().parseFromString(html, "text/html");
  doc.querySelectorAll("meta[http-equiv=refresh i], base, script").forEach((element) => element.remove());
  // getAttribute rather than relList: <a> inside inline SVG may lack relList
  for (const link of doc.querySelectorAll("a, area")) {
    link.setAttribute("target", "_blank");
    link.setAttribute("rel", "noopener noreferrer");
  }
  return `<!DOCTYPE html>${doc.documentElement.outerHTML}`;
}

const isDarkTheme = () => document.documentElement.classList.contains("dark");
const isTransparent = (color) => /^rgba\(.*, 0\)$/.test(color);

function isLight(color) {
  const [red, green, blue] = color.match(/[\d.]+/g).map(Number);
  return 0.299 * red + 0.587 * green + 0.114 * blue > 128;
}

// Emails are made for a white page. Turns light backgrounds dark and dark text
// light, keeping the hues. Pictures, and what is dark already, stay as they are.
function darken(doc) {
  const changes = [];
  const change = (element, property, value) => changes.push([element, property, value]);
  const flipped = (color, lightness) => `oklch(from ${color} calc(${lightness}) c h / alpha)`;
  const backgrounds = ["background-color", "border-top-color", "border-right-color", "border-bottom-color", "border-left-color"];
  for (const element of doc.querySelectorAll("html, body, body *")) {
    const style = doc.defaultView.getComputedStyle(element);
    for (const property of backgrounds) {
      const color = style.getPropertyValue(property);
      // White becomes the color of the page around it
      if (!isTransparent(color) && isLight(color)) change(element, property, flipped(color, "0.218 + (1 - l) * 0.8"));
    }
    if (!isLight(style.color)) change(element, "color", flipped(style.color, "0.95 - l * 0.4"));
    // The text on it may no longer be readable
    if (style.backgroundImage !== "none") change(element, "background-image", "none");
  }
  const [root, body] = [doc.documentElement, doc.body].map((element) => doc.defaultView.getComputedStyle(element).backgroundColor);
  if (isTransparent(root) && isTransparent(body)) change(doc.documentElement, "background-color", "var(--paper)");
  doc.documentElement.style.setProperty("--paper", getComputedStyle(document.documentElement).getPropertyValue("--color-paper"));
  // Only now: colors are inherited, so changing one changes what others are
  for (const [element, property, value] of changes) element.style.setProperty(property, value, "important");
  log.info("email darkened,", changes.length, "changes");
}

// Emails keep their own design, in a frame that can't run scripts. The frame
// grows to its content, so the page around it does the scrolling.
export function emailElement(content, { onKeydown }) {
  assert(content.kind === "document", `a document, got ${content.kind}`);
  const frame = document.createElement("iframe");
  frame.title = "Article";
  frame.className = "block h-[70vh] w-full rounded-lg border border-line bg-white dark:bg-paper";
  // allow-same-origin only lets this page measure it; without allow-scripts
  // nothing inside can use it.
  frame.setAttribute("sandbox", "allow-same-origin allow-popups allow-popups-to-escape-sandbox");
  frame.srcdoc = emailDocument(content.html);
  frame.style.visibility = "hidden"; // until it has its colors and size

  const setUp = (doc) => {
    assert(doc.body, "the email has a body");
    if (isDarkTheme()) darken(doc);
    doc.documentElement.style.overflowY = "hidden";
    const fit = () => {
      if (!frame.isConnected) return;
      // Wide newsletters shrink to the screen, as mail apps do
      doc.body.style.zoom = "";
      const wide = Math.max(doc.documentElement.scrollWidth, doc.body.scrollWidth);
      if (wide > frame.clientWidth) doc.body.style.zoom = Math.max(MIN_ZOOM, frame.clientWidth / wide);
      frame.style.height = "0px"; // so that it can shrink too
      frame.style.height = `${doc.documentElement.scrollHeight + 2}px`;
    };
    fit();
    frame.style.visibility = "";
    frame.addEventListener("load", fit);
    doc.querySelectorAll("img").forEach((image) => image.complete || image.addEventListener("load", fit));
    let width = frame.clientWidth;
    new ResizeObserver(() => {
      if (frame.clientWidth === width) return; // our own height change
      width = frame.clientWidth;
      fit();
    }).observe(frame);
    // Shortcuts keep working after a click into the email
    doc.addEventListener("keydown", onKeydown);
    log.info("email shown,", frame.style.height, "zoom", doc.body.style.zoom || 1);
  };
  // The load event would wait for every image
  const whenParsed = () => {
    if (!frame.isConnected) return; // removed meanwhile
    const doc = frame.contentDocument;
    if (doc?.URL === "about:srcdoc" && doc.readyState !== "loading") setUp(doc);
    else requestAnimationFrame(whenParsed);
  };
  requestAnimationFrame(whenParsed);

  const dark = isDarkTheme();
  const themeObserver = new MutationObserver(() => {
    if (frame.isConnected && isDarkTheme() === dark) return;
    themeObserver.disconnect();
    if (frame.isConnected) frame.replaceWith(emailElement(content, { onKeydown }));
  });
  themeObserver.observe(document.documentElement, { attributeFilter: ["class"] });
  return frame;
}
