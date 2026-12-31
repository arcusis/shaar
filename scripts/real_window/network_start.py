# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Record only classified outbound headers and system events on disposable runners."""

from __future__ import annotations

import csv
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(1, str(Path(__file__).resolve().parents[1]))
from browser import Browser
from desktop import Desktop, static_text
from evidence import Evidence
from scenarios import large_upgrade as upgrade
from site_server import Site

DAEMONS = ("cupsd", "printtool", "nehelper", "networkextension", "nesessionmanager", "mDNSResponder", "tccd", "networkd",
           "localnetworkd", "networkserviceproxy", "syspolicyd")
PREDICATE = '(' + ' OR '.join(f'process == "{p}"' for p in DAEMONS) + (
    ' OR subsystem CONTAINS[c] "networkextension" OR process BEGINSWITH[c] "Shaar")'
    ' AND (eventMessage CONTAINS[c] "shaar" OR eventMessage CONTAINS[c] "local network"'
    ' OR eventMessage CONTAINS[c] "LocalNetwork" OR eventMessage CONTAINS[c] "multicast"'
    ' OR eventMessage CONTAINS[c] "_ipp" OR eventMessage CONTAINS[c] "_printer"'
    ' OR eventMessage CONTAINS[c] "DNSServiceBrowse" OR eventMessage CONTAINS[c] "cups"'
    ' OR eventMessage CONTAINS[c] "printbackend" OR eventMessage CONTAINS[c] "printtool")')
CAPTURE = ["/usr/sbin/tcpdump", "-p", "-i", "pktap,all", "-k", "NPD", "-Q", "dir=out",
           "-nn", "-tt", "-q", "-l", "-s", "256", "(tcp or udp) and not (dst net 127.0.0.0/8 or dst host ::1)"]
LOG = ["/usr/bin/log", "stream", "--style", "ndjson", "--level", "debug", "--predicate", PREDICATE]


def address_class(address):
    ip = ipaddress.ip_address(address.partition("%")[0])
    if ip.is_loopback:
        return "loopback"
    if str(ip) in ("224.0.0.251", "ff02::fb"):
        return "mdns"
    if str(ip) in ("239.255.255.250", "ff02::c"):
        return "ssdp"
    if ip.is_multicast:
        return "multicast"
    if ip.is_link_local:
        return "link-local"
    if ip.is_unspecified:
        return "unspecified"
    if str(ip) == "255.255.255.255":
        return "broadcast"
    return "public" if ip.is_global else "private"


def actor(text):
    lowered = text.lower()
    if "shaar" in lowered:
        for kind in ("renderer", "gpu", "alerts", "helper"):
            if kind in lowered:
                return "Shaar " + kind
        return "Shaar"
    if "arcusis" in lowered:
        return "Arcusis Browser"
    return ""


def packet(line):
    name = actor(line.partition(" > ")[0])
    if not name and "mdnsresponder" in line.lower():
        name = "mDNSResponder"
    if not name:
        return None
    match = re.search(r" > ([\da-fA-F:.%]+)\.(\d+):\s*(.*)", line)
    if not match:
        return name, "unparsed", "", ""
    try:
        target = address_class(match[1])
    except ValueError:
        return name, "unknown", "", ""
    if target == "loopback":
        return None
    protocol = "udp" if "udp" in match[3].lower() else "tcp"
    return name, protocol, target, int(match[2])


def system_event(line):
    try:
        record = json.loads(line)
    except ValueError:
        return None
    source = Path(record.get("processImagePath") or "").name
    name = source if source in DAEMONS else actor(source) or "networkextension"
    body = str(record.get("eventMessage", "")).lower()
    terms = ("_ipp._tcp", "_ipps._tcp", "_printer._tcp", "_pdl-datastream", "printtool", "cups",
             "printbackend", "dnsservicebrowse", "dnsserviceresolve", "queryrecord", "browse",
             "localnetwork", "local network", "multicast", "bonjour", "mdns", "privacy", "policy",
             "deny", "denied", "prompt", "browser", "resolve", "dns", "connect", "allow", "blocked")
    labels = [word for word in terms if word in body]
    client = actor(body)
    if not client:
        client = next((p for p in ("cupsd", "printtool", "mDNSResponder") if p.lower() in body), "")
    if not client and not labels:
        return None
    return name, "system", client, "+".join(labels) or "other"


def observe(browser):
    with Path("build/network-start.csv").open("w", newline="") as output:
        writer = csv.writer(output)
        writer.writerow(["seconds", "process", "source", "target", "port_or_event"])
        lock = threading.Lock()
        began = None

        def emit(*fields):
            if began is None:
                return
            with lock:
                writer.writerow([round(time.monotonic() - began, 3), *fields])
                output.flush()

        def listen(proc, classify):
            checked = False
            for line in proc.stdout:
                if not checked and began is not None and classify is packet and " > " in line:
                    emit("pktap", "control", "", "metadata" if "proc " in line else "headers")
                    checked = True
                row = classify(line)
                if row:
                    emit(*row)

        children = []
        try:
            for command, classify in ((CAPTURE, packet), (LOG, system_event)):
                proc = subprocess.Popen(["sudo", "-n", *command], stdout=subprocess.PIPE, text=True,
                                        errors="replace", stderr=subprocess.DEVNULL)
                children.append(proc)
                threading.Thread(target=listen, args=(proc, classify), daemon=True).start()
            time.sleep(1)
            if any(proc.poll() is not None for proc in children):
                raise RuntimeError("Startup observers did not start: " + str([p.poll() for p in children]))
            began = time.monotonic()
            emit("Shaar", "start", "", "")
            browser.start_app()
            seen = set()
            while time.monotonic() - began < 60:
                for window in browser.desktop.windows():
                    if window["owner"] != "UserNotificationCenter" or not window["alpha"]:
                        continue
                    if window["id"] in seen:
                        continue
                    try:
                        text = static_text(browser.desktop.tree(window["pid"])).lower()
                    except upgrade.DesktopError:
                        text = ""
                    if "local network" in text and "shaar" in text:
                        emit("UserNotificationCenter", "prompt", "Shaar", "local-network")
                        seen.add(window["id"])
                    elif window["id"] not in seen:
                        marker = ("window", window["id"])
                        if marker not in seen:
                            emit("UserNotificationCenter", "window", "", "unclassified")
                            seen.add(marker)
                time.sleep(.5)
            if not browser.running() or any(proc.poll() is not None for proc in children):
                raise RuntimeError("App or observers ended early")
            emit("Shaar", "end", "", "")
        finally:
            for proc in children:
                if proc.poll() is None:
                    print("Stopping observer", proc.pid, flush=True)
                    proc.terminate()
                    proc.wait(timeout=10)


def updated(browser, folder):
    browser.site.RequestHandlerClass = upgrade.AccountHandler
    with upgrade.replaced_app(browser):
        upgrade.install_old_version(browser, folder)
        parked = browser.app.with_name(upgrade.PARKED[upgrade.NEW])
        update = upgrade.Update(browser, folder, True)
        upgrade.forget_keychain_item()
        with upgrade.shared_keychain(folder, browser.app, parked):
            evidence = Evidence(folder / "setup")
            for name, action in list(upgrade.CASES.items())[:2]:
                case = upgrade.UpdateCase(browser, evidence, name)
                case.begin()
                action(case, update)
            update.require_data()
            update.put_copy_back()
            update.install(upgrade.NEW)
            upgrade.plant_old_ai_control(update)
            try:
                observe(browser)
            finally:
                upgrade.stop(browser)


def main():
    if (os.environ.get("GITHUB_ACTIONS") != "true"
            or os.environ.get("GITHUB_REF") != "refs/heads/test/local-network-prompt"):
        raise SystemExit("Only the dedicated Actions branch can run this measurement")
    browser = Browser(Path("/Applications/Shaar.app"), Desktop(Path("build/real-window-tools")), Site())
    print("Signing:", upgrade.toolchain.inspect_bundle(browser.app).get("signing", "unknown"))
    browser.reset_profile()
    if os.environ["MODE"] == "upgrade":
        with tempfile.TemporaryDirectory() as folder:
            updated(browser, Path(folder))
    else:
        observe(browser)
        upgrade.stop(browser)


if __name__ == "__main__":
    main()
