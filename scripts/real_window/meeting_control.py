# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Exact-version Chrome for Testing on the disposable macOS runner."""

from __future__ import annotations

from contextlib import contextmanager
import hashlib
import json
from pathlib import Path
import socket
import subprocess
from urllib.request import Request, urlopen

from desktop import wait_until
from site_server import ROOT


def install(directory: Path, name: str, version: str, digest: str) -> None:
    url = f"https://storage.googleapis.com/chrome-for-testing-public/{version}/mac-arm64/{name}-mac-arm64.zip"
    archive = directory / f"{name}.zip"
    subprocess.run(["curl", "-fsSL", "--retry", "2", "-o", archive, url], check=True, timeout=180)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        raise ValueError("Unexpected archive for " + name)
    subprocess.run(["ditto", "-x", "-k", archive, directory], check=True)


def request(url: str, data: dict | None = None, method: str | None = None):
    body = None if data is None else json.dumps(data).encode()
    with urlopen(Request(url, data=body, method=method, headers={"Content-Type": "application/json"}),
                 timeout=55) as response:
        return json.load(response)["value"]


class Control:
    def __init__(self, endpoint: str):
        self.endpoint = endpoint

    def go(self, url: str) -> None:
        request(self.endpoint + "/url", {"url": url})

    def value(self, expression: str):
        return request(self.endpoint + "/execute/sync", {"script": "return " + expression, "args": []})

    def result(self) -> dict:
        return self.value("window.result")

    def click(self) -> None:
        request(self.endpoint + "/window", {"handle": request(self.endpoint + "/window")})
        button = request(self.endpoint + "/element", {"using": "css selector", "value": "button"})
        request(self.endpoint + "/element/" + next(iter(button.values())) + "/click", {})

    def logs(self) -> tuple[list, list]:
        def read(kind: str) -> list:
            return request(self.endpoint + "/se/log", {"type": kind})

        messages = [{"text": row["message"], "level": row["level"]} for row in read("browser")]
        requests = {}
        for row in read("performance"):
            event = json.loads(row["message"])["message"]
            params = event["params"]
            if event["method"] == "Network.requestWillBeSent":
                requests[params["requestId"]] = {"url": params["request"]["url"]}
            if event["method"] == "Network.loadingFailed":
                requests.setdefault(params["requestId"], {}).update(state="failed", error=params["errorText"])
            if event["method"] == "Network.responseReceived":
                requests.setdefault(params["requestId"], {}).update(status=params["response"]["status"])
        return messages, list(requests.values())


def ready(endpoint: str) -> bool:
    try:
        return request(endpoint + "/status")["ready"]
    except OSError:
        return False


@contextmanager
def standard_browser(directory: Path):
    version = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())["chromium"]["version"]
    install(directory, "chrome", version, "0e0e58f94dc8e560097a479a38d4ca50371aef9f3b67e786c1184d1692ea31b8")
    install(directory, "chromedriver", version, "02c630390cdf590def8eebf1ab3548b5d1d17603e7385fef8546e88937f8d3e9")
    executable = directory / "chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"
    driver = directory / "chromedriver-mac-arm64/chromedriver"
    with socket.socket() as local:
        local.bind(("127.0.0.1", 0))
        port = local.getsockname()[1]
    endpoint = f"http://127.0.0.1:{port}"
    process = subprocess.Popen([driver, f"--port={port}"])
    try:
        if not wait_until(lambda: ready(endpoint), 10):
            raise TimeoutError("ChromeDriver did not start")
        options = {"binary": str(executable), "args": ["--mute-audio", "--use-mock-keychain"],
                   "excludeSwitches": ["disable-background-timer-throttling", "disable-backgrounding-occluded-windows",
                                       "disable-popup-blocking", "disable-features", "disable-background-networking"]}
        caps = {"browserName": "chrome", "goog:chromeOptions": options,
                "goog:loggingPrefs": {"browser": "ALL", "performance": "ALL"}}
        session = request(endpoint + "/session", {"capabilities": {"alwaysMatch": caps}})
        url = endpoint + "/session/" + session["sessionId"]
        try:
            if session["capabilities"]["browserVersion"] != version:
                raise ValueError("The comparison build did not match")
            yield Control(url)
        finally:
            request(url, method="DELETE")
    finally:
        process.terminate()
        process.wait(timeout=10)
