import { assert, logger } from "log";

const log = logger("api");

// The session ended; only signing in again helps.
export class SignedOutError extends Error {}

export class HttpError extends Error {
  constructor(status, path) {
    super(`${path} answered ${status}`);
    this.status = status;
  }
}

let csrfToken = document.querySelector('meta[name="csrf-token"]')?.content;

// An offline copy of the page can hold a token from an earlier session.
async function refreshCsrfToken() {
  const response = await fetch("/read", { headers: { Accept: "text/html" }, cache: "no-store" });
  if (response.redirected) throw new SignedOutError("Signed out");
  const page = new DOMParser().parseFromString(await response.text(), "text/html");
  csrfToken = page.querySelector('meta[name="csrf-token"]')?.content;
  assert(csrfToken, "the page has a CSRF token");
  log.info("got a new CSRF token");
}

async function request(path, { method = "GET", body, retried = false } = {}) {
  assert(path.startsWith("/"), `same-origin path, got ${path}`);
  const headers = { Accept: "application/json" };
  if (method !== "GET" && csrfToken) headers["X-CSRF-Token"] = csrfToken;
  if (body) headers["Content-Type"] = "application/json";

  const started = performance.now();
  const response = await fetch(path, { method, headers, body: body && JSON.stringify(body) });
  log.info(method, path, response.status, `${Math.round(performance.now() - started)}ms`);

  // require_admin redirects to the login page, which fetch follows
  if (response.redirected && new URL(response.url).pathname === "/login") throw new SignedOutError("Signed out");
  const isJson = response.headers.get("Content-Type")?.includes("json");
  // Rails answers a bad token with an HTML 422; add_url's own 422s are JSON
  if (response.status === 422 && !isJson && !retried) {
    await refreshCsrfToken();
    return request(path, { method, body, retried: true });
  }
  if (response.ok) window.dispatchEvent(new Event("read:reachable"));
  if (response.status === 204) return null;
  if (!response.ok && !(response.status === 422 && isJson)) throw new HttpError(response.status, path);
  assert(isJson, `${path} answers with JSON`);
  return response.json();
}

export async function listArticles({ offset, days }) {
  const query = new URLSearchParams({ offset });
  if (days) query.set("days", days);
  const data = await request(`/read/articles?${query}`);
  assert(Array.isArray(data.articles), "the list has articles");
  return data;
}

export async function getContent(id, { prefetch = false } = {}) {
  const data = await request(`/read/articles/${id}/content${prefetch ? "?prefetch=1" : ""}`);
  assert(["document", "page", "pending"].includes(data.kind), `known content kind, got ${data.kind}`);
  return data;
}

export function setArchived(id, archived) {
  return request(`/read/articles/${id}/archive`, { method: archived ? "POST" : "DELETE" });
}

export function addUrl(url) {
  return request("/admin/reading_list/add_url", { method: "POST", body: { url } });
}
