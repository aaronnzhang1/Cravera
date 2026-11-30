// For tests only: stand-ins for the quota, so a handler's own tests don't
// need a database. No index.ts may import this file (quota.test.ts checks).
import type { Charges, FunctionName, Quota } from "./quota.ts";

/** Lets everything through, and remembers what was asked. */
export function allowAll(): Quota & { asked: { fn: FunctionName; charges: Charges }[] } {
  const asked: { fn: FunctionName; charges: Charges }[] = [];
  return {
    asked,
    check(_req, fn, charges) {
      asked.push({ fn, charges });
      return Promise.resolve(null);
    },
  };
}

/** Refuses everything with the given answer. */
export function refuseAll(status: 429 | 503): Quota {
  return {
    check: () =>
      Promise.resolve(new Response(JSON.stringify({ error: "refused by the test" }), { status, headers: { "Content-Type": "application/json" } })),
  };
}
