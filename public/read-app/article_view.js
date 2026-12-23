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

// Emails keep their own design, in a frame that can't run scripts. The frame
// grows to its content, so the page around it does the scrolling.
export function emailElement(content, { onKeydown }) {
  assert(content.kind === "document", `a document, got ${content.kind}`);
  const frame = document.createElement("iframe");
  frame.title = "Article";
  frame.className = "block h-[70vh] w-full rounded-lg border border-line bg-white";
  // allow-same-origin only lets this page measure it; without allow-scripts
  // nothing inside can use it.
  frame.setAttribute("sandbox", "allow-same-origin allow-popups allow-popups-to-escape-sandbox");
  frame.srcdoc = emailDocument(content.html);
  frame.addEventListener("load", () => {
    const doc = frame.contentDocument;
    if (!doc?.body) return; // removed meanwhile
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
  });
  return frame;
}
