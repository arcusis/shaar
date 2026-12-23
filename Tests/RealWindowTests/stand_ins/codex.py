# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Stands in for Codex: keeps the MCP servers in its settings, and replaces an entry with everything in it."""

import json
import os
from pathlib import Path
import sys


def without(text: str, header: str) -> str:
    before, found, rest = text.partition(f"\n{header}\n")
    _, another, after = rest.partition("\n[")
    return before + another + after if found else text


def main(arguments: list[str]) -> str | None:
    file = Path(os.environ["CODEX_HOME"]) / "config.toml"
    text = file.read_text(encoding="utf-8")
    match arguments:
        case ["mcp", "add", name, "--", tool, *options]:
            header = f"[mcp_servers.{name}]"
            text = f"{without(text, header)}\n{header}\ncommand = {json.dumps(tool)}\nargs = {json.dumps(options)}\n"
        case ["mcp", "remove", name]:
            text = without(text, f"[mcp_servers.{name}]")
        case _:
            return f"unknown arguments: {arguments}"
    file.write_text(text, encoding="utf-8")
    return None


raise SystemExit(main(sys.argv[1:]))
