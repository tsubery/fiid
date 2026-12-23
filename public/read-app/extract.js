import DOMPurify from "dompurify";
import { assert, logger } from "log";

const log = logger("extract");
// Below this a page is most likely a paywall, a consent form or a script shell
const MIN_WORDS = 80;
const WORDS_PER_MINUTE = 230;

let loadingDefuddle = null;
function loadDefuddle() {
  loadingDefuddle ??= new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = document.querySelector('meta[name="defuddle-src"]').content;
    script.onload = () => {
      assert(typeof window.Defuddle === "function", "defuddle.js defines Defuddle");
      resolve(window.Defuddle);
    };
    script.onerror = () => {
      loadingDefuddle = null;
      reject(new Error("Could not load defuddle.js"));
    };
    document.head.append(script);
  });
  return loadingDefuddle;
}

const parse = (html) => new DOMParser().parseFromString(html, "text/html");

export function countWords(html) {
  return parse(html).body.textContent.split(/\s+/).filter(Boolean).length;
}

function resolveUrls(html, base) {
  const doc = parse(html);
  const absolute = (value) => {
    try {
      return new URL(value, base).href;
    } catch {
      return null;
    }
  };
  for (const [selector, attribute] of [["[href]", "href"], ["[src]", "src"], ["[poster]", "poster"]]) {
    for (const element of doc.querySelectorAll(selector)) {
      const url = absolute(element.getAttribute(attribute));
      url ? element.setAttribute(attribute, url) : element.removeAttribute(attribute);
    }
  }
  for (const element of doc.querySelectorAll("[srcset]")) {
    // Candidates are separated by a comma and a space; URLs can hold commas
    const candidates = element.getAttribute("srcset").split(/,\s+/).map((candidate) => {
      const [url, ...size] = candidate.trim().split(/\s+/);
      return [absolute(url), ...size].join(" ");
    });
    element.setAttribute("srcset", candidates.join(", "));
  }
  return doc.body.innerHTML;
}

// Turns the server's answer into what is kept and shown:
//   { kind: "document", html }
//   { kind: "article", html, minutes, partial, reason }
export async function toArticle(content, url) {
  if (content.kind === "document") return content;
  assert(content.kind === "page", `a page to extract from, got ${content.kind}`);

  let extracted = "";
  if (content.html) {
    const Defuddle = await loadDefuddle();
    const started = performance.now();
    try {
      const result = new Defuddle(parse(content.html), { url: content.url }).parse();
      extracted = resolveUrls(result.content, content.url);
      log.info(url, `extracted in ${Math.round(performance.now() - started)}ms`);
    } catch (error) {
      log.error("extraction failed for", url, error);
    }
  }

  // Feeds often carry the whole text, which beats a page behind a paywall
  const extractedWords = countWords(extracted);
  const summary = resolveUrls(content.summary ?? "", url);
  const summaryWords = countWords(summary);
  const useSummary = summaryWords > extractedWords;
  const words = useSummary ? summaryWords : extractedWords;
  log.info(url, { extractedWords, summaryWords, error: content.error });

  return {
    kind: "article",
    html: useSummary ? summary : extracted,
    minutes: Math.max(1, Math.round(words / WORDS_PER_MINUTE)),
    partial: words < MIN_WORDS,
    reason: content.error,
  };
}

const purifier = DOMPurify(window);
purifier.addHook("afterSanitizeAttributes", (node) => {
  if (node.tagName === "A") {
    node.setAttribute("target", "_blank");
    node.setAttribute("rel", "noopener noreferrer");
  }
  if (node.tagName === "IMG") {
    node.setAttribute("loading", "lazy");
    node.setAttribute("referrerpolicy", "no-referrer");
  }
});

// Class, id and data attributes are dropped as well: they could pick up this
// page's styles, or its Stimulus controllers.
export function sanitize(html) {
  const fragment = purifier.sanitize(html, {
    RETURN_DOM_FRAGMENT: true,
    USE_PROFILES: { html: true, mathMl: true, svg: true },
    FORBID_TAGS: ["style", "form", "input", "button", "select", "textarea", "dialog"],
    FORBID_ATTR: ["style", "class", "id", "name"],
    ALLOW_DATA_ATTR: false,
  });
  assert(!fragment.querySelector("script, iframe, object"), "sanitized articles hold no active content");
  return fragment;
}
