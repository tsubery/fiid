// Every module logs through here, so a session can be traced in the console
// by filtering on "[read:".
export function logger(scope) {
  const prefix = `[read:${scope}]`;
  return {
    info: (...args) => console.log(prefix, ...args),
    warn: (...args) => console.warn(prefix, ...args),
    error: (...args) => console.error(prefix, ...args),
  };
}

export function assert(condition, message) {
  if (condition) return;
  const error = new Error(`Assertion failed: ${message}`);
  console.error("[read:assert]", error);
  throw error;
}
