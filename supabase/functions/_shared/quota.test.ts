// Run from the repo root: node --test supabase/functions/_shared/quota.test.ts
// Fictional data only (documentation addresses). The database is faked.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import {
  addressKey,
  callerAddress,
  CLIENT_LIMITS,
  CLIENT_WINDOW_SECONDS,
  createQuota,
  DAILY_LIMITS,
  DAILY_TIMEZONE,
  enforce,
  hashedCaller,
} from "./quota.ts";

const SALT = "test-salt-0123456789abcdef";
const env = { supabaseUrl: "http://db.test/", secretKeys: JSON.stringify({ default: "sb_secret_test" }), salt: SALT };

function request(headers: Record<string, string> = { "x-forwarded-for": "192.0.2.7" }) {
  return new Request("http://localhost/places-search", { method: "POST", headers });
}

type Call = { url: string; headers: Record<string, string>; body: Record<string, unknown> };

/** A fake database: `answer` decides each consume_quota call. */
function fakeDb(answer: (body: Record<string, unknown>) => Response | Error | Promise<Response>) {
  const calls: Call[] = [];
  const fn = async (url: string, init: RequestInit) => {
    const body = JSON.parse(String(init.body));
    calls.push({ url, headers: init.headers as Record<string, string>, body });
    const out = await answer(body);
    if (out instanceof Error) throw out;
    return out;
  };
  return { fn, calls };
}

const yes = () => new Response("true", { status: 200 });
const no = () => new Response("false", { status: 200 });

test("allowed: the caller's limit, then each day's ceiling, all through consume_quota as the service role", async () => {
  const db = fakeDb(yes);
  const refused = await createQuota(env, db.fn).check(request(), "places-search", { daily: { "places.searchText": 2, gemini: 1 } });
  assert.equal(refused, null);
  assert.equal(db.calls.length, 3);
  for (const c of db.calls) {
    assert.equal(c.url, "http://db.test/rest/v1/rpc/consume_quota");
    assert.equal(c.headers.apikey, "sb_secret_test");
    assert.equal(c.headers.Authorization, "Bearer sb_secret_test");
  }
  const [own, ...ceilings] = db.calls.map((c) => c.body);
  assert.deepEqual(own, {
    p_bucket: "places-search:client",
    p_key: await hashedCaller("192.0.2.7", SALT),
    p_limit: CLIENT_LIMITS["places-search"],
    p_window_seconds: CLIENT_WINDOW_SECONDS,
    p_cost: 1,
    p_timezone: "UTC",
  });
  assert.deepEqual(ceilings, [
    { p_bucket: "places.searchText:day", p_key: "", p_limit: DAILY_LIMITS["places.searchText"], p_window_seconds: 86400, p_cost: 2, p_timezone: DAILY_TIMEZONE },
    { p_bucket: "gemini:day", p_key: "", p_limit: DAILY_LIMITS.gemini, p_window_seconds: 86400, p_cost: 1, p_timezone: DAILY_TIMEZONE },
  ]);
});

test("the address itself never leaves the function: only its keyed hash", async () => {
  const db = fakeDb(yes);
  await createQuota(env, db.fn).check(request({ "x-forwarded-for": "192.0.2.7" }), "place-photo", { daily: { "places.getPhoto": 1 } });
  const sent = JSON.stringify(db.calls);
  assert.ok(!sent.includes("192.0.2.7"));
  const key = db.calls[0].body.p_key as string;
  assert.match(key, /^[0-9a-f]{32}$/);
  assert.notEqual(key, await hashedCaller("192.0.2.7", "another-salt-0123456789"), "the hash depends on the secret salt");
  assert.notEqual(key, await hashedCaller("192.0.2.8", SALT), "and on the address");
});

test("over the caller's limit: 429, and the shared ceilings are not touched", async () => {
  const db = fakeDb((b) => (String(b.p_bucket).endsWith(":client") ? no() : yes()));
  const refused = await createQuota(env, db.fn).check(request(), "places-search", { daily: { "places.searchText": 2, gemini: 2 } });
  assert.equal(refused?.status, 429);
  assert.equal(refused?.headers.get("Retry-After"), String(CLIENT_WINDOW_SECONDS));
  assert.deepEqual(await refused?.json(), { error: "Too many requests. Try again in a few minutes.", limit: "client" });
  assert.equal(db.calls.length, 1, "someone over their own limit can't spend what everyone shares");
});

test("over a day's ceiling: 429 that says so", async () => {
  const db = fakeDb((b) => (b.p_bucket === "places.getPlace:day" ? no() : yes()));
  const refused = await createQuota(env, db.fn).check(request(), "saved-places", { clientCost: 50, daily: { "places.getPlace": 50 } });
  assert.equal(refused?.status, 429);
  assert.deepEqual(await refused?.json(), { error: "Cravera has reached today's limit. Try again tomorrow.", limit: "daily" });
  assert.equal(db.calls[0].body.p_cost, 50, "the caller is charged per place");
  assert.equal(db.calls[1].body.p_cost, 50);
});

test("fails closed: the counter down, slow, refusing or answering nonsense is 503, never 'go ahead'", async () => {
  const charges = { daily: { "places.getPhoto": 1 } } as const;
  const cases: [string, (b: Record<string, unknown>) => Response | Error][] = [
    ["network error", () => new Error("boom")],
    ["timeout", () => Object.assign(new Error("slow"), { name: "TimeoutError" })],
    ["500", () => new Response("{}", { status: 500 })],
    ["401 (wrong key)", () => new Response(JSON.stringify({ code: "42501" }), { status: 401 })],
    ["not JSON", () => new Response("<html>", { status: 200 })],
    ["null", () => new Response("null", { status: 200 })],
    ["a string", () => new Response('"true"', { status: 200 })],
    ["1", () => new Response("1", { status: 200 })],
  ];
  for (const [name, answer] of cases) {
    const first = await createQuota(env, fakeDb(answer).fn).check(request(), "place-photo", charges);
    assert.equal(first?.status, 503, `${name} on the caller's limit`);
    const later = await createQuota(env, fakeDb((b) => (String(b.p_bucket).endsWith(":client") ? yes() : answer(b))).fn)
      .check(request(), "place-photo", charges);
    assert.equal(later?.status, 503, `${name} on the day's ceiling`);
  }
});

test("fails closed when not configured: no salt, a short salt, no secret key, no URL, or no quota at all", async () => {
  const charges = { daily: { "places.getPhoto": 1 } } as const;
  for (const broken of [
    { ...env, salt: undefined },
    { ...env, salt: "" },
    { ...env, salt: "too-short" },
    { ...env, secretKeys: undefined },
    { ...env, secretKeys: "{}" },
    { ...env, supabaseUrl: undefined },
  ]) {
    const db = fakeDb(yes);
    const refused = await createQuota(broken, db.fn).check(request(), "place-photo", charges);
    assert.equal(refused?.status, 503);
    assert.equal(db.calls.length, 0);
  }
  assert.equal((await enforce(undefined, request(), "place-photo", charges))?.status, 503);
});

test("bad charges are refused, not rounded", async () => {
  for (const charges of [{ clientCost: 0, daily: {} }, { clientCost: 1.5, daily: {} }, { daily: { gemini: 0.5 } }]) {
    const db = fakeDb(yes);
    assert.equal((await createQuota(env, db.fn).check(request(), "place-details", charges))?.status, 503);
    assert.equal(db.calls.length, 0);
  }
});

test("a charge of 0 asks nothing for that API", async () => {
  const db = fakeDb(yes);
  assert.equal(await createQuota(env, db.fn).check(request(), "places-search", { daily: { "places.searchText": 2, gemini: 0 } }), null);
  assert.deepEqual(db.calls.map((c) => c.body.p_bucket), ["places-search:client", "places.searchText:day"]);
});

test("the caller's address: the edge's header first, then the first forwarded entry", () => {
  const from = (headers: Record<string, string>) => callerAddress(request(headers));
  assert.equal(from({ "cf-connecting-ip": "198.51.100.4", "x-forwarded-for": "192.0.2.99" }), "198.51.100.4");
  assert.equal(from({ "x-forwarded-for": "192.0.2.7, 198.51.100.1" }), "192.0.2.7");
  assert.equal(from({ "x-forwarded-for": " 192.0.2.7 " }), "192.0.2.7");
  assert.equal(from({}), "unknown");
  assert.equal(from({ "x-forwarded-for": "" }), "unknown");
});

test("address keys: IPv4 as is, IPv6 by its /64, anything else is one shared 'unknown'", () => {
  assert.equal(addressKey("192.0.2.7"), "192.0.2.7");
  // One connection's many IPv6 addresses count as one caller.
  assert.equal(addressKey("2001:db8:1:2:aaaa:bbbb:cccc:dddd"), "2001:db8:1:2::/64");
  assert.equal(addressKey("2001:DB8:1:2::1"), "2001:db8:1:2::/64");
  assert.equal(addressKey("2001:0db8:0001:0002:0000:0000:0000:0001"), "2001:db8:1:2::/64");
  assert.equal(addressKey("2001:db8:1:3::1"), "2001:db8:1:3::/64", "another /64 is another caller");
  assert.equal(addressKey("2001:db8::1"), "2001:db8:0:0::/64");
  assert.equal(addressKey("::1"), "0:0:0:0::/64");
  assert.equal(addressKey("[2001:db8:1:2::1]"), "2001:db8:1:2::/64");
  assert.equal(addressKey("fe80::1%eth0"), "fe80:0:0:0::/64");
  // IPv4 written inside IPv6 is that IPv4 address.
  assert.equal(addressKey("::ffff:192.0.2.7"), "192.0.2.7");
  assert.equal(addressKey("0:0:0:0:0:ffff:192.0.2.7"), "192.0.2.7");
  // Not addresses: no fresh identity for a made-up value.
  for (const junk of ["", " ", "unknown", "localhost", "192.0.2", "192.0.2.256", "192.0.2.7.1", "1.2.3.4:80", "2001:db8", "2001:db8:::1",
    "1:2:3:4:5:6:7:8:9", "1::2::3", "g001:db8::1", "12345::1", "::ffff:999.1.1.1", "2001:db8::192.0.2.7", "a".repeat(60), "<script>", "192.0.2.7 OR 1=1"]) {
    assert.equal(addressKey(junk), "unknown", JSON.stringify(junk));
  }
  assert.equal(addressKey(null), "unknown");
  assert.equal(addressKey(undefined), "unknown");
});

test("no function's entry point uses the test stand-ins, and each one builds the real quota", () => {
  const root = "supabase/functions";
  const functions = readdirSync(root, { withFileTypes: true }).filter((d) => d.isDirectory() && !d.name.startsWith("_"));
  const limited = Object.keys(CLIENT_LIMITS);
  for (const dir of functions) {
    for (const file of readdirSync(`${root}/${dir.name}`).filter((f) => f.endsWith(".ts") && !f.endsWith(".test.ts"))) {
      const text = readFileSync(`${root}/${dir.name}/${file}`, "utf8");
      assert.ok(!text.includes("quota.testing"), `${dir.name}/${file} must not import the test stand-ins`);
    }
    if (limited.includes(dir.name)) {
      const entry = readFileSync(`${root}/${dir.name}/index.ts`, "utf8");
      assert.ok(entry.includes("createQuota(") && entry.includes('Deno.env.get("RATE_LIMIT_SALT")'), `${dir.name}/index.ts builds the quota from the secrets`);
    }
  }
});
