#!/bin/zsh
# The function that makes accounts, against a pretend project on this Mac: nothing without an invitation, an account that
# could not join is taken back, and somebody else's account never is.
set -euo pipefail
repo=${0:A:h:h:h}; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
command -v node >/dev/null || { echo "PASS: skipped, there is no node here"; exit 0; }
cp "$repo/api/supabase/functions/mocawave-join/index.ts" "$t/index.mts"
cat > "$t/test.mjs" <<'JS'
import assert from "node:assert/strict";
const db = { users: { "old@example.com": { id: "old", password: "its-own-one" } }, joined: {}, places: 1, race: false, down: false }, calls = [];
let handle;
globalThis.Deno = { env: { get: (name) => ({ SUPABASE_URL: "https://project.test", SUPABASE_SERVICE_ROLE_KEY: "secret", SUPABASE_ANON_KEY: "open" })[name] }, serve: (given) => { handle = given; } };
const say = (status, body) => new Response(JSON.stringify(body), { status });
globalThis.fetch = async (url, { method, headers, body }) => {
  const path = url.replace("https://project.test", ""), given = body && JSON.parse(body);
  calls.push(`${method} ${path}`);
  if (db.down) throw new Error("offline");
  if (path.startsWith("/auth/v1/token")) {
    assert.equal(headers.apikey, "open");
    const user = db.users[given.email];
    return user?.password === given.password ? say(200, { user: { id: user.id } }) : say(400, { error_code: "invalid_credentials" });
  }
  assert.equal(headers.Authorization, "Bearer secret");
  if (path === "/rest/v1/rpc/can_join") return say(200, given.code !== "ABCDE-23456" || !db.places ? "bad_invite" : Object.values(db.joined).includes(given.username) ? "name_taken" : "ok");
  if (path === "/rest/v1/rpc/join_with") {
    if (db.race) return say(200, "name_taken");
    db.places -= 1; db.joined[given.person] = given.username; return say(200, "ok");
  }
  if (path === "/auth/v1/admin/users") {
    assert.equal(given.email_confirm, true);
    if (db.users[given.email]) return say(422, { error_code: "email_exists" });
    db.users[given.email] = { id: "new-" + given.email, password: given.password }; return say(200, { id: "new-" + given.email });
  }
  if (method === "DELETE") { const id = path.split("/").pop(); for (const [email, user] of Object.entries(db.users)) if (user.id === id) delete db.users[email]; return say(200, {}); }
  throw new Error(path);
};
await import("./index.mts");
const good = { email: " Nina@Example.com", username: "Nina", password: "long enough", invite: "abcde-23456" };
const go = async (more = {}, method = "POST") => { calls.length = 0; const r = await handle(new Request("https://x.test/", { method, body: method === "POST" ? JSON.stringify({ ...good, ...more }) : undefined })); return [r.status, await r.json()]; };
const code = async (more) => (await go(more))[1].code;
assert.equal((await go({}, "GET"))[0], 405);
assert.equal(await code({ invite: "" }), "bad_invite"); assert.equal(calls.length, 0, "without an invitation nothing is asked");
assert.equal(await code({ invite: "AAAAA-AAAAA", email: "old@example.com" }), "bad_invite"); assert.equal(calls.length, 1, "and nothing is told about who has an account");
for (const username of ["ab", "não", "a b", "-ab", "x".repeat(25), 7]) assert.equal(await code({ username }), "bad_name");
for (const email of ["nope", "a@b", ""]) assert.equal(await code({ email }), "bad_email");
for (const password of ["short", "é".repeat(40), null]) assert.equal(await code({ password }), "bad_password");
assert.equal(await code({ email: "old@example.com" }), "email_used");
db.race = true; assert.equal(await code(), "name_taken"); assert.equal(db.users["nina@example.com"], undefined, "the account made a moment ago is taken back");
assert.equal(await code({ email: "old@example.com", password: "its-own-one" }), "name_taken"); assert.ok(db.users["old@example.com"], "an account from before never is");
db.race = false; assert.deepEqual(await go(), [200, { ok: true }]); assert.deepEqual(db.joined, { "new-nina@example.com": "nina" });
assert.equal(await code({ email: "b@example.com", username: "bia" }), "bad_invite", "its places ran out");
db.places = 1; assert.equal(await code({ email: "b@example.com" }), "name_taken");
assert.deepEqual(await go({ email: "old@example.com", username: "old.one", password: "its-own-one" }), [200, { ok: true }]);
db.down = true; assert.deepEqual(await go(), [502, { code: "failed" }]);
console.log("PASS: accounts only by invitation, and one that could not join is taken back");
JS
node --no-warnings "$t/test.mjs"
