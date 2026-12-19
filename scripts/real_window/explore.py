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

note("modes", d.call("display-modes"))
import plistlib
info = plistlib.loads(Path("/Applications/Shaar.app/Contents/Info.plist").read_bytes())
print(info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"])
def pid():
    return (d.call("pid", info["CFBundleIdentifier"]) or [None])[0]
subprocess.run(["open", "-a", "/Applications/Shaar.app"], check=True)
p = wait_until(pid, 30); print("pid", p)
TRACE = r"""
#pragma D option quiet
#pragma D option switchrate=20hz
objc$target:NSNotificationCenter:-postNotificationName?object?userInfo?:entry,
objc$target:NSNotificationCenter:-postNotificationName?object?:entry
{ printf("%d post %s\n", walltimestamp / 1000000, copyinstr(*(user_addr_t *)copyin(arg2 + 16, 8))); }
objc$target:NSWindow:-toggleFullScreen?:entry { printf("%d toggleFullScreen\n", walltimestamp / 1000000); }
objc$target:NSWindow:-occlusionState:return { printf("%d occlusionState %d\n", walltimestamp / 1000000, arg1); }
"""
(out / "trace.d").write_text(TRACE)
trace = subprocess.Popen(["sudo", "dtrace", "-Z", "-p", str(p), "-s", str(out / "trace.d"), "-o", str(out / "trace.log")], stderr=(out / "trace.err").open("w"))
def step(name, wait):
    time.sleep(wait); d.screenshot(out / f"{name}.png"); note(f"windows-{name}", [w for w in d.windows(p)]); note(f"tree-{name}", d.tree(p))
def go(url):
    d.key("l", "cmd"); time.sleep(1.5); d.type(url); time.sleep(.5); d.key("return")
with d.watch(p, out / "watch.jsonl"):
    step("launch", 8)
    nodes = [n for n in walk(d.tree(p)) if "Skip Setup" in (n.get("title"), n.get("label"), n.get("value"))]
    print("skip", nodes, flush=True)
    d.click(*(center(nodes[0]["frame"]) if nodes else (475, 576)))
    step("after-skip", 4)
    d.key("t", "cmd"); step("newtab", 2)
    d.type("https://example.com/"); time.sleep(1); d.screenshot(out / "typed.png"); d.key("return"); step("example", 6)
    d.key("f", "cmd+ctrl"); step("native-fullscreen", 4); d.key("f", "cmd+ctrl"); time.sleep(3)
    for name, url in {"youtube": "https://www.youtube.com/watch?v=aqz-KE-bpKQ", "vimeo": "https://vimeo.com/76979871", "dailymotion": "https://www.dailymotion.com/video/x7tgad0", "archive": "https://archive.org/details/BigBuckBunny_124", "mdn": "https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/video", "ted": "https://www.ted.com/talks/tim_urban_inside_the_mind_of_a_master_procrastinator", "cspan": "https://www.c-span.org/", "bbc": "https://www.bbc.com/news/videos", "dw": "https://www.dw.com/en/live-tv/channel-english", "apnews": "https://apnews.com/video"}.items():
        go(url); step("site-" + name, 12)
    d.key("q", "cmd"); time.sleep(4); d.screenshot(out / "quit.png"); print("pid after quit", pid())
subprocess.run(["sudo", "ls", "-la", str(out)]); subprocess.run(["sudo", "chmod", "-R", "a+rwX", str(out)])
note("session-end", d.session())
