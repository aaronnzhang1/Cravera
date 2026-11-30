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

type Body = { p_own: Record<string, unknown> | null; p_shared: Record<string, unknown>[] };
type Call = { url: string; headers: Record<string, string>; body: Body };

/** A fake database: `answer` decides each consume_quota call. */
function fakeDb(answer: (body: Body) => Response | Error) {
  const calls: Call[] = [];
  const fn = async (url: string, init: RequestInit) => {
    const body = JSON.parse(String(init.body)) as Body;
    calls.push({ url, headers: init.headers as Record<string, string>, body });
    const out = answer(body);
    if (out instanceof Error) throw out;
    return out;
  };
  return { fn, calls };
}

const yes = () => new Response(JSON.stringify({ ok: true }), { status: 200 });
const no = (bucket: string) => () => new Response(JSON.stringify({ ok: false, bucket }), { status: 200 });

test("allowed: one call to consume_quota as the service role, the caller's limit and each day's ceiling in it", async () => {
  const db = fakeDb(yes);
  const refused = await createQuota(env, db.fn).check(request(), "places-search", { daily: { "places.searchText": 2, gemini: 1 } });
  assert.equal(refused, null);
  assert.equal(db.calls.length, 1);
  const [call] = db.calls;
  assert.equal(call.url, "http://db.test/rest/v1/rpc/consume_quota");
  assert.equal(call.headers.apikey, "sb_secret_test");
  assert.equal(call.headers.Authorization, "Bearer sb_secret_test");
  assert.deepEqual(call.body.p_own, {
    bucket: "places-search:client",
    key: await hashedCaller("192.0.2.7", SALT),
    limit: CLIENT_LIMITS["places-search"],
    window_seconds: CLIENT_WINDOW_SECONDS,
    cost: 1,
  });
  assert.deepEqual(call.body.p_shared, [
    { bucket: "places.searchText:day", limit: DAILY_LIMITS["places.searchText"], window_seconds: 86400, cost: 2, timezone: DAILY_TIMEZONE },
    { bucket: "gemini:day", limit: DAILY_LIMITS.gemini, window_seconds: 86400, cost: 1, timezone: DAILY_TIMEZONE },
  ]);
});

test("a later check in the same request charges the ceiling only, not the caller again", async () => {
  const db = fakeDb(yes);
  assert.equal(await createQuota(env, db.fn).check(request(), "places-search", { clientCost: 0, daily: { gemini: 1 } }), null);
  assert.equal(db.calls[0].body.p_own, null);
  assert.equal(db.calls[0].body.p_shared.length, 1);
});

test("the address itself never leaves the function: only its keyed hash", async () => {
  const db = fakeDb(yes);
  await createQuota(env, db.fn).check(request({ "x-forwarded-for": "192.0.2.7" }), "place-photo", { daily: { "places.getPhoto": 1 } });
  const sent = JSON.stringify(db.calls);
  assert.ok(!sent.includes("192.0.2.7"));
  const key = db.calls[0].body.p_own?.key as string;
  assert.match(key, /^[0-9a-f]{32}$/);
  assert.notEqual(key, await hashedCaller("192.0.2.7", "another-salt-0123456789"), "the hash depends on the secret salt");
  assert.notEqual(key, await hashedCaller("192.0.2.8", SALT), "and on the address");
});

test("over the caller's limit: 429 that says so", async () => {
  const db = fakeDb(no("places-search:client"));
  const refused = await createQuota(env, db.fn).check(request(), "places-search", { daily: { gemini: 1 } });
  assert.equal(refused?.status, 429);
  assert.equal(refused?.headers.get("Retry-After"), String(CLIENT_WINDOW_SECONDS));
  assert.deepEqual(await refused?.json(), { error: "Too many requests. Try again in a few minutes.", limit: "client" });
});

test("over a day's ceiling: 429 that says so, and the caller is charged per place", async () => {
  const db = fakeDb(no("places.getPlace:day"));
  const refused = await createQuota(env, db.fn).check(request(), "saved-places", { clientCost: 50, daily: { "places.getPlace": 50 } });
  assert.equal(refused?.status, 429);
  assert.equal(refused?.headers.get("Retry-After"), null);
  assert.deepEqual(await refused?.json(), { error: "Cravera has reached today's limit. Try again tomorrow.", limit: "daily" });
  assert.equal(db.calls[0].body.p_own?.cost, 50);
  assert.equal(db.calls[0].body.p_shared[0].cost, 50);
});

test("fails closed: the counter down, slow, refusing or answering anything but a clear yes or no is 503", async () => {
  const charges = { daily: { "places.getPhoto": 1 } } as const;
  const cases: [string, () => Response | Error][] = [
    ["network error", () => new Error("boom")],
    ["timeout", () => Object.assign(new Error("slow"), { name: "TimeoutError" })],
    ["500", () => new Response("{}", { status: 500 })],
    ["401 (wrong key)", () => new Response(JSON.stringify({ code: "42501" }), { status: 401 })],
    ["400 (bad arguments)", () => new Response(JSON.stringify({ code: "22023" }), { status: 400 })],
    ["not JSON", () => new Response("<html>", { status: 200 })],
    ["null", () => new Response("null", { status: 200 })],
    ["true", () => new Response("true", { status: 200 })],
    ["an empty object", () => new Response("{}", { status: 200 })],
    ['ok: "true"', () => new Response('{"ok":"true"}', { status: 200 })],
    ["ok: 1", () => new Response('{"ok":1}', { status: 200 })],
    ["a list", () => new Response('[{"ok":true}]', { status: 200 })],
    ["a no without a bucket", () => new Response('{"ok":false}', { status: 200 })],
    ["a no naming a limit that wasn't asked about", () => new Response('{"ok":false,"bucket":"gemini:day"}', { status: 200 })],
    ["a no naming another function's caller limit", () => new Response('{"ok":false,"bucket":"places-search:client"}', { status: 200 })],
    ["a no with a bucket that isn't text", () => new Response('{"ok":false,"bucket":7}', { status: 200 })],
  ];
  for (const [name, answer] of cases) {
    const refused = await createQuota(env, fakeDb(answer).fn).check(request(), "place-photo", charges);
    assert.equal(refused?.status, 503, name);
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

test("bad charges are refused, not rounded; a check that charges nothing is refused too", async () => {
  for (const charges of [
    { clientCost: -1, daily: {} },
    { clientCost: 1.5, daily: {} },
    { daily: { gemini: 0.5 } },
    { daily: { gemini: -1 } },
    { clientCost: 0, daily: {} },
    { clientCost: 0, daily: { gemini: 0 } },
  ]) {
    const db = fakeDb(yes);
    assert.equal((await createQuota(env, db.fn).check(request(), "place-details", charges))?.status, 503, JSON.stringify(charges));
    assert.equal(db.calls.length, 0);
  }
});

test("a charge of 0 leaves that API out", async () => {
  const db = fakeDb(yes);
  assert.equal(await createQuota(env, db.fn).check(request(), "places-search", { daily: { "places.searchText": 2, gemini: 0 } }), null);
  assert.deepEqual(db.calls[0].body.p_shared.map((c) => c.bucket), ["places.searchText:day"]);
});

test("leaving part of a ceiling: the limit sent is lower by that much, for that ceiling only, never below 0; a bad value is refused", async () => {
  const db = fakeDb(yes);
  await createQuota(env, db.fn).check(request(), "place-details", { daily: { "places.getPlace": 1, gemini: 1 }, leave: { "places.getPlace": 50 } });
  const sent = Object.fromEntries(db.calls[0].body.p_shared.map((c) => [c.bucket, c.limit]));
  assert.deepEqual(sent, { "places.getPlace:day": DAILY_LIMITS["places.getPlace"] - 50, "gemini:day": DAILY_LIMITS.gemini });
  const all = fakeDb(yes);
  await createQuota(env, all.fn).check(request(), "place-details", { daily: { "places.getPlace": 1 }, leave: { "places.getPlace": 100000 } });
  assert.equal(all.calls[0].body.p_shared[0].limit, 0);
  for (const leave of [{ "places.getPlace": -1 }, { "places.getPlace": 0.5 }]) {
    const none = fakeDb(yes);
    assert.equal((await createQuota(env, none.fn).check(request(), "place-details", { daily: { "places.getPlace": 1 }, leave }))?.status, 503);
    assert.equal(none.calls.length, 0);
  }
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
