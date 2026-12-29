"""The Model Context Protocol, written once for every door: the chat in the app, the chats on this Mac and, one day, the web.

It answers both kinds of client. The ones up to 2025-11-25 open with `initialize`. The ones of 2026-07-28 keep no session:
every request says its version in `_meta`. See modelcontextprotocol.io/specification/2026-07-28/basic/versioning.
"""
NEW = "2026-07-28"
OLD = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
FIELD = "io.modelcontextprotocol/"
SERVER = {"name": "mocawave", "title": "Mocawave", "version": "1.6"}


def refused(id, code, message, status=400, **data):
    return status, {"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message, **({"data": data} if data else {})}}


def wrong(schema, given):
    """What is wrong with these arguments in words the agent can act on, or None. The finer rules are the tool's own."""
    if not isinstance(given, dict):
        return "The arguments must be an object."
    known = schema.get("properties", {})
    if odd := [name for name in given if name not in known]:
        return f"There is no argument called {odd[0]}. This tool takes: {', '.join(known) or 'nothing'}."
    if missing := [name for name in schema.get("required", []) if name not in given]:
        return f"{missing[0]} is missing."


def answer(message, tools, call, headers=None, instructions=None, tells=False):
    """(HTTP status, reply) for one message. `call(name, arguments)` gives {"text", "error"}. `headers` only come with HTTP.
    `tells`: this door says by itself when the list of tools changes."""
    if not isinstance(message, dict) or message.get("jsonrpc") != "2.0" or not isinstance(message.get("method"), str):
        return refused(None, -32600, "This is not a JSON-RPC request.")
    if "id" not in message:
        return 202, None
    id, method, params = message["id"], message["method"], message.get("params") or {}
    if not isinstance(params, dict):
        return refused(id, -32602, "params must be an object.")
    meta = params.get("_meta") if isinstance(params.get("_meta"), dict) else {}
    asked = meta.get(FIELD + "protocolVersion")
    said = (headers or {}).get("MCP-Protocol-Version")
    modern = asked is not None or said == NEW or method == "server/discover"
    if modern:
        if asked is None or not isinstance(meta.get(FIELD + "clientCapabilities"), dict):
            return refused(id, -32602, "_meta must bring the protocol version and the client capabilities.")
        if headers is not None:
            named = params.get("name") if method == "tools/call" else None
            if said != asked or headers.get("Mcp-Method") != method or named is not None and headers.get("Mcp-Name") != named:
                return refused(id, -32020, "The headers do not match the request.")
        if asked != NEW:
            return refused(id, -32022, "Unsupported protocol version", supported=[NEW, *OLD], requested=asked)

    def reply(result, lasts=False):
        if modern:
            result = {"resultType": "complete", **result, "_meta": {FIELD + "serverInfo": SERVER}}
            if lasts:
                # Sessionless local clients do not get list_changed. Match the connector poll interval.
                result.update(ttlMs=2_000 if tells and method == "tools/list" else 300_000, cacheScope="public")
        return 200, {"jsonrpc": "2.0", "id": id, "result": result}

    told = {"instructions": instructions} if instructions else {}
    if method == "server/discover":
        return reply({"supportedVersions": [NEW, *OLD], "capabilities": {"tools": {}}, **told}, lasts=True)
    if method == "initialize" and not modern:
        wanted = params.get("protocolVersion")
        return reply({"protocolVersion": wanted if wanted in OLD else OLD[0], "capabilities": {"tools": {"listChanged": True} if tells else {}}, "serverInfo": SERVER, **told})
    if method == "ping" and not modern:
        return reply({})
    if method == "tools/list":
        return reply({"tools": tools}, lasts=True)
    if method == "tools/call":
        tool = next((t for t in tools if t["name"] == params.get("name")), None)
        if not tool:
            return refused(id, -32602, f"Unknown tool: {params.get('name')}", 400 if modern else 200)
        given = params.get("arguments")
        given = {} if given is None else given
        problem = wrong(tool["inputSchema"], given)
        done = {"text": problem, "error": True} if problem else call(tool["name"], given)
        return reply({"content": [{"type": "text", "text": done["text"]}], "isError": bool(done["error"])})
    return refused(id, -32601, "Unknown method", 404 if modern else 200)
