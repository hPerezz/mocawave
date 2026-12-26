// Makes a Mocawave account for whoever has an invitation: {email, username, password, invite} -> {ok: true} or {code}.
// The invitation is checked first, so without one this tells nothing about who has an account. Nothing here is logged.
//
//   supabase functions deploy mocawave-join --no-verify-jwt --use-api --workdir api --project-ref <project>
//
// The email is not verified: the project sends too few messages for that.

const project = Deno.env.get("SUPABASE_URL")!, secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, open = Deno.env.get("SUPABASE_ANON_KEY")!;

const say = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

function ask(path: string, body?: unknown, key = secret, method = "POST") {
  return fetch(project + path, {
    method,
    headers: { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json", "Content-Profile": "mocawave" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

async function check(name: string, given: unknown): Promise<string> {
  const answer = await ask(`/rest/v1/rpc/${name}`, given);
  if (!answer.ok) throw new Error(`${name} ${answer.status}`);
  return await answer.json();
}

Deno.serve(async (request) => {
  if (request.method !== "POST") return say(405, { code: "bad_request" });
  let given: Record<string, unknown>;
  try { given = await request.json(); } catch { return say(400, { code: "bad_request" }); }
  const text = (name: string) => (typeof given?.[name] === "string" ? given[name] as string : "");
  const email = text("email").trim().toLowerCase(), username = text("username").trim().toLowerCase(), password = text("password");
  const code = text("invite").trim().toUpperCase();
  try {
    if (!/^[A-Z2-9]{5}-[A-Z2-9]{5}$/.test(code)) return say(400, { code: "bad_invite" });
    if (!/^[a-z0-9][a-z0-9._-]{2,23}$/.test(username)) return say(400, { code: "bad_name" });
    const may = await check("can_join", { code, username });
    if (may !== "ok") return say(400, { code: may });
    if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return say(400, { code: "bad_email" });
    if (password.length < 8 || new TextEncoder().encode(password).length > 72) return say(400, { code: "bad_password" });

    let person = "", fresh = false;
    const made = await ask("/auth/v1/admin/users", { email, password, email_confirm: true });
    if (made.ok) {
      person = (await made.json()).id;
      fresh = true;
    } else {
      const why = (await made.json().catch(() => ({}))).error_code;
      if (why === "weak_password") return say(400, { code: "bad_password" });
      if (why !== "email_exists") return say(502, { code: "failed" });
      // The email already has an account in this project: its own password proves whose it is.
      const known = await ask("/auth/v1/token?grant_type=password", { email, password }, open);
      if (!known.ok) return say(400, { code: "email_used" });
      person = (await known.json()).user.id;
    }
    let joined = "failed";
    try { joined = await check("join_with", { person, username, code }); }
    finally {
      // Only an account made a moment ago is taken back.
      if (joined !== "ok" && fresh) await ask(`/auth/v1/admin/users/${person}`, undefined, secret, "DELETE");
    }
    return joined === "ok" ? say(200, { ok: true }) : say(400, { code: joined });
  } catch {
    return say(502, { code: "failed" });
  }
});
