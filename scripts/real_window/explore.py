# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Temporary first look at the runner and the app."""
import json, subprocess, sys, time
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
from desktop import Desktop, center, walk, wait_until

out = Path("build/real-window"); out.mkdir(parents=True, exist_ok=True)
d = Desktop(Path("build/real-window-tools"))
def note(name, value): 
    print("==", name, json.dumps(value)[:1500], flush=True)
    (out / f"{name}.json").write_text(json.dumps(value, indent=1))
note("session", d.session())
note("windows", d.windows())
d.screenshot(out / "00-desktop.png")
# proof with TextEdit
subprocess.run(["open", "-a", "TextEdit"], check=True); time.sleep(5)
d.key("a", "cmd"); d.screenshot(out / "01-textedit.png")
note("session-textedit", d.session()); note("windows-textedit", d.windows())
subprocess.run(["open", "-a", "/Applications/Shaar.app"], check=True)
def pid():
    r = subprocess.run(["pgrep", "-x", "Shaar"], capture_output=True, text=True).stdout.split()
    return int(r[0]) if r else None
p = wait_until(pid, 30); print("pid", p)
with d.watch(p, out / "watch.jsonl"):
    for i in range(6):
        time.sleep(2); d.screenshot(out / f"02-launch-{i}.png")
    note("windows-launch", d.windows()); note("tree-launch", d.tree(p))
    skip = d.find(p, title="Skip Setup") or d.find(p, label="Skip Setup")
    print("skip", skip)
    if skip: d.click(*center(skip["frame"]))
    time.sleep(4); d.screenshot(out / "03-after-skip.png"); note("windows-after", d.windows()); note("tree-after", d.tree(p))
    d.key("t", "cmd"); time.sleep(2); d.screenshot(out / "04-new-tab.png"); note("tree-newtab", d.tree(p))
    d.type("https://example.com/"); time.sleep(1); d.screenshot(out / "05-typed.png")
    d.key("return"); time.sleep(6); d.screenshot(out / "06-loaded.png"); note("tree-loaded", d.tree(p)); note("windows-loaded", d.windows())
    subprocess.run(["screencapture", "-x", "-V", "4", str(out / "07.mov")])
    d.key("q", "cmd"); time.sleep(4); d.screenshot(out / "08-quit.png"); print("pid after quit", pid())
note("session-end", d.session())
