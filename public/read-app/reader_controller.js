import { Controller } from "stimulus";
import { addUrl, HttpError, listArticles, SignedOutError } from "api";
import { articleElement, emailElement, readArticle } from "article_view";
import { assert, logger } from "log";
import * as outbox from "outbox";
import { readSettings } from "settings_controller";
import { loadList, savedIds, saveList } from "store";

const log = logger("reader");
const wideScreen = matchMedia("(min-width: 64rem)");
// Lists overlap a little, in case it changed on the server; ids are compared
const OVERLAP = 5;
const LOAD_AHEAD_PX = 600;
const MAX_RELOADED = 200;
const PREFETCH_COUNT = 500; // less than what store.js keeps
const PREFETCH_PARALLEL = 4;
const PREFETCH_TRIES = 20; // per article, while the server is still downloading it
const PREFETCH_RETRY_MS = 3000;
const SWIPE_PX = 90;
const TOAST_MS = 6000;
const RECONNECT_EVERY_MS = 10000; // only does something when disconnected
const RECONNECT_MIN_MS = 5000; // a server that keeps failing isn't hammered

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const idle = () => new Promise((resolve) => (window.requestIdleCallback ?? setTimeout)(resolve));

export class ReaderController extends Controller {
  static targets = [
    "list", "item", "count", "listLoading", "sentinel", "listMessage", "offline", "signedOut",
    "scroll", "title", "source", "meta", "body", "empty", "article",
    "previous", "next", "archive", "original", "originalLink", "partial", "partialReason",
    "toast", "toastText", "undo", "addDialog", "addUrl", "addError",
  ];

  connect() {
    this.articles = [];
    this.expanded = new Set(); // ids; a group with any of them is open
    this.headers = new Map(); // article id => the header of its group
    this.currentId = null;
    this.total = 0;
    this.hasMore = false;
    this.loading = null;
    this.prefetching = false;
    this.onKeydown = this.keydown.bind(this);
    this.onReconnect = this.reconnect.bind(this);
    this.onPopstate = this.popstate.bind(this);
    document.addEventListener("keydown", this.onKeydown);
    this.reconnectedAt = 0;
    window.addEventListener("online", this.onReconnect);
    window.addEventListener("read:reachable", this.onReconnect);
    document.addEventListener("visibilitychange", this.onReconnect);
    this.reconnectTimer = setInterval(this.onReconnect, RECONNECT_EVERY_MS);
    window.addEventListener("popstate", this.onPopstate);

    this.observer = new IntersectionObserver(
      (entries) => entries.some((entry) => entry.isIntersecting) && this.hasMore && this.load(),
      { rootMargin: `${LOAD_AHEAD_PX}px` },
    );
    this.observer.observe(this.sentinelTarget);
    this.start();
  }

  disconnect() {
    document.removeEventListener("keydown", this.onKeydown);
    window.removeEventListener("online", this.onReconnect);
    window.removeEventListener("read:reachable", this.onReconnect);
    document.removeEventListener("visibilitychange", this.onReconnect);
    clearInterval(this.reconnectTimer);
    window.removeEventListener("popstate", this.onPopstate);
    this.observer.disconnect();
  }

  // What this device remembers is shown at once, and then brought up to date
  async start() {
    this.flush();
    const wanted = history.state?.article;
    this.useSavedList();
    const remembered = this.articles.length > 0;
    if (remembered) this.openAtStart(wanted);

    await this.load({ reset: true });
    const gone = this.currentId !== null && !this.find(this.currentId); // archived elsewhere
    if (!remembered || gone) this.openAtStart(wanted);
  }

  openAtStart(id) {
    const open = this.find(id); // after a reload, stay in the article that was open
    if (open) this.show(open);
    else if (wideScreen.matches && this.articles.length) this.show(this.articles[0]);
    else this.showList();
  }

  // --- The list

  // Resolves to whether there were new articles
  load({ reset = false } = {}) {
    this.loading ??= this.fetchList(reset).finally(() => {
      this.loading = null;
      this.showLoading();
    }).then((added) => {
      if (added) this.loadIfNearEnd();
      return added;
    });
    this.showLoading();
    return this.loading;
  }

  showLoading() {
    for (const target of this.listLoadingTargets) target.hidden = !this.loading;
    this.showListMessage();
  }

  showListMessage() {
    this.listMessageTarget.hidden = this.articles.length > 0 || this.hasMore || Boolean(this.loading);
  }

  // Closed groups make for a short list, and the observer only reports when the
  // sentinel comes into view, not that it still is.
  loadIfNearEnd() {
    if (!this.hasMore || this.loading) return;
    const sentinel = this.sentinelTarget;
    const visible = sentinel.offsetParent !== null; // on a phone the article covers the list
    const near = visible && sentinel.getBoundingClientRect().top < window.innerHeight + LOAD_AHEAD_PX;
    if (near || this.articles.length < 10) this.load();
  }

  async fetchList(reset) {
    // Starting over must not shorten the list someone is looking at
    const atLeast = reset ? Math.min(this.articles.length, MAX_RELOADED) : 0;
    try {
      const days = readSettings().days;
      let loaded = reset ? 0 : this.articles.length + outbox.archivedCount();
      const received = [];
      let data;
      let scrapeFeeds = [];
      do {
        data = await listArticles({ offset: Math.max(0, loaded - OVERLAP), days });
        if (loaded === 0) scrapeFeeds = data.scrape_feeds;
        received.push(...data.articles);
        loaded = received.length;
      } while (data.has_more && data.articles.length > OVERLAP && loaded < atLeast);
      this.offlineTarget.hidden = true;
      if (reset) this.articles = [];
      const known = new Set(this.articles.map((article) => article.id));
      const added = received.filter(({ id }) => !outbox.wantsArchived(id) && !known.has(id) && known.add(id));
      this.articles.push(...added);
      this.hasMore = data.has_more;
      this.total = Math.max(this.articles.length, data.total - outbox.archivedCount());
      log.info(`list: ${added.length} added, ${this.articles.length} of ${this.total} loaded`);
      if (reset) this.openScrapeFeeds(scrapeFeeds);
      this.changed();
      this.prefetch();
      return added.length > 0;
    } catch (error) {
      this.failed(error);
      if (reset && !this.articles.length) this.useSavedList();
      return false;
    }
  }

  useSavedList() {
    const saved = loadList();
    log.info("saved list has", saved?.articles.length ?? 0);
    this.articles = (saved?.articles ?? []).filter((article) => !outbox.wantsArchived(article.id));
    this.total = Math.max(this.articles.length, (saved?.total ?? 0) - outbox.archivedCount());
    this.hasMore = false;
    this.render();
  }

  // After anything that changes this.articles
  changed() {
    saveList(this.articles, this.total);
    this.render();
    this.loadIfNearEnd();
  }

  // Elements that stay are left alone: replacing one between the touch and the
  // click of a tap would lose the tap.
  render() {
    this.articles = gatherSenders(this.articles);
    const rows = new Map(this.itemTargets.map((row) => [Number(row.dataset.id), row]));
    const headers = new Map();
    const elements = [];
    const groups = runsBy(groupOf, this.articles);
    const lastRun = new Set(runsBy(feedOf, this.articles).at(-1)); // may go on in what isn't loaded
    for (const group of groups) {
      const grouped = group.length > 1;
      const open = !grouped || this.isExpanded(group);
      if (grouped) {
        const more = this.hasMore && lastRun.has(group[0]) && (group[0].email || group === groups.at(-1));
        const header = group.map(({ id }) => this.headers.get(id)).find((known) => known && !elements.includes(known))
          ?? this.newHeader();
        this.fillHeader(header, group, { open, more });
        for (const { id } of group) headers.set(id, header);
        elements.push(header);
      }
      for (const article of group) {
        const row = rows.get(article.id) ?? this.newRow(article);
        row.hidden = !open;
        row.toggleAttribute("data-grouped", grouped);
        elements.push(row);
      }
    }
    this.headers = headers;

    const keep = new Set(elements);
    for (const child of [...this.listTarget.children]) keep.has(child) || child.remove();
    elements.forEach((element, position) => {
      const present = this.listTarget.children[position];
      if (present !== element) this.listTarget.insertBefore(element, present ?? null);
    });
    assert(this.listTarget.children.length === elements.length, "one element per article and group");
    this.countTarget.textContent = this.total || "";
    this.showListMessage();
    this.highlight();
  }

  newHeader() {
    return document.getElementById("group-template").content.firstElementChild.cloneNode(true);
  }

  fillHeader(header, group, { open, more }) {
    const [first] = group;
    header.dataset.group = first.id;
    header.querySelector("[data-slot=source]").textContent = (first.email && first.author) || first.source;
    header.querySelector("[data-slot=size]").textContent = `${group.length}${more ? "+" : ""}`;
    header.querySelector("[data-slot=title]").textContent = first.title;
    header.querySelector("[data-slot=date]").textContent = shortDate(first.date);
    header.querySelector("button").setAttribute("aria-expanded", open);
    header.toggleAttribute("data-open", open);
  }

  isExpanded(group) {
    return group.some(({ id }) => this.expanded.has(id));
  }

  // Opening a group also opens its first article
  toggleGroup(event) {
    const id = Number(event.target.closest("[data-group]")?.dataset.group);
    const group = runsBy(groupOf, this.articles).find((articles) => articles[0].id === id);
    assert(group?.length > 1, `a group that starts with ${id}`);
    const open = !this.isExpanded(group);
    log.info(open ? "opening" : "closing", "the group of", group.length, groupOf(group[0]));
    for (const article of group) open ? this.expanded.add(article.id) : this.expanded.delete(article.id);
    this.render();
    if (!open) this.loadIfNearEnd();
    else if (!group.some((article) => article.id === this.currentId)) this.openArticle(group[0]);
  }

  newRow(article) {
    const row = document.getElementById("item-template").content.firstElementChild.cloneNode(true);
    row.dataset.id = article.id;
    row.querySelector("[data-slot=title]").textContent = article.title;
    row.querySelector("[data-slot=source]").textContent = article.source;
    row.querySelector("[data-slot=date]").textContent = shortDate(article.date);
    row.querySelector("[data-slot=archive]").setAttribute("aria-label", `Archive ${article.title}`);
    return row;
  }

  highlight() {
    for (const item of this.itemTargets) {
      const current = Number(item.dataset.id) === this.currentId;
      item.toggleAttribute("data-current", current);
      item.querySelector("[data-slot=open]").setAttribute("aria-current", current);
    }
    // A closed group stands for the article inside
    const closed = this.headers.get(this.currentId);
    for (const header of new Set(this.headers.values())) {
      header.toggleAttribute("data-current", header === closed && !header.hasAttribute("data-open"));
    }
    const index = this.index(this.currentId);
    this.previousTarget.disabled = index <= 0;
    this.nextTarget.disabled = index < 0 || index >= this.articles.length - 1;
    this.archiveTarget.disabled = index < 0;
  }

  index(id) {
    return this.articles.findIndex((article) => article.id === id);
  }

  find(id) {
    return this.articles.find((article) => article.id === id);
  }

  idOf(event) {
    const id = Number(event.target.closest("[data-id]")?.dataset.id);
    assert(this.find(id), `a listed article, got ${id}`);
    return id;
  }

  // --- Opening articles

  open(event) {
    this.openArticle(this.find(this.idOf(event)));
  }

  openArticle(article) {
    // On a phone the article covers the list, so "back" should return to it
    if (this.element.dataset.view === "list" && !wideScreen.matches) history.pushState({ pushed: true }, "");
    this.show(article);
  }

  async show(article) {
    assert(article?.id, "an article to show");
    log.info("showing", article.id, article.title);
    this.currentId = article.id;
    history.replaceState({ article: article.id, pushed: history.state?.pushed }, "");
    this.element.dataset.view = "article";
    this.emptyTarget.hidden = true;
    this.articleTarget.hidden = false;
    this.partialTarget.hidden = true;
    this.titleTarget.textContent = article.title;
    this.sourceTarget.textContent = article.source;
    document.title = article.title;
    this.showMeta(article);
    this.showOriginal(article);
    this.bodyTarget.replaceChildren(this.loadingElement(article));
    this.scrollTarget.scrollTop = 0;
    this.expanded.add(article.id);
    this.render();
    this.itemTargets.find((item) => Number(item.dataset.id) === article.id)?.scrollIntoView({ block: "nearest" });

    let content;
    try {
      content = await readArticle(article);
    } catch (error) {
      if (this.currentId !== article.id) return;
      this.failed(error);
      content = { kind: "article", html: "", partial: true, reason: error.message };
    }
    if (this.currentId !== article.id) return; // moved on meanwhile

    if (content.kind === "document") {
      this.bodyTarget.replaceChildren(emailElement(content, { onKeydown: this.onKeydown }));
    } else {
      this.bodyTarget.replaceChildren(articleElement(content));
      this.showMeta(article, content.html && !content.partial ? content.minutes : null);
      this.partialTarget.hidden = !content.partial;
      this.partialReasonTarget.textContent = content.reason ? ` (${content.reason})` : "";
    }
    // Close to the end of what is loaded
    if (this.hasMore && this.index(article.id) >= this.articles.length - 10) this.load();
    else this.prefetch();
  }

  loadingElement(article) {
    const element = document.getElementById("loading-template").content.cloneNode(true);
    const site = !article.email && URL.canParse(article.url) && new URL(article.url).hostname.replace(/^www\./, "");
    const from = site ? ` from ${site}` : "";
    element.querySelector("[data-slot=text]").textContent = `Loading${from}…`;
    return element;
  }

  showMeta(article, minutes) {
    const parts = [
      article.author !== article.source && article.author,
      new Date(article.date).toLocaleDateString(undefined, { year: "numeric", month: "long", day: "numeric" }),
      minutes && `${minutes} min read`,
    ];
    this.metaTarget.textContent = parts.filter(Boolean).join(" · ");
  }

  showOriginal(article) {
    // The url comes from feeds; the server only accepts http(s), check anyway
    const safe = /^https?:\/\//i.test(article.url);
    this.originalTarget.hidden = !safe;
    for (const link of [this.originalTarget, this.originalLinkTarget]) {
      safe ? (link.href = article.url) : link.removeAttribute("href");
    }
  }

  showList() {
    this.element.dataset.view = "list";
    this.currentId = null;
    this.articleTarget.hidden = true;
    this.emptyTarget.hidden = false;
    this.bodyTarget.replaceChildren();
    document.title = "Reading list";
    history.replaceState(null, "");
    this.highlight();
  }

  popstate(event) {
    const article = this.find(event.state?.article);
    log.info("back/forward to", event.state?.article ?? "the list");
    article ? this.show(article) : this.showList();
  }

  back() {
    history.state?.pushed ? history.back() : this.showList();
  }

  previous() {
    this.move(-1);
  }

  next() {
    this.move(1);
  }

  move(step) {
    const article = this.articles[this.index(this.currentId) + step];
    if (this.currentId !== null && article) this.show(article);
  }

  // --- Archiving

  archiveCurrent() {
    if (this.currentId !== null) this.archive(this.currentId);
  }

  archiveItem(event) {
    this.archive(this.idOf(event));
  }

  archive(id) {
    const index = this.index(id);
    assert(index >= 0, `article ${id} is in the list`);
    const wasCurrent = this.currentId === id;
    const [article] = this.articles.splice(index, 1);
    // What took its place, or the last one. Not by index: the list may be regrouped
    const next = this.articles[Math.min(index, this.articles.length - 1)];
    this.total = Math.max(0, this.total - 1);
    outbox.setWanted(id, true);
    log.info("archived", id, article.title);
    this.changed();
    if (wasCurrent) next ? this.show(next) : this.showList();
    this.undoable = { article, index, wasCurrent };
    this.toast("Archived", { undo: true });
    this.flush();
  }

  undo() {
    assert(this.undoable, "something to undo");
    const { article, index, wasCurrent } = this.undoable;
    this.undoable = null;
    this.toastTarget.hidden = true;
    this.articles.splice(Math.min(index, this.articles.length), 0, article);
    this.total++;
    outbox.setWanted(article.id, false);
    log.info("restored", article.id);
    this.changed();
    if (wasCurrent) this.show(article);
    this.flush();
  }

  async flush() {
    try {
      if (!(await outbox.flush())) this.offlineTarget.hidden = false;
    } catch (error) {
      this.failed(error);
    }
  }

  // Browsers don't always report coming back online. So this runs on that event,
  // but also now and then, when the app is looked at again, and when any request
  // succeeds. Loading the list is what hides the notice.
  async reconnect() {
    if (this.offlineTarget.hidden && outbox.isEmpty()) return;
    if (document.visibilityState !== "visible" || Date.now() - this.reconnectedAt < RECONNECT_MIN_MS) return;
    this.reconnectedAt = Date.now();
    log.info("trying to reconnect");
    await this.flush(); // may be an attempt that began, and failed, while offline
    if (!outbox.isEmpty()) await this.flush();
    await this.load({ reset: this.currentId === null || !this.articles.length });
  }

  // --- Swiping a row to the left archives it

  touchstart(event) {
    if (event.touches.length !== 1) return (this.swipe = null);
    const row = event.target.closest("[data-id]");
    const { clientX: x, clientY: y } = event.touches[0];
    this.swipe = { row, content: row.querySelector("[data-slot=row]"), x, y, dx: 0, sideways: null };
  }

  touchmove(event) {
    if (!this.swipe) return;
    const dx = event.touches[0].clientX - this.swipe.x;
    const dy = event.touches[0].clientY - this.swipe.y;
    if (this.swipe.sideways === null && Math.hypot(dx, dy) > 10) this.swipe.sideways = Math.abs(dx) > Math.abs(dy) * 1.5;
    if (!this.swipe.sideways) return;
    this.swipe.dx = Math.min(0, dx);
    this.swipe.row.toggleAttribute("data-swiping", true);
    this.swipe.content.style.transition = "none";
    this.swipe.content.style.transform = `translateX(${this.swipe.dx}px)`;
  }

  touchend(event) {
    const swipe = this.swipe;
    this.swipe = null;
    if (!swipe?.sideways) return;
    if (event.cancelable) event.preventDefault(); // not a tap
    setTimeout(() => swipe.row.removeAttribute("data-swiping"), 200); // once it slid back
    swipe.content.style.transition = "";
    swipe.content.style.transform = "";
    if (event.type === "touchend" && swipe.dx <= -SWIPE_PX) this.archive(Number(swipe.row.dataset.id));
  }

  // --- Keyboard: the same keys as on the older page

  keydown(event) {
    if (event.ctrlKey || event.metaKey || event.altKey || event.defaultPrevented) return;
    if (event.target.closest?.("input, textarea, select, dialog")) return;
    // Enter on a focused button or link is that button's
    if (event.key === "Enter" && event.target.closest?.("button, a")) return;
    const action = {
      j: this.previous, ArrowLeft: this.previous,
      k: this.next, ArrowRight: this.next,
      a: this.archiveCurrent, Enter: this.archiveCurrent,
      u: () => this.undoable && this.undo(),
      o: () => this.currentId !== null && !this.originalTarget.hidden && this.originalTarget.click(),
    }[event.key];
    if (!action) return;
    event.preventDefault();
    action.call(this);
  }

  // --- Adding a URL

  async openAdd() {
    this.addErrorTarget.textContent = "";
    this.addUrlTarget.value = "";
    this.addDialogTarget.showModal();
    try {
      const text = (await navigator.clipboard.readText()).trim();
      if (/^https?:\/\/\S+$/i.test(text) && !this.addUrlTarget.value) this.addUrlTarget.value = text;
    } catch (error) {
      log.info("clipboard not available:", error.message);
    }
  }

  async add(event) {
    event.preventDefault();
    const button = event.target.querySelector("[type=submit]");
    button.disabled = true;
    this.addErrorTarget.textContent = "";
    try {
      const result = await addUrl(this.addUrlTarget.value.trim());
      if (!result.success) throw new Error(result.error || "The URL was not accepted");
      this.addDialogTarget.close();
      this.toast(result.message ?? (result.created ? "Added" : "Already saved"));
      await this.load({ reset: true });
    } catch (error) {
      if (error instanceof SignedOutError) this.failed(error);
      log.error("could not add the URL", error);
      this.addErrorTarget.textContent = navigator.onLine ? error.message : "You are offline";
    } finally {
      button.disabled = false;
    }
  }

  closeDialog(event) {
    event.target.closest("dialog").close();
  }

  // A click on the backdrop has the dialog itself as its target
  backdrop(event) {
    if (event.target === event.currentTarget) event.currentTarget.close();
  }

  reload() {
    this.load({ reset: true });
  }

  // --- In the background

  // Keeps the listed articles on this device: they open at once, and offline.
  // The server may still be downloading them, in the order of the list.
  async prefetch() {
    if (this.prefetching || navigator.connection?.saveData) return;
    this.prefetching = true;
    const tries = new Map();
    const triesOf = ({ id }) => tries.get(id) ?? 0;
    try {
      for (;;) {
        const saved = await savedIds();
        // The next ones first, then those above
        const from = Math.max(0, this.index(this.currentId));
        const missing = [...this.articles.slice(from), ...this.articles.slice(0, from)]
          .slice(0, PREFETCH_COUNT)
          .filter((article) => !saved.has(article.id) && triesOf(article) < PREFETCH_TRIES)
          .sort((a, b) => triesOf(a) - triesOf(b));
        if (!missing.length) break;

        let pending = 0;
        const worker = async () => {
          // Several pending ones mean that the server isn't further yet
          while (missing.length && pending < PREFETCH_PARALLEL) {
            const article = missing.shift();
            tries.set(article.id, triesOf(article) + 1);
            await idle();
            if (!(await this.prefetchArticle(article))) pending++;
          }
        };
        await Promise.all(Array.from({ length: PREFETCH_PARALLEL }, worker));
        log.info(`prefetching: ${pending} pending, ${missing.length} not asked for yet`);
        if (pending) await wait(PREFETCH_RETRY_MS);
      }
    } catch (error) {
      log.warn("prefetching stopped:", error.message);
    } finally {
      this.prefetching = false;
    }
  }

  // Resolves to whether it is done with
  async prefetchArticle(article) {
    if (!this.find(article.id)) return true; // archived meanwhile
    try {
      return Boolean(await readArticle(article, { prefetch: true }));
    } catch (error) {
      if (!(error instanceof HttpError)) throw error; // offline or signed out, so are the others
      log.warn("could not prefetch", article.id, error.message);
      return true;
    }
  }

  // Feeds only a real browser can fetch: a userscript sends them in from a tab.
  // Only on browsers that have it, marked with the cookie.
  openScrapeFeeds(urls) {
    if (!/(^|; )fiid_scraper=[^;]/.test(document.cookie)) return;
    log.info("opening feeds to scrape:", urls);
    for (const url of urls) {
      if (navigator.userAgent.includes("Firefox")) {
        // Firefox ignores synthesized ctrl-clicks
        window.open(url, "_blank", "noreferrer");
        continue;
      }
      const link = Object.assign(document.createElement("a"), { href: url, target: "_blank", rel: "noreferrer" });
      link.dispatchEvent(new MouseEvent("click", { ctrlKey: true, metaKey: true }));
    }
  }

  failed(error) {
    log.error(error);
    if (error instanceof SignedOutError) this.signedOutTarget.hidden = false;
    else if (error instanceof TypeError || !navigator.onLine) this.offlineTarget.hidden = false;
  }

  toast(text, { undo = false } = {}) {
    this.toastTextTarget.textContent = text;
    this.undoTarget.hidden = !undo;
    this.toastTarget.hidden = false;
    clearTimeout(this.toastTimer);
    this.toastTimer = setTimeout(() => (this.toastTarget.hidden = true), TOAST_MS);
  }
}

const feedOf = (article) => article.feed_id ?? article.source; // lists saved before there were ids
// Emails to one address come from many senders
const groupOf = (article) => (article.email ? `${feedOf(article)} ${article.author.toLowerCase()}` : feedOf(article));

// Splits the list into runs of articles with the same key
function runsBy(keyOf, articles) {
  const runs = [];
  articles.forEach((article, index) => {
    if (index && keyOf(articles[index - 1]) === keyOf(article)) runs.at(-1).push(article);
    else runs.push([article]);
  });
  return runs;
}

// Senders alternate, so within a run of emails those of one sender are moved up
// to that sender's first one. Other articles keep their order.
function gatherSenders(articles) {
  const gathered = runsBy(feedOf, articles).flatMap((run) => {
    const senders = new Map();
    for (const article of run) {
      const key = groupOf(article);
      senders.has(key) ? senders.get(key).push(article) : senders.set(key, [article]);
    }
    return [...senders.values()].flat();
  });
  assert(gathered.length === articles.length, "gathering keeps every article");
  return gathered;
}

function shortDate(value) {
  const date = new Date(value);
  assert(!Number.isNaN(date.getTime()), `a date, got ${value}`);
  const days = (Date.now() - date) / 86400000;
  if (days < 1 && date.getDate() === new Date().getDate()) {
    return date.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  }
  const year = date.getFullYear() === new Date().getFullYear() ? undefined : "numeric";
  return date.toLocaleDateString(undefined, { month: "short", day: "numeric", year });
}
