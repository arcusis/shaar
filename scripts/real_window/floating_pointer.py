# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Observe the pointer without moving it until the last picture has been checked."""

import ctypes
import statistics
import threading
import time


class Point(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


class PointerTrace:
    def __init__(self, view, label):
        self.view, self.label = view, label
        self.cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
        self.cg.CGEventCreate.argtypes = [ctypes.c_void_p]
        self.cg.CGEventCreate.restype = ctypes.c_void_p
        self.cg.CGEventGetLocation.argtypes = [ctypes.c_void_p]
        self.cg.CGEventGetLocation.restype = Point
        self.cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        self.cf.CFRelease.argtypes = [ctypes.c_void_p]
        self.cf.CFRelease.restype = None
        self.cg.CGEventSourceCounterForEventType.argtypes = [ctypes.c_int, ctypes.c_uint32]
        self.cg.CGEventSourceCounterForEventType.restype = ctypes.c_uint32
        self.started = time.monotonic()
        self.stop = threading.Event()
        self.moves = []
        self.data = {}
        self.worker = threading.Thread(target=self.observe, daemon=True)

    def sample(self):
        event = self.cg.CGEventCreate(None)
        try:
            point = self.cg.CGEventGetLocation(event)
        finally:
            self.cf.CFRelease(event)
        # Combined session state, mouseMoved. A click alone does not count as motion.
        count = self.cg.CGEventSourceCounterForEventType(0, 5)
        return {"ms": round((time.monotonic() - self.started) * 1000),
                "x": point.x, "y": point.y, "moves": count}

    def observe(self):
        previous = self.data["before"]
        while not self.stop.wait(0.01):
            point = self.sample()
            if any(point[k] != previous[k] for k in ("x", "y", "moves")):
                self.moves.append(point)
                previous = point

    def start(self):
        self.data["before"] = self.sample()
        self.worker.start()

    def mark(self, name):
        self.data[name] = self.sample()

    def bar(self, image, frame):
        # The fixture is solid orange here. The bottom gradient dims only the lower row.
        points = [(frame["x"] + frame["width"] * x, frame["y"] + frame["height"] * y)
                  for y in (0.35, 0.68) for x in (0.25, 0.5, 0.75)]
        pixels = self.view.desktop.pixels(image, points)
        top, low = [statistics.median(rgb[0] for rgb in row) for row in (pixels[:3], pixels[3:])]
        return {"pixels": pixels, "visible": low < top * 0.7 if top > 150 else None}

    def move_away(self, frame):
        desktop = self.view.desktop
        desktop.move(frame["x"] + frame["width"] / 2, frame["y"] + frame["height"] / 2)
        time.sleep(0.5)
        self.data["hover"] = self.bar(self.view.shoot("hover"), frame)
        self.mark("leaving frame")
        desktop.move(300, 400)
        self.mark("outside")
        samples = self.data["fade"] = []
        for number in range(12):
            image = self.view.shoot(f"outside-{number}")
            point = self.sample()
            samples.append({**point, **self.bar(image, frame)})
            if samples[-1]["visible"] is False:
                break
            time.sleep(0.1)

    def finish(self, frame, image, cross_check):
        try:
            self.data["frame"] = frame
            if frame:
                self.data["bar"] = self.bar(image, frame)
                if cross_check:
                    self.move_away(frame)
        finally:
            self.stop.set()
            self.worker.join()
            if frame:
                for p in [*self.moves, *self.data.values()]:
                    if isinstance(p, dict) and "moves" in p:
                        p["inside"] = (frame["x"] <= p["x"] < frame["x"] + frame["width"]
                                       and frame["y"] <= p["y"] < frame["y"] + frame["height"])
            opened = self.data.get("opened")
            self.data["first move after opening"] = next(
                (p for p in self.moves if opened and p["ms"] > opened["ms"]), None)
            self.data["motion"] = self.moves
            self.view.save(f"{self.label}-pointer.json", self.data)
