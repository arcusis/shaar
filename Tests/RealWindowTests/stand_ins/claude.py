# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Stands in for Claude Code: keeps the MCP servers in its own file, and refuses to replace or remove as it does."""

import json
import os
from pathlib import Path
import sys


def main(arguments: list[str]) -> str | None:
    file = Path(os.environ["CLAUDE_CONFIG_DIR"]) / ".claude.json"
    state = json.loads(file.read_text(encoding="utf-8"))
    match arguments:
        case ["mcp", "add", "--scope", "user", name, "--", tool, *options]:
            if name in state["mcpServers"]:
                return f"MCP server {name} already exists in user config"
            state["mcpServers"][name] = {"command": tool, "args": options}
        case ["mcp", "remove", "--scope", "user", name]:
            if name not in state["mcpServers"]:
                return f"No user-scoped MCP server found with name: {name}"
            del state["mcpServers"][name]
        case _:
            return f"unknown arguments: {arguments}"
    file.write_text(json.dumps(state, indent=2), encoding="utf-8")
    return None


raise SystemExit(main(sys.argv[1:]))
