import { assert, logger } from "log";

// Articles kept for reading offline. The browser's Cache holds the content;
// it only exists on https (and localhost), so fall back to memory elsewhere.
const log = logger("store");
const CACHE = "read-articles-v1";
const MAX_ARTICLES = 1000;
const LIST_KEY = "read.list";
const memory = new Map();
const persistent = "caches" in window;
if (!persistent) log.warn("no Cache storage here: articles won't be available offline after a reload");

const key = (id) => `/read/articles/${id}/content`;

export async function loadContent(id) {
  if (!persistent) return memory.get(id) ?? null;
  const response = await (await caches.open(CACHE)).match(key(id));
  return response ? response.json() : null;
}

export async function saveContent(id, content) {
  assert(content?.kind, "content to save has a kind");
  if (!persistent) {
    memory.set(id, content);
    return;
  }
  try {
    const cache = await caches.open(CACHE);
    await cache.put(key(id), new Response(JSON.stringify(content), { headers: { "Content-Type": "application/json" } }));
    const keys = await cache.keys(); // oldest first
    for (const old of keys.slice(0, Math.max(0, keys.length - MAX_ARTICLES))) await cache.delete(old);
  } catch (error) {
    log.warn("could not keep article", id, error); // storage full
  }
}

export async function savedIds() {
  if (!persistent) return new Set(memory.keys());
  const requests = await (await caches.open(CACHE)).keys();
  return new Set(requests.map((request) => Number(new URL(request.url).pathname.split("/")[3])));
}

export function saveList(articles, total) {
  try {
    localStorage.setItem(LIST_KEY, JSON.stringify({ articles, total }));
  } catch (error) {
    log.warn("could not keep the list", error);
  }
}

export function loadList() {
  try {
    const saved = JSON.parse(localStorage.getItem(LIST_KEY));
    return Array.isArray(saved?.articles) ? saved : null;
  } catch (error) {
    log.warn("saved list is unreadable", error);
    return null;
  }
}
