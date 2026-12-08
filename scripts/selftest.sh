#!/bin/bash
# Self-test that needs no Accessibility, Screen Recording or display: version, doctor without
# the TCC checks, and the MCP tool list (count equals the tools declared in Sources/MCP.swift).
set -euo pipefail
cd "$(dirname "$0")/.."
bin="${1:-build/agent-workspace-macos}"

want_version="$(sed -n 's/^let version = "\(.*\)"$/\1/p' Sources/main.swift)"
got_version="$("$bin" version)"
echo "$got_version"
test "$got_version" = "agent-workspace-macos $want_version"

"$bin" doctor --no-tcc | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["accessibility"] == "not checked", d
assert d["version"], d
print("doctor --no-tcc ok:", d["window_manager"], len(d["displays"]), "display(s)")'

want_tools="$(grep -c 'Tool(name: "' Sources/MCP.swift)"
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"selftest","version":"0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"mcp_action_catalog","arguments":{}}}' \
  | "$bin" mcp | WANT="$want_tools" python3 -c '
import json, os, sys
msgs = {m.get("id"): m for m in (json.loads(l) for l in sys.stdin if l.strip())}
assert msgs[1]["result"]["serverInfo"]["name"] == "agent-workspace-macos", msgs[1]
tools = msgs[2]["result"]["tools"]
want = int(os.environ["WANT"])
assert len(tools) == want, (len(tools), want)
names = {t["name"] for t in tools}
assert len(names) == want, "duplicate tool names"
for t in tools:
    a = t["annotations"]
    assert set(a) >= {"readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"}, t["name"]
assert not msgs[3]["result"]["isError"]
print("tools/list ok:", len(tools), "tools")'
echo "selftest passed"
