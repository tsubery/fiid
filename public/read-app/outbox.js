import { HttpError, SignedOutError, setArchived } from "api";
import { assert, logger } from "log";

// Archiving works offline: each change is written down here first and sent when
// possible. Only the last wanted state per article is kept, so archiving and
// undoing before anything was sent ends in the right state.
const log = logger("outbox");
const KEY = "read.outbox";
let flushing = null;

function read() {
  try {
    return JSON.parse(localStorage.getItem(KEY)) ?? {};
  } catch (error) {
    log.error("outbox is unreadable, starting over", error);
    return {};
  }
}

function write(entries) {
  localStorage.setItem(KEY, JSON.stringify(entries));
}

export function setWanted(id, archived) {
  assert(Number.isInteger(id), `article id, got ${id}`);
  write({ ...read(), [id]: archived });
}

export const wantsArchived = (id) => read()[id] === true;
export const archivedCount = () => Object.values(read()).filter(Boolean).length;
export const isEmpty = () => Object.keys(read()).length === 0;

// Resolves to whether everything was sent. Rejects only when signed out.
export function flush() {
  flushing ??= send().finally(() => (flushing = null));
  return flushing;
}

async function send() {
  const failed = new Set();
  for (;;) {
    const next = Object.entries(read()).find(([id]) => !failed.has(id));
    if (!next) break;
    const [id, archived] = next;
    try {
      await setArchived(id, archived);
    } catch (error) {
      if (error instanceof SignedOutError) throw error;
      // Deleted meanwhile: there is nothing left to archive
      if (!(error instanceof HttpError && error.status === 404)) {
        log.warn("will retry later:", id, error.message);
        if (!(error instanceof HttpError)) return false; // offline, so are the others
        failed.add(id);
        continue;
      }
    }
    const entries = read();
    if (entries[id] !== archived) continue; // changed while sending, send again
    delete entries[id];
    write(entries);
    log.info("sent", id, archived ? "archived" : "unarchived");
  }
  return failed.size === 0;
}
