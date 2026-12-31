#!/usr/bin/env python3
"""GARLAND - Christmas lights along the edges of every monitor (Linux and macOS).

Easiest start: ./garland  (same folder; it brings Qt along on the first run)
Help:          ./garland help

Never goes online, needs no root. All the code is in this file.
Settings and log: ~/.config/garland (Linux), ~/Library/Application Support/Garland (macOS).
"""
import argparse
import ctypes
import ctypes.util
import fcntl
import math
import os
import re
import socket
import subprocess
import sys
import time
from pathlib import Path

MAC = sys.platform == "darwin"
HERE = Path(__file__).resolve().parent
if os.environ.get("GARLAND_HOME"):
    DATA = Path(os.environ["GARLAND_HOME"])
elif MAC:
    DATA = Path.home() / "Library/Application Support/Garland"
else:
    DATA = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "garland"
SETTINGS, LOG, SOCKET, LOCK = (DATA / n for n in ("settings.txt", "garland.log", "control", "lock"))

STYLES = ("classic", "swags", "icicles", "frame")
MODES = ("all", "wave", "chase", "blend", "flash", "fade", "twinkle", "steady")
COLORS = ("multi", "warm", "cool", "redgreen", "red", "blue", "pink")
LANGS = ("auto", "en", "ru", "uk")


def log(text):
    try:
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + text + "\n")
    except OSError:
        pass


# ---------------------------------------------------------------- settings
def unit(v):
    return max(0.0, min(1.0, v))


class Settings:
    COMMON, SHAPE = ("speed", "brightness", "size"), ("density", "length", "spread")

    def __init__(self, file=None):
        self.file = file
        self.on = True
        self.mode = self.palette = self.style = self.lang = 0
        self.custom = 0x00E6BE
        self.common = [0.5, 1.0, 0.4]
        self.shape = [[0.6, 0.45, 0.4], [0.45, 0.35, 0.45], [0.6, 0.35, 0.7], [0.6, 0.92, 0.4]]
        self.read()

    def read(self):
        if not self.file or not self.file.exists():
            return
        for line in self.file.read_text(encoding="utf-8").splitlines():
            key, _, value = line.partition("=")
            try:
                f = float(value)
                n = int(f)
            except (ValueError, OverflowError):
                continue
            for name, count in (("mode", 8), ("palette", 8), ("style", 4), ("lang", 4), ("custom", 0x1000000)):
                if key == name:
                    setattr(self, name, max(0, min(count - 1, n)))
            for i in range(3):
                if key == self.COMMON[i]:
                    self.common[i] = unit(f)
                for st in range(4):
                    if key == self.SHAPE[i] + str(st):
                        self.shape[st][i] = unit(f)

    def save(self):
        if not self.file:
            return
        out = [f"{k}={getattr(self, k)}" for k in ("mode", "palette", "style", "lang", "custom")]
        out += [f"{k}={v:.3f}" for k, v in zip(self.COMMON, self.common)]
        out += [f"{k}{st}={v:.3f}" for st in range(4) for k, v in zip(self.SHAPE, self.shape[st])]
        try:
            self.file.write_text("\n".join(out) + "\n", encoding="utf-8")
        except OSError as e:
            log(f"settings not saved: {e}")

    def slider(self, i):
        return self.common[i] if i < 3 else self.shape[self.style][i - 3]

    def set_slider(self, i, v):
        if i < 3:
            self.common[i] = v
        else:
            self.shape[self.style][i - 3] = v

    bulb_scale = property(lambda s: 0.7 + 0.8 * s.common[2])
    tempo = property(lambda s: 0.25 * 12 ** s.common[0])
    gain = property(lambda s: 0.15 + 0.85 * s.common[1])


# ------------------------------------------------- what every bulb does now
def rnd(i, salt):
    """Repeatable noise 0..1, the same as in the Windows version."""
    h = (i * 374761393 + salt * 668265263) & 0xFFFFFFFF
    h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF
    return ((h ^ (h >> 16)) & 0xFFFFFF) / 16777216.0


def smooth(x):
    x = max(0.0, min(1.0, x))
    return x * x * (3 - 2 * x)


def mix(a, b, t):
    return tuple(int(p + (q - p) * t) for p, q in zip(a, b))


def rgb(n):
    return n >> 16 & 255, n >> 8 & 255, n & 255


PALETTES = [[rgb(c) for c in p] for p in (
    (0xFF2414, 0xFFA010, 0x12DC40, 0x2A5CFF), (0xFFB040, 0xFFC468), (0xD4E6FF, 0x9CC6FF), (0xFF2414, 0x12DC40),
    (0xFF1E12, 0xFF4A24), (0x1C48FF, 0x18A8FF), (0xFF3C9C, 0x9440FF))]
WHITE = (255, 255, 255)


class Lights:
    SHOW = 14.0      # seconds for each program of "all in turn"
    BLEND_STEPS = 12

    def __init__(self, settings):
        self.set = settings
        self.phase = self.show_time = 0.0    # the phase grows with the tempo, so moving the slider never makes the lights jump
        self.level = []

    def palette(self, index):
        if index < len(PALETTES):
            return PALETTES[index]
        c = rgb(self.set.custom)
        return [c, mix(c, WHITE, 0.3)]

    @property
    def active(self):
        return self.set.mode or 1 + int(self.show_time / self.SHOW) % 6

    def step(self, dt, count):
        """True when at least one bulb changed."""
        self.phase += dt * self.set.tempo
        self.show_time += dt
        if len(self.level) != count:
            self.level = (self.level + [0.0] * count)[:count]
        up, down = 1 - math.exp(-dt / 0.045), 1 - math.exp(-dt / 0.13)   # a filament warms up faster than it cools
        changed = False
        gain, on, level = self.set.gain, self.set.on, self.level
        if self.set.mode == 0:                                         # dip between two programs
            p = self.show_time % self.SHOW
            gain *= smooth(min(p, self.SHOW - p) / 0.5)
        target = self.target()
        for i in range(count):
            d = (target(i) * gain if on else 0.0) - level[i]
            if -0.002 < d < 0.002:
                if d:
                    level[i] += d
                    changed = True
                continue
            level[i] += d * (up if d > 0 else down)
            changed = True
        return changed or (on and self.active == 3)

    def target(self):
        t, mode = self.phase, self.active
        if mode == 1:
            return lambda i: 0.08 + 0.92 * (0.5 + 0.5 * math.sin(i * 0.42 - t * 3.2)) ** 1.6
        if mode == 2:
            def chase(i):
                p = (i - t * 3.4) % 4
                return 0.05 + 0.95 * smooth(1.25 - min(p, 4 - p))
            return chase
        if mode == 4:    # two halves take turns with a double flash; the rate is capped below 3 flashes a second
            v = [1.0 if q < 0.13 or 0.22 < q < 0.35 else 0.04 for q in ((t * 0.42) % 1, (t * 0.42 + 0.5) % 1)]
            return lambda i: v[i & 1]
        if mode == 5:
            v5 = 0.02 + 0.98 * (0.5 - 0.5 * math.cos(t * 1.7)) ** 1.3
            return lambda i: v5
        if mode == 6:
            def twinkle(i):
                k = t / (1.3 + 2.6 * rnd(i, 1)) + rnd(i, 2)
                p = k - math.floor(k)
                return 0.13 + 0.87 * (0.45 + 0.55 * rnd(i, math.floor(k) + 7)) * (p / 0.06 if p < 0.06 else math.exp(-(p - 0.06) * 5))
            return twinkle
        return lambda i: 1.0

    def color(self, i, pal):
        if self.active != 3:
            return pal[i % len(pal)]
        p = (i * 0.16 - self.phase * 0.9) % len(pal)
        a = int(p) % len(pal)
        n = self.BLEND_STEPS                                           # in steps, so that tinted pictures can be reused
        return mix(pal[a], pal[(a + 1) % len(pal)], round(smooth(p - math.floor(p)) * n) / n)


# ------------- how the wire hangs: the same maths as Shape in windows/garland.ps1
MID, REACH = 21.0, 39.0      # from the wire to the middle of the glass; radius of the halo


def lerp(a, b, t):
    return a + (b - a) * t


def walk(points, gap, first):
    """Evenly spaced points along a wire: x, y, direction, distance."""
    out, nxt, done = [], first, 0.0
    for (ax, ay), (bx, by) in zip(points, points[1:]):
        dx, dy = bx - ax, by - ay
        n = math.hypot(dx, dy)
        if n <= 0:
            continue
        while nxt <= done + n:
            t = (nxt - done) / n
            out.append((ax + dx * t, ay + dy * t, dx / n, dy / n, nxt))
            nxt += gap
        done += n
    return out


def length(points):
    return sum(math.dist(a, b) for a, b in zip(points, points[1:]))


class Shape:
    MAX_SPOTS = 900

    def __init__(self, style, w, h, u, params, seed=0):
        self.w, self.h, self.seed = w, h, seed
        self.d, self.l, self.v = params
        self.u = u * 0.74 if style == 2 else u
        self.wires, self.spots, self.panes = [], [], []      # polylines; (x, y, tilt); (x, y, w, h)
        (self.classic, self.swags, self.icicles, self.frame)[style]()

    def noise(self, i, salt):
        return rnd(i + self.seed * 101, salt) - 0.5

    def jitter(self, i):
        return self.noise(i, 5) * 0.42

    def hang(self, x0, x1, top, span, depth, uneven, most):
        """Wire between nails on the top edge, one catenary after another."""
        n = max(1, round((x1 - x0) / span))
        wd = [1 + uneven * 1.1 * self.noise(i, 3) for i in range(n)]
        path, x, a = [], x0, 1.4
        c = math.cosh(a) - 1
        for i in range(n):
            w = (x1 - x0) * wd[i] / sum(wd)
            sag = min(most, depth * (1 + uneven * 1.2 * self.noise(i, 4)))
            steps = max(8, int((w + 2 * sag) / (4 * self.u)))
            for k in range(0 if i == 0 else 1, steps + 1):
                t = k / steps
                path.append((x + w * t, top + sag * (1 - (math.cosh(a * (2 * t - 1)) - 1) / c)))
            x += w
        return path

    def beads(self, wire, gap):
        total = length(wire)
        n = max(2, min(self.MAX_SPOTS, round(total / gap)))
        return walk(wire, total / n, total / n / 2)

    def lowest(self):
        return max(s[1] for s in self.spots)

    def top_pane(self):
        self.panes.append((0, 0, self.w, min(self.h, self.lowest() + (MID + REACH) * self.u + 2)))

    def garland(self, path, gap):
        self.wires.append(path)
        self.spots = [(q[0], q[1], self.jitter(i)) for i, q in enumerate(self.beads(path, gap))]
        self.top_pane()

    def classic(self):
        u = self.u
        self.garland(self.hang(0, self.w, 3 * u, 205 * u, lerp(4, 26, self.l) * u, self.v, self.h / 3), lerp(64, 26, self.d) * u)

    def swags(self):
        u = self.u
        self.garland(self.hang(0, self.w, 3 * u, lerp(430, 130, self.d) * u, lerp(30, 270, self.l) * u, self.v, self.h * 0.6), 36 * u)

    def icicles(self):
        u, v, w = self.u, self.v, self.w
        top = self.hang(0, w, 3 * u, 260 * u, 7 * u, v, self.h / 3)
        self.wires.append(top)
        bead, most = 31 * u, min(self.h * 0.8, lerp(60, 720, self.l) * u)
        mean = max(1, most * (1 - 0.43 * v) / bead)
        n = max(2, round(w / max(lerp(125, 38, self.d) * u, w * mean / self.MAX_SPOTS)))
        gap, index = w / n, 0
        for i in range(n):
            x = (i + 0.5 + 0.5 * v * self.noise(i, 11)) * gap
            y = next(a[1] + (b[1] - a[1]) * (x - a[0]) / max(0.001, b[0] - a[0]) for a, b in zip(top, top[1:]) if b[0] >= x)
            beads = max(1, round(most * (1 - 0.86 * v * (self.noise(i, 12) + 0.5)) / bead))
            lean, wav, steps = self.noise(i, 13) * 0.05, self.noise(i, 14) * 9 * u, max(4, beads * 6)
            strand = []
            for k in range(steps + 1):
                q = k / steps * beads * bead
                strand.append((x + lean * q + wav * math.sin(q / (70 * u)), y + q))
            self.wires.append(strand)
            step = length(strand) / beads * 0.9999
            for j, q in enumerate(walk(strand, step, step)[:beads], 1):
                side = 1 if (i + j) & 1 else -1
                tilt = self.jitter(index) * 0.4 if j == beads else side * 0.72 + self.jitter(index)
                self.spots.append((q[0], q[1], tilt))
                index += 1
        self.top_pane()

    def frame(self):
        """One wire: up the left edge, along the top, down the right edge."""
        u, w = self.u, self.w
        x0, top, r, amp = 11 * u, 3 * u, 16 * u, self.v * 11 * u
        down = lerp(0.12, 1, self.l) * (self.h - 40 * u)

        def sway(y, side):
            ease = unit((y - r) / (60 * u))
            return ease * amp * (0.5 + 0.5 * math.sin(y / (74 * u) + side * 1.9 + self.noise(side, 9) * 6))

        path, y = [], down
        while y > r:
            path.append((x0 + sway(y, 0), y))
            y -= 5 * u
        arc = [math.pi / 2 * k / 6 for k in range(7)]
        path += [(x0 + r - r * math.cos(a), top + r - r * math.sin(a)) for a in arc]
        path += self.hang(x0 + r + 1, w - x0 - r - 1, top, 230 * u, 11 * u, self.v, self.h / 3)
        path += [(w - x0 - r + r * math.sin(a), top + r - r * math.cos(a)) for a in arc]
        y = top + r + 5 * u
        while y < down:
            path.append((w - x0 - sway(y, 1), y))
            y += 5 * u
        self.wires.append(path)
        low = 0.0
        for i, q in enumerate(self.beads(path, lerp(64, 26, self.d) * u)):
            side = 0 if abs(q[3]) < 0.75 else -1 if q[0] < w / 2 else 1          # on the sides the bulbs look inwards and down
            self.spots.append((q[0], q[1], side * (0.35 if i & 1 else 0.95) + self.jitter(i)))
            if not side:
                low = max(low, q[1])
        room = (MID + REACH) * u
        h, wide, end = math.ceil(min(self.h, low + room + 2)), x0 + amp + room, min(self.h, self.lowest() + room)
        self.panes.append((0, 0, w, h))
        if end > h:
            self.panes += [(0, h, wide, end - h), (w - wide, h, wide, end - h)]


# ================================================================== the window part (needs Qt)
def load_qt():
    global QtCore, QtGui, QtWidgets, Qt, QPointF, QRectF, QColor, QPainter, QPen, QPainterPath
    if not MAC and "QT_QPA_PLATFORM" not in os.environ and os.environ.get("DISPLAY"):
        os.environ["QT_QPA_PLATFORM"] = "xcb"        # Wayland itself does not let a program place its windows; XWayland does
    from PySide6 import QtCore, QtGui, QtWidgets
    from PySide6.QtCore import QPointF, QRectF, Qt
    from PySide6.QtGui import QColor, QPainter, QPainterPath, QPen


WORDS = {
    "en": ("All in turn|Wave|Chase|Blend|Flash|Fade|Twinkle|Steady|Classic|Swags|Icicles|Frame|Multicolour|Warm white|Cool white|"
           "Red and green|Red|Blue|Pink and violet|Your own colour|Speed|Brightness|Bulb size|Density|Length|Spread|Start at login|"
           "Take down|Pull the plug|Plug it in|Next mode|Garland|Control box"),
    "ru": ("Всё по очереди|Волна|Бегущие огни|Перелив|Вспышки|Затухание|Мерцание|Постоянный|Классика|Дуги|Сосульки|Рамка|Разноцветная|"
           "Тёплый свет|Холодный свет|Красно-зелёная|Красная|Синяя|Розово-сиреневая|Свой цвет|Скорость|Яркость|Размер|Плотность|Длина|"
           "Разброс|Автозапуск|Снять гирлянду|Выдернуть вилку|Воткнуть вилку|Следующий режим|Гирлянда|Пульт"),
    "uk": ("Усе по черзі|Хвиля|Біжучі вогні|Перелив|Спалахи|Згасання|Мерехтіння|Постійний|Класика|Дуги|Бурульки|Рамка|Різнобарвна|"
           "Тепле світло|Холодне світло|Червоно-зелена|Червона|Синя|Рожево-бузкова|Свій колір|Швидкість|Яскравість|Розмір|Щільність|"
           "Довжина|Розкид|Автозапуск|Зняти гірлянду|Витягти вилку|Увімкнути вилку|Наступний режим|Гірлянда|Пульт"),
}
WORDS = {k: v.split("|") for k, v in WORDS.items()}
W_STYLE, W_COLOR, W_SLIDER, W_AUTO, W_EXIT, W_PULL, W_PLUG, W_NEXT, W_NAME, W_BOX = 8, 12, 20, 26, 27, 28, 29, 30, 31, 32
_words = WORDS["en"]


def use_language(choice):
    global _words
    code = LANGS[choice] if choice else QtCore.QLocale.system().uiLanguages()[0][:2] if QtCore.QLocale.system().uiLanguages() else "en"
    _words = WORDS.get(code, WORDS["en"])


def tr(i):
    return _words[i]


def qc(c, a=255):
    return QColor((c >> 16) & 255, (c >> 8) & 255, c & 255, a) if isinstance(c, int) else QColor(*c, a)


def grad(x1, y1, x2, y2, *stops):
    g = QtGui.QLinearGradient(x1, y1, x2, y2)
    for i, c in enumerate(stops):
        pos, col = c if isinstance(c, tuple) and isinstance(c[1], QColor) else (i / (len(stops) - 1), c)
        g.setColorAt(pos, col)
    return g


# ---------------------------------------------------- pictures of a single bulb
class Bulbs:
    """Halos, lit and unlit glass, drawn once for each tint and tilt and then reused."""
    TILT = 0.09

    def __init__(self, u, dpr):
        self.u, self.dpr, self.cache = u, dpr, {}
        self.glass = QPainterPath()
        side = [(self.half(k / 40), 10 + 22 * k / 40) for k in range(41)]
        self.glass.addPolygon(QtGui.QPolygonF([QPointF(-a, v) for a, v in side] + [QPointF(a, v) for a, v in reversed(side)]))
        self.glass.closeSubpath()

    @staticmethod
    def half(t):
        v = 6.6 * max(0.0, math.sin(math.pi * t ** 0.72)) ** 0.62 * (1 - 0.22 * t)
        return v + (2.6 * (1 - t / 0.12) if t < 0.12 else 0)

    def canvas(self, w, h):
        pm = QtGui.QPixmap(math.ceil(w * self.dpr), math.ceil(h * self.dpr))
        pm.setDevicePixelRatio(self.dpr)
        pm.fill(Qt.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.Antialiasing)
        return pm, p

    def halo(self, color):
        key = ("halo", color)
        if key not in self.cache:
            r = REACH * self.u
            pm, p = self.canvas(2 * r, 2 * r)
            g = QtGui.QRadialGradient(r, r, r)
            for k in range(13):
                f = 1 - k / 12
                g.setColorAt(k / 12, qc(color, int(255 * (0.74 * f ** 3 + 0.10 * f * f))))
            p.fillRect(QRectF(0, 0, 2 * r, 2 * r), g)
            p.end()
            self.cache[key] = pm
        return self.cache[key]

    def body(self, color, tilt, lit):
        """A square picture with the hanging point in its centre."""
        key = (lit, color, tilt)
        if key not in self.cache:
            r = 34 * self.u
            pm, p = self.canvas(2 * r, 2 * r)
            p.translate(r, r)
            p.rotate(math.degrees(tilt * self.TILT))
            p.scale(self.u, self.u)
            (self.draw_lit if lit else self.draw_glass)(p, color)
            p.end()
            self.cache[key] = pm
        return self.cache[key]

    def draw_lit(self, p, color):
        g = QtGui.QRadialGradient(0, 19, 13)
        for pos, c in ((0, mix(color, WHITE, 0.97)), (0.2, mix(color, WHITE, 0.85)), (0.42, mix(color, WHITE, 0.25)), (0.6, color), (1, mix(color, (0, 0, 0), 0.22))):
            g.setColorAt(pos, qc(c, 250))
        p.fillPath(self.glass, g)
        p.setClipPath(self.glass)
        p.setPen(QPen(qc(mix(color, (0, 0, 0), 0.3), 130), 1.1))
        p.drawPath(self.glass)

    def draw_glass(self, p, color):
        dim, dark = mix((0, 0, 0), color, 0.36), mix((0, 0, 0), color, 0.22)
        p.fillPath(self.glass, grad(-7, 0, 7, 0, (0, qc(dark, 236)), (0.3, qc(dim, 150)), (0.7, qc(dim, 140)), (1, qc(dark, 236))))
        p.setClipPath(self.glass)
        p.setPen(QPen(QColor(255, 255, 255, 46), 0.6))
        for s in (-1, 1):
            p.drawLine(QPointF(s * 1.6, 10), QPointF(s * 1.1, 19))
        p.drawLine(QPointF(-1.1, 19), QPointF(1.1, 19))
        p.setPen(Qt.NoPen)
        for x, y, rx, ry, a in ((-2.7, 16.5, 1.1, 4.6, 125), (3.4, 21.5, 0.9, 3.8, 60)):
            g = QtGui.QRadialGradient(0, 0, 1)
            g.setColorAt(0, QColor(255, 255, 255, a))
            g.setColorAt(0.5, QColor(255, 255, 255, int(a * 0.7)))
            g.setColorAt(1, QColor(255, 255, 255, 0))
            p.save()
            p.translate(x, y)
            p.scale(rx * 1.3, ry * 1.2)
            p.fillRect(QRectF(-1, -1, 2, 2), g)
            p.restore()


def draw_twist(p, wire, u):
    """Two black insulated strands wound around each other: at every crossing the other one is in front."""
    turn, amp = 4.1 * u, 1.15 * u
    line = walk(wire, max(0.8, 1.1 * u), 0.0)
    if len(line) < 3:
        return

    def pen(color, width):
        return QPen(color, width, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin)
    body, rim, low, soft = pen(QColor(17, 18, 20), 2.1 * u), pen(QColor(96, 100, 108), 0.62 * u), pen(QColor(52, 55, 60), 0.55 * u), pen(QColor(0, 0, 0, 48), 3.2 * u)
    p.setPen(soft)
    p.drawPolyline([QPointF(q[0] + 0.9 * u, q[1] + 1.9 * u) for q in line])
    half = [math.floor(q[4] / (turn * math.pi) + 0.5) for q in line]
    a = 0
    while a < len(line) - 1:
        b = a + 1
        while b < len(line) - 1 and half[b] == half[a]:
            b += 1
        front = -1 if half[a] & 1 else 1
        for sign, light in ((-front, low), (front, rim)):
            s = []
            for x, y, dx, dy, at in line[a:b + 1]:
                o = sign * amp * math.sin(at / turn)
                s.append(QPointF(x - dy * o, y + dx * o))
            p.setPen(body)
            p.drawPolyline(s)
            p.setPen(light)
            p.drawPolyline([QPointF(q.x() - 0.32 * u, q.y() - 0.45 * u) for q in s])
        a = b


def draw_socket(p):
    """A black ribbed socket, drawn pointing down from the wire."""
    p.setPen(Qt.NoPen)
    for x, y, w, h in ((-2.5, -2, 5, 5), (-3.9, 1.6, 7.8, 10.2), (-4.5, 9.6, 9, 2.5)):
        p.setBrush(grad(x, 0, x + w, 0, (0, QColor(20, 21, 23)), (0.24, QColor(108, 112, 120)), (0.42, QColor(34, 36, 39)), (0.85, QColor(9, 10, 11)), (1, QColor(44, 46, 50))))
        p.drawRoundedRect(QRectF(x, y, w, h), min(h / 2.2, 1.5), min(h / 2.2, 1.5))
    p.setPen(QPen(QColor(0, 0, 0, 150), 0.7))
    for k in range(3):
        p.drawLine(QPointF(-3.7, 3.9 + 1.9 * k), QPointF(3.7, 3.9 + 1.9 * k))


# ---------------------------------------------- the garland of one monitor
def make_strip(settings, lights, area, dpr, first=0, seed=0):
    return Strip(settings, lights, area, dpr, first, seed)


class Strip:
    def __init__(self, settings, lights, area, dpr, first, seed):
        """area = (x, y, w, h) of the free part of the monitor, in Qt units."""
        self.set, self.lights, self.area, self.dpr, self.first = settings, lights, area, dpr, first
        self.shape = Shape(settings.style, area[2], area[3], settings.bulb_scale, settings.shape[settings.style], seed)
        self.u = self.shape.u
        self.bulbs = Bulbs(self.u, dpr)
        self.spots = []
        for x, y, tilt in self.shape.spots:
            k = round(tilt / Bulbs.TILT)
            a = k * Bulbs.TILT
            self.spots.append((x, y, k, x - math.sin(a) * MID * self.u, y + math.cos(a) * MID * self.u))
        self.panes = []
        for x, y, w, h in self.shape.panes:
            r = QtCore.QRect(int(x), int(y), math.ceil(x + w) - int(x), math.ceil(y + h) - int(y))
            self.panes.append((r, self.draw_still(r), self.near(r)))
        self.windows, self.covered, self.shown = [], False, False

    def near(self, r):
        m = REACH * self.u
        return [i for i, s in enumerate(self.spots) if r.left() - m < s[3] < r.right() + m and r.top() - m < s[4] < r.bottom() + m]

    def draw_still(self, r):
        """Wire and sockets: drawn once, copied into every frame."""
        pm = QtGui.QPixmap(math.ceil(r.width() * self.dpr), math.ceil(r.height() * self.dpr))
        pm.setDevicePixelRatio(self.dpr)
        pm.fill(Qt.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.Antialiasing)
        p.translate(-r.x(), -r.y())
        for wire in self.shape.wires:
            draw_twist(p, wire, self.u)
        for i in self.near(r):
            x, y, k = self.spots[i][:3]
            p.save()
            p.translate(x, y)
            p.rotate(math.degrees(k * Bulbs.TILT))
            p.scale(self.u, self.u)
            draw_socket(p)
            p.restore()
        p.end()
        return pm

    def paint(self, p, index):
        r, still, near = self.panes[index]
        p.setRenderHint(QPainter.SmoothPixmapTransform, False)
        p.drawPixmap(0, 0, still)
        lights, bulbs, first = self.lights, self.bulbs, self.first
        pal = lights.palette(self.set.palette)
        ox, oy, b, h = r.x(), r.y(), 34 * self.u, REACH * self.u
        lit = []
        for i in near:
            x, y, k, mx, my = self.spots[i]
            color, level = lights.color(first + i, pal), lights.level[first + i]
            at = QPointF(x - ox - b, y - oy - b)
            if level < 0.97:
                p.drawPixmap(at, bulbs.body(color, k, False))
            if level > 0.01:
                lit.append((at, QPointF(mx - ox - h, my - oy - h), color, k, min(1.0, level)))
        for at, halo, color, k, level in lit:
            p.setOpacity(level)
            p.drawPixmap(halo, bulbs.halo(color))
            p.drawPixmap(at, bulbs.body(color, k, True))
        p.setOpacity(1)

    def picture(self):
        """The whole monitor, for diagnostics."""
        img = QtGui.QImage(round(self.area[2] * self.dpr), round(self.area[3] * self.dpr), QtGui.QImage.Format_ARGB32_Premultiplied)
        img.setDevicePixelRatio(self.dpr)
        img.fill(Qt.transparent)
        p = QPainter(img)
        for i, (r, _, _) in enumerate(self.panes):
            p.save()
            p.translate(r.topLeft())
            p.setClipRect(0, 0, r.width(), r.height())
            self.paint(p, i)
            p.restore()
        p.end()
        return img

    def show(self):
        want = not self.covered
        if want == self.shown:
            return
        self.shown = want
        if want and not self.windows:
            self.windows = [PaneWindow(self, i) for i in range(len(self.panes))]
        for w in self.windows:
            w.setVisible(want)
            if want and MAC:
                mac_window(w)

    def update(self):
        for w in self.windows:
            w.update()

    def raise_(self):
        if self.shown and not MAC:
            for w in self.windows:
                w.raise_()

    def close(self):
        for w in self.windows:
            w.close()
            w.deleteLater()
        self.windows = []


def make_window_classes():
    global PaneWindow, Panel

    class PaneWindow(QtWidgets.QWidget):
        def __init__(self, strip, index):
            flags = Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool | Qt.WindowTransparentForInput | Qt.WindowDoesNotAcceptFocus | Qt.NoDropShadowWindowHint
            if not MAC:
                flags |= Qt.X11BypassWindowManagerHint          # window managers would push it out from under their panels
            super().__init__(None, flags)
            self.strip, self.index = strip, index
            for a in (Qt.WA_TranslucentBackground, Qt.WA_ShowWithoutActivating, Qt.WA_TransparentForMouseEvents, Qt.WA_MacAlwaysShowToolWindow):
                self.setAttribute(a)
            r = strip.panes[index][0]
            self.setGeometry(strip.area[0] + r.x(), strip.area[1] + r.y(), r.width(), r.height())

        def paintEvent(self, _):
            p = QPainter(self)
            self.strip.paint(p, self.index)
            p.end()

    Panel = make_panel_class()


# ------------------------------------ the control box, plug and wall socket
def make_panel_class():
    W, H = 440, 606
    BX, BY, BW, BH = 20, 176, 400, 408
    BTN, BTN_R = (90, 242), 38
    TILE_Y, TILE_W, TILE_H, SW_Y, SL_W, SL_Y, SL_STEP, FOOT = 314, 84, 60, 408, 100, 454, 32, 563

    def mode_rect(i):
        return QRectF(158 + i // 4 * 128, 192 + i % 4 * 25, 126, 24)

    def tile_rect(i):
        return QRectF(BX + 20 + i * (TILE_W + 8), TILE_Y, TILE_W, TILE_H)

    def swatch_rect(i):
        return QRectF(BX + 32 + i * 44.8, SW_Y - 11, 22, 22)

    def slider_pos(i):
        return (114 if i < 3 else 302), SL_Y + i % 3 * SL_STEP

    def rounded(p, r, radius, brush=None, pen=None):
        p.setBrush(brush if brush is not None else Qt.NoBrush)
        p.setPen(pen if pen is not None else Qt.NoPen)
        p.drawRoundedRect(r, radius, radius)

    def shadow(p, r, radius, dy, size, alpha):
        for i in range(size, -1, -1):       # thin at the rim, denser towards the body
            rounded(p, r.adjusted(-i, -i + dy, i, i + dy), radius + i, QColor(0, 0, 0, max(1, round(alpha * (1 - i / (size + 1)) ** 1.6))))

    def text(p, s, x, y, size, color, bold=False, align="left", room=400):
        f = QtGui.QFont(QtWidgets.QApplication.font())
        f.setBold(bold)
        f.setPixelSize(size)
        wide = QtGui.QFontMetricsF(f).horizontalAdvance(s)
        if wide > room:                                    # system fonts differ in width
            p.save()
            p.translate(x, 0)
            p.scale(room / wide, 1)
            p.translate(-x, 0)
        p.setFont(f)
        p.setPen(color)
        left = x if align == "left" else x - wide if align == "right" else x - wide / 2
        p.drawText(QRectF(left, y - 14, wide + 4, 28), int(Qt.AlignVCenter | Qt.AlignLeft | Qt.TextDontClip), s)
        if wide > room:
            p.restore()

    def halo(p, x, y, r, color, k):
        g = QtGui.QRadialGradient(x, y, r)
        for i in range(9):
            f = 1 - i / 8
            g.setColorAt(i / 8, qc(color, int(255 * unit(k) * f ** 1.7)))
        p.setPen(Qt.NoPen)
        p.setBrush(g)
        p.drawEllipse(QPointF(x, y), r, r)

    class Panel(QtWidgets.QWidget):
        def __init__(self, app, settings, lights):
            super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool | Qt.NoDropShadowWindowHint)
            self.app, self.set, self.lights = app, settings, lights
            self.setAttribute(Qt.WA_TranslucentBackground)
            self.setAttribute(Qt.WA_MacAlwaysShowToolWindow)
            self.setMouseTracking(True)
            self.setWindowTitle("Garland")
            self.k = 1.0
            self.plug, self.press_, self.drag, self.hot = 0.0 if settings.on else 1.0, 0.0, -1, ""
            self.busy, self.was_active, self.closed_at = False, False, 0.0
            self.resize(W, H)

        # ---- drawing
        def paintEvent(self, _):
            p = QPainter(self)
            p.scale(self.k, self.k)
            self.render_on(p)
            p.end()

        def picture(self, dpr=1.5):
            img = QtGui.QImage(int(W * dpr), int(H * dpr), QtGui.QImage.Format_ARGB32_Premultiplied)
            img.fill(Qt.transparent)
            p = QPainter(img)
            p.scale(dpr, dpr)
            self.render_on(p)
            p.end()
            return img

        def render_on(self, p):
            p.setRenderHint(QPainter.Antialiasing)
            pal = self.lights.palette(self.set.palette)
            self.draw_plug(p)
            self.draw_box(p)
            self.draw_button(p, self.lights.color(0, pal), min(1.0, self.lights.level[0] if self.lights.level else 0))
            for i in range(8):
                r, on, c = mode_rect(i), self.set.mode == i, pal[i % len(pal)]
                lit, y = on and self.set.on, r.center().y()
                if self.hot == f"mode{i}" and not on:
                    rounded(p, r, 7, QColor(255, 255, 255, 16))
                if lit:
                    halo(p, r.x() + 12, y, 10, c, 0.8)
                p.setPen(Qt.NoPen)
                p.setBrush(qc(mix(c, WHITE, 0.45)) if lit else qc(0x7A7E86 if on else 0x3A3D43))
                p.drawEllipse(QPointF(r.x() + 12, y), 3.5, 3.5)
                text(p, tr(i), r.x() + 24, y, 13, qc(0xFFFFFF if on else 0xC0C4CB), on, room=100)
            for i in range(4):
                self.draw_tile(p, i, pal)
            for i in range(8):
                self.draw_swatch(p, i)
            for i in range(6):
                self.draw_slider(p, i, pal)
            auto, r = autostart_enabled(), QRectF(BX + 24, FOOT - 8, 30, 16)
            rounded(p, r, 8, qc(0x2FA85A if auto else 0x050506), QPen(QColor(255, 255, 255, 50), 1))
            p.setPen(Qt.NoPen)
            p.setBrush(qc(0xD5D8DD))
            p.drawEllipse(QRectF(r.right() - 14 if auto else r.x() + 2, r.y() + 2, 12, 12))
            text(p, tr(W_AUTO), r.right() + 9, FOOT, 13, qc(0xFFFFFF if self.hot == "auto" else 0xC0C4CB), room=130)
            text(p, tr(W_EXIT), BX + BW - 24, FOOT, 13, qc(0xFF7A6A if self.hot == "exit" else 0xC0C4CB), align="right", room=130)

        def draw_box(self, p):
            box = QRectF(BX, BY, BW, BH)
            shadow(p, box, 26, 5, 14, 11)
            rounded(p, box, 26, grad(BX, BY, BX + 160, BY + BH, qc(0x34363B), qc(0x0B0C0E)))
            face = box.adjusted(5, 5, -5, -5)
            rounded(p, face, 21, grad(BX, BY, BX + 60, BY + BH, qc(0x222428), qc(0x131416)), QPen(grad(BX, BY, BX + 120, BY + BH, QColor(255, 255, 255, 80), QColor(255, 255, 255, 8)), 1))
            clip = QPainterPath()
            clip.addRoundedRect(face, 21, 21)
            p.save()
            p.setClipPath(clip)
            p.setPen(Qt.NoPen)
            p.setBrush(grad(BX, BY, BX + 125, BY + 105, QColor(255, 255, 255, 26), QColor(255, 255, 255, 0)))
            p.drawPolygon([QPointF(BX, BY), QPointF(BX + 215, BY), QPointF(BX, BY + 250)])
            p.restore()
            for y in (303, 385, 431, 541):
                p.setPen(QPen(QColor(0, 0, 0, 150), 1))
                p.drawLine(QPointF(BX + 20, y), QPointF(BX + BW - 20, y))
                p.setPen(QPen(QColor(255, 255, 255, 20), 1))
                p.drawLine(QPointF(BX + 20, y + 1), QPointF(BX + BW - 20, y + 1))
            r = BTN_R + 9
            p.setPen(Qt.NoPen)
            p.setBrush(grad(0, BTN[1] - r, 0, BTN[1] + r, qc(0x060607), qc(0x3C3F45)))
            p.drawEllipse(QPointF(*BTN), r, r)
            # wall socket, seen from the side the plug goes in
            wall = QRectF(26, 12, 112, 50)
            shadow(p, wall, 11, 4, 10, 10)
            rounded(p, wall, 11, grad(0, 12, 0, 62, qc(0xFFFFFF), qc(0xC4C8CE)))
            rounded(p, QRectF(44, 46, 76, 16), 5, grad(0, 46, 0, 62, qc(0x8F949C), qc(0xE6E8EB)))
            p.setBrush(qc(0x1B1C1F))
            for x in (69, 91):
                p.drawEllipse(QRectF(x - 5, 53, 10, 8))
            rounded(p, QRectF(226, 166, 24, 14), 4, grad(226, 0, 250, 0, qc(0x3A3C41), qc(0x0C0D0F)))

        def draw_plug(self, p):
            x, y = 80, 62 + 30 * self.plug
            cable = QPainterPath(QPointF(x, y + 60))
            cable.cubicTo(x, y + 102 - 20 * self.plug, 100, 160, 136, 142)
            cable.cubicTo(180, 120, 238, 104, 238, 170)
            p.setBrush(Qt.NoBrush)
            for dx, dy, color, width in ((0, 3, QColor(0, 0, 0, 50), 9), (0, 0, qc(0x08090A), 7), (-1, -1, qc(0x34373D), 2.4)):
                p.setPen(QPen(color, width, Qt.SolidLine, Qt.FlatCap, Qt.RoundJoin))
                p.drawPath(cable.translated(dx, dy))
            for px in (x - 11, x + 11):
                rounded(p, QRectF(px - 3, y - 26, 6, 30), 3, grad(px - 3, 0, px + 3, 0, qc(0xF4F5F7), qc(0x7D828B)))
                p.fillRect(QRectF(px - 3.4, y - 9, 6.8, 12), qc(0x17181B))
            body = QPainterPath(QPointF(x - 23, y + 3))
            body.lineTo(x + 23, y + 3)
            body.lineTo(x + 25, y + 6)
            body.cubicTo(x + 25, y + 34, x + 10, y + 40, x + 7, y + 64)
            body.lineTo(x - 7, y + 64)
            body.cubicTo(x - 10, y + 40, x - 25, y + 34, x - 25, y + 6)
            body.closeSubpath()
            p.setBrush(grad(x - 25, y, x + 25, y + 30, qc(0x565A62 if self.hot == "plug" else 0x43464C), qc(0x0D0E10)))
            p.setPen(QPen(QColor(255, 255, 255, 60), 1))
            p.drawPath(body)
            p.setPen(QPen(QColor(0, 0, 0, 170), 1.6))
            for i in range(3):
                p.drawLine(QPointF(x - 8 + i, y + 44 + i * 5), QPointF(x + 8 - i, y + 44 + i * 5))

        def draw_button(self, p, c, level):
            x, y = BTN
            pressed, hover = self.press_ > 0.5, self.hot == "button"
            if level > 0.01:
                halo(p, x, y, BTN_R + 24, c, level * 0.95)
            p.setBrush(qc(0x0C0D0F))
            p.setPen(QPen(qc(mix((48, 51, 57), mix(c, WHITE, 0.25), level)), 4))
            p.drawEllipse(QPointF(x, y), BTN_R + 1, BTN_R + 1)
            r = BTN_R - 3 - 1.5 * self.press_
            p.setPen(Qt.NoPen)
            p.setBrush(grad(x - r / 3, y - r, x + r / 3, y + r, qc(0x1B1C20 if pressed else 0x5D626B if hover else 0x4C5058), qc(0x34373D if pressed else 0x131417)))
            p.drawEllipse(QPointF(x, y), r, r)
            p.setBrush(grad(x - r / 3, y - r, x + r / 3, y + r, qc(0x1A1B1F), qc(0x3B3E45)))
            p.drawEllipse(QPointF(x, y), r - 6, r - 6)
            p.setBrush(Qt.NoBrush)
            p.setPen(QPen(qc(mix((150, 154, 162), mix(c, WHITE, 0.55), level)), 2.6, Qt.SolidLine, Qt.RoundCap))
            p.drawArc(QRectF(x - 8, y - 12, 16, 16), -40 * 16, 260 * 16)
            p.drawLine(QPointF(x - 4, y + 7), QPointF(x + 4, y + 7))
            p.drawLine(QPointF(x - 2.5, y + 12), QPointF(x + 2.5, y + 12))

        def draw_tile(self, p, i, pal):
            """A little screen with the garland on it."""
            r, on = tile_rect(i), self.set.style == i
            rounded(p, r, 8, qc(0x2E3137 if on else 0x26282D if self.hot == f"style{i}" else 0x1A1B1E), QPen(QColor(255, 255, 255, 255 if on else 26), 1.6 if on else 1))
            scr = QRectF(r.x() + 13, r.y() + 6, r.width() - 26, 32)
            rounded(p, scr, 3, qc(0x0A0B0D))
            x, y, w, dots = scr.x(), scr.y() + 2, scr.width(), []
            p.setBrush(Qt.NoBrush)
            p.setPen(QPen(qc(0x70757E), 1))
            if i < 2:
                n, deep = (4, 4) if i == 0 else (3, 17)
                line = []
                for k in range(61):
                    t = k / 60 * n % 1
                    line.append(QPointF(x + w * k / 60, y + deep * 4 * t * (1 - t)))
                p.drawPolyline(line)
                dots = [line[k] + QPointF(0, 2) for k in (range(3, 60, 6) if i == 0 else range(2, 60, 4))]
            elif i == 2:
                p.drawLine(QPointF(x, y), QPointF(x + w, y))
                for k, n in enumerate((5, 3, 4, 2, 5, 3, 4)):
                    px = x + w * (k + 0.5) / 7
                    p.drawLine(QPointF(px, y), QPointF(px, y + n * 5))
                    dots += [QPointF(px, y + q * 5) for q in range(1, n + 1)]
            else:
                p.drawPolyline([QPointF(x + 3, y + 27), QPointF(x + 3, y + 1), QPointF(x + w - 3, y + 1), QPointF(x + w - 3, y + 27)])
                dots = [QPointF(x + 3, y + 2 + k * 6) for k in range(4, -1, -1)] + [QPointF(x + 3 + (w - 6) * k / 8, y + 2) for k in range(1, 8)]
                dots += [QPointF(x + w - 3, y + 2 + k * 6) for k in range(5)]
            p.setPen(Qt.NoPen)
            for k, q in enumerate(dots):
                p.setBrush(qc(mix(pal[k % len(pal)], (0, 0, 0), 0 if on else 0.35)) if self.set.on else qc(0x565A62))
                p.drawEllipse(q, 1.6, 1.6)
            text(p, tr(W_STYLE + i), r.center().x(), r.bottom() - 11, 12, qc(0xFFFFFF if on else 0xC0C4CB), on, "center", TILE_W - 8)

        def draw_swatch(self, p, i):
            r, pal, on = swatch_rect(i), self.lights.palette(i), self.set.palette == i
            p.setBrush(Qt.NoBrush)
            if on or self.hot == f"color{i}":
                p.setPen(QPen(QColor(255, 255, 255, 255 if on else 110), 2 if on else 1.5))
                p.drawEllipse(r.adjusted(-3.5, -3.5, 3.5, 3.5))
            p.setPen(Qt.NoPen)
            for k, c in enumerate(pal):
                p.setBrush(qc(c))
                p.drawPie(r, int((45 - k * 360 / len(pal)) * 16), int(-360 / len(pal) * 16) - 8)
            p.setBrush(grad(r.x() + 7, r.y(), r.x() + 15, r.bottom(), QColor(255, 255, 255, 110), QColor(0, 0, 0, 90)))
            p.drawEllipse(r)
            if i == 7:
                c = r.center()
                p.setPen(QPen(qc(0x101113, 230), 2.2))
                p.drawLine(c - QPointF(4.5, 0), c + QPointF(4.5, 0))
                p.drawLine(c - QPointF(0, 4.5), c + QPointF(0, 4.5))

        def draw_slider(self, p, i, pal):
            sx, y = slider_pos(i)
            text(p, tr(W_SLIDER + i), sx - 74, y, 13, qc(0xC9CDD3), room=68)
            rounded(p, QRectF(sx, y - 4, SL_W, 8), 4, grad(0, y - 4, 0, y + 4, qc(0x020203), qc(0x2C2E33)))
            x = sx + 8 + (SL_W - 16) * self.set.slider(i)
            if x - sx > 10:
                rounded(p, QRectF(sx + 2, y - 2, x - sx, 4), 2, qc(pal[1 if self.set.palette == 0 else 0]) if self.set.on else qc(0x5A5E66))
            rounded(p, QRectF(x - 9, y - 8, 18, 20), 6, QColor(0, 0, 0, 110))
            hot = self.hot == f"slider{i}" or self.drag == i
            rounded(p, QRectF(x - 8, y - 10, 16, 20), 5, grad(0, y - 10, 0, y + 10, qc(0x868B94 if hot else 0x6A6E77), qc(0x292B30)))
            p.setPen(QPen(QColor(255, 255, 255, 170), 1.4))
            p.drawLine(QPointF(x, y - 5), QPointF(x, y + 5))

        # ---- input. Coordinates are in panel units, so tests can call down/move_/up directly.
        def hit(self, x, y):
            q = QPointF(x, y)
            if math.dist((x, y), BTN) < BTN_R + 5:
                return "button"
            if QRectF(26, 12, 112, 145).contains(q):
                return "plug"
            zones = [(f"mode{i}", mode_rect(i)) for i in range(8)] + [(f"style{i}", tile_rect(i)) for i in range(4)]
            zones += [(f"color{i}", swatch_rect(i).adjusted(-5, -6, 5, 6)) for i in range(8)]
            zones += [(f"slider{i}", QRectF(slider_pos(i)[0] - 6, slider_pos(i)[1] - 14, SL_W + 12, 28)) for i in range(6)]
            zones += [("auto", QRectF(BX + 18, FOOT - 14, 170, 28)), ("exit", QRectF(BX + BW - 125, FOOT - 14, 110, 28))]
            return next((name for name, r in zones if r.contains(q)), "")

        def down(self, x, y):
            h, s = self.hit(x, y), self.set
            if h == "button":
                self.press_ = 1.0
                s.mode = (s.mode + 1) % 8
            elif h == "plug":
                self.app.toggle()
            elif h.startswith("mode"):
                s.mode = int(h[4:])
            elif h.startswith("style"):
                s.style = int(h[5:])
                self.app.rebuild = True
            elif h.startswith("color"):
                self.pick_color(int(h[5:]))
            elif h.startswith("slider"):
                self.drag = int(h[6:])
                self.slide(x)
            elif h == "auto":
                set_autostart(not autostart_enabled())
            elif h == "exit":
                self.app.quit()
            if h and self.drag < 0:
                s.save()
            self.app.repaint = True

        def pick_color(self, i):
            if i == 7 and self.isVisible():
                self.busy = True
                c = QtWidgets.QColorDialog.getColor(qc(self.set.custom), self, tr(W_COLOR + 7))
                self.busy = False
                if not c.isValid():
                    return
                self.set.custom = c.rgb() & 0xFFFFFF
            self.set.palette = i

        def slide(self, x):
            self.set.set_slider(self.drag, unit((x - slider_pos(self.drag)[0] - 8) / (SL_W - 16)))
            if self.drag >= 2:
                self.app.rebuild = True
            self.app.repaint = True

        def move_(self, x, y):
            if self.drag >= 0:
                self.slide(x)
                return
            h = self.hit(x, y)
            if h == self.hot:
                return
            self.hot = h
            self.setCursor(Qt.PointingHandCursor if h else Qt.ArrowCursor)
            self.setToolTip(tr(W_PULL if self.set.on else W_PLUG) if h == "plug" else tr(W_NEXT) if h == "button" else tr(W_COLOR + int(h[5:])) if h.startswith("color") else "")

        def up(self):
            if self.drag >= 0:
                self.drag = -1
                self.set.save()
            self.press_ = min(self.press_, 0.99)

        def mousePressEvent(self, e):
            if e.button() == Qt.LeftButton:
                self.down(e.position().x() / self.k, e.position().y() / self.k)

        def mouseMoveEvent(self, e):
            self.move_(e.position().x() / self.k, e.position().y() / self.k)

        def mouseReleaseEvent(self, _):
            self.up()

        def leaveEvent(self, _):
            self.hot = ""

        def keyPressEvent(self, e):
            if e.key() == Qt.Key_Escape:
                self.hide_()

        def closeEvent(self, e):
            e.ignore()
            self.hide_()

        def changeEvent(self, e):
            if e.type() == QtCore.QEvent.ActivationChange:
                if self.isActiveWindow():
                    self.was_active = True
                elif self.was_active and not self.busy:
                    self.hide_()

        def open_(self, at):
            if self.isVisible():
                self.hide_()
                return
            if time.monotonic() - self.closed_at < 0.25:          # the same click that closed it
                return
            screen = QtGui.QGuiApplication.screenAt(at) or QtGui.QGuiApplication.primaryScreen()
            a = screen.availableGeometry()
            self.k = min(1.0, a.height() / H, a.width() / W)
            self.resize(int(W * self.k), int(H * self.k))
            right = a.right() - self.width() - (0 if MAC else 36)      # on X11 the lights of the frame are always on top
            x = max(a.left(), min(right, at.x() - self.width() // 2))
            y = max(a.top(), min(a.bottom() - self.height(), at.y() if at.y() < a.center().y() else at.y() - self.height()))
            self.move(x, y)
            self.was_active = False
            self.show()
            if MAC:
                mac_activate()
            self.raise_()
            self.activateWindow()

        def hide_(self):
            if self.isVisible():
                self.drag, self.hot, self.closed_at = -1, "", time.monotonic()
                self.hide()

        def animate(self, dt):
            to = 0.0 if self.set.on else 1.0
            self.plug += (to - self.plug) * (1 - math.exp(-dt / 0.07))
            if abs(to - self.plug) < 0.004:
                self.plug = to
            if self.press_ < 1:
                self.press_ = max(0.0, self.press_ - dt * 7)
            if self.isVisible():
                self.update()

    return Panel


# ---------------------------------------------------------------- autostart
def autostart_file():
    if os.environ.get("GARLAND_HOME"):
        return DATA / ("garland.plist" if MAC else "garland.desktop")       # tests must not touch the real one
    if MAC:
        return Path.home() / "Library/LaunchAgents/garland.lights.plist"
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "autostart/garland.desktop"


_auto = None


def autostart_enabled():
    global _auto
    if _auto is None:
        _auto = autostart_file().exists()
    return _auto


def set_autostart(on):
    global _auto
    _auto = None
    f, me = autostart_file(), str(HERE / "garland")
    try:
        if not on:
            f.unlink(missing_ok=True)
            return
        f.parent.mkdir(parents=True, exist_ok=True)
        if MAC:
            import plistlib
            f.write_bytes(plistlib.dumps({"Label": "garland.lights", "ProgramArguments": ["/bin/sh", me], "RunAtLoad": True, "AbandonProcessGroup": True}))
        else:
            quoted = '"' + re.sub(r'(["`$\\])', r"\\\1", me).replace("%", "%%") + '"'
            f.write_text(f"[Desktop Entry]\nType=Application\nName=Garland\nExec=/bin/sh {quoted}\nX-GNOME-Autostart-Delay=3\n", encoding="utf-8")
    except OSError as e:
        log(f"autostart: {e}")


# ------------------------------------------------------- the desktop around us
class X11:
    """Just enough Xlib: is there a compositor, and does a full-screen window cover a monitor?"""

    def __init__(self):
        self.x = ctypes.CDLL(ctypes.util.find_library("X11") or "libX11.so.6")
        L, P, I = ctypes.c_ulong, ctypes.c_void_p, ctypes.c_int
        self.x.XOpenDisplay.restype = P
        self.x.XOpenDisplay.argtypes = [ctypes.c_char_p]
        for name, res, args in (
                ("XInternAtom", L, [P, ctypes.c_char_p, I]), ("XDefaultRootWindow", L, [P]), ("XGetSelectionOwner", L, [P, L]), ("XFree", I, [P]),
                ("XGetWindowProperty", I, [P, L, L, ctypes.c_long, ctypes.c_long, I, L] + [P] * 5), ("XGetGeometry", I, [P, L] + [P] * 7),
                ("XTranslateCoordinates", I, [P, L, L, I, I] + [P] * 3)):
            f = getattr(self.x, name)
            f.restype, f.argtypes = res, args
        self.quiet = ctypes.CFUNCTYPE(I, P, P)(lambda d, e: 0)          # a window may vanish while we look at it
        self.x.XSetErrorHandler(self.quiet)
        self.d = self.x.XOpenDisplay(None)
        if not self.d:
            raise OSError("no X display")
        self.root = self.x.XDefaultRootWindow(self.d)

    def atom(self, name):
        return self.x.XInternAtom(self.d, name.encode(), 0)

    def composited(self):
        return bool(self.x.XGetSelectionOwner(self.d, self.atom("_NET_WM_CM_S0")))

    def prop(self, w, name):
        kind, fmt, n, rest, data = ctypes.c_ulong(), ctypes.c_int(), ctypes.c_ulong(), ctypes.c_ulong(), ctypes.c_void_p()
        if self.x.XGetWindowProperty(self.d, w, self.atom(name), 0, 4096, 0, 0, *map(ctypes.byref, (kind, fmt, n, rest, data))) or not data:
            return []
        out = list(ctypes.cast(data, ctypes.POINTER(ctypes.c_ulong))[:n.value]) if fmt.value == 32 else []
        self.x.XFree(data)
        return out

    def covered(self, x, y, w, h):
        cx, cy = x + w // 2, y + h // 2
        full, hidden, here = self.atom("_NET_WM_STATE_FULLSCREEN"), self.atom("_NET_WM_STATE_HIDDEN"), self.prop(self.root, "_NET_CURRENT_DESKTOP")
        for win in reversed(self.prop(self.root, "_NET_CLIENT_LIST_STACKING")):
            state, desk = self.prop(win, "_NET_WM_STATE"), self.prop(win, "_NET_WM_DESKTOP")
            if hidden in state or (desk and here and desk[0] != here[0] and desk[0] != 0xFFFFFFFF):
                continue
            r, gx, gy, gw, gh, b, depth = ctypes.c_ulong(), ctypes.c_int(), ctypes.c_int(), ctypes.c_uint(), ctypes.c_uint(), ctypes.c_uint(), ctypes.c_uint()
            if not self.x.XGetGeometry(self.d, win, *map(ctypes.byref, (r, gx, gy, gw, gh, b, depth))):
                continue
            ax, ay, child = ctypes.c_int(), ctypes.c_int(), ctypes.c_ulong()
            self.x.XTranslateCoordinates(self.d, win, self.root, 0, 0, *map(ctypes.byref, (ax, ay, child)))
            if ax.value <= cx < ax.value + gw.value and ay.value <= cy < ay.value + gh.value:
                return full in state
        return False


def objc(receiver, selector, *args, res=ctypes.c_void_p, types=()):
    lib = ctypes.CDLL(ctypes.util.find_library("objc"))
    lib.sel_registerName.restype, lib.sel_registerName.argtypes = ctypes.c_void_p, [ctypes.c_char_p]
    lib.objc_getClass.restype, lib.objc_getClass.argtypes = ctypes.c_void_p, [ctypes.c_char_p]
    if isinstance(receiver, str):
        receiver = lib.objc_getClass(receiver.encode())
    send = ctypes.CFUNCTYPE(res, ctypes.c_void_p, ctypes.c_void_p, *types)(ctypes.cast(lib.objc_msgSend, ctypes.c_void_p).value)
    return send(receiver, lib.sel_registerName(selector.encode()), *args)


def mac_window(widget):
    """On every desktop, never on a full-screen one, above windows but below the Dock."""
    win = objc(int(widget.winId()), "window")
    if win:
        objc(win, "setCollectionBehavior:", 1 << 0 | 1 << 4 | 1 << 6 | 1 << 9, res=None, types=[ctypes.c_ulong])
        objc(win, "setLevel:", 19, res=None, types=[ctypes.c_long])
        objc(win, "setHidesOnDeactivate:", False, res=None, types=[ctypes.c_bool])
        objc(win, "setIgnoresMouseEvents:", True, res=None, types=[ctypes.c_bool])


def mac_app():
    return objc("NSApplication", "sharedApplication")


def mac_activate():
    objc(mac_app(), "activateIgnoringOtherApps:", True, res=None, types=[ctypes.c_bool])


# ------------------------------------------------------------- application
class Garland:
    def __init__(self, test_seconds=0):
        self.repaint, self.rebuild, self.quitting, self.quit_in = True, False, False, 0.6
        self.set = Settings(SETTINGS)
        self.lights = Lights(self.set)
        self.strips, self.layout, self.total = [], "", 0
        self.test_seconds, self.frames, self.work = test_seconds, 0, 0.0
        self.x11 = None

    def build(self):
        screens = sorted(QtGui.QGuiApplication.screens(), key=lambda s: (s.geometry().x(), s.geometry().y()))
        strips, total = [], 0
        for n, s in enumerate(screens):
            g, a = s.geometry(), s.availableGeometry()
            top = max(g.top(), a.top())
            bottom = a.bottom() if a.bottom() > top else g.bottom()
            strip = make_strip(self.set, self.lights, (g.x(), top, g.width(), bottom + 1 - top), s.devicePixelRatio(), total, n)
            strip.native = (g.x(), g.y(), round(g.width() * s.devicePixelRatio()), round(g.height() * s.devicePixelRatio()))
            strip.covered = self.is_covered(strip)
            total += len(strip.spots)
            strips.append(strip)
        self.total = total
        self.lights.step(0.0001, total)
        for s in strips:
            s.show()
        for s in self.strips:
            s.close()
        self.strips = strips

    def is_covered(self, strip):
        return bool(self.x11 and self.x11.covered(*strip.native))

    @staticmethod
    def describe():
        return "; ".join(f"{s.name()} {s.geometry().getRect()} free {s.availableGeometry().getRect()} x{s.devicePixelRatio():g}" for s in QtGui.QGuiApplication.screens())

    def toggle(self):
        self.set.on = not self.set.on
        self.set_icon()
        self.repaint = True

    def quit(self):
        if not self.quitting:
            self.quitting = True
            self.panel.hide_()
            self.set.save()
            self.set.on = False
            self.tray.hide()

    def set_icon(self):
        pm = QtGui.QPixmap(64, 64)
        pm.fill(Qt.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.Antialiasing)
        p.scale(4, 4)
        p.setPen(Qt.NoPen)
        glass = QPainterPath(QPointF(5, 5))
        glass.cubicTo(0.5, 9, 5, 14, 8, 16)
        glass.cubicTo(11, 14, 15.5, 9, 11, 5)
        p.fillPath(glass, QColor(255, 176, 32) if self.set.on else QColor(130, 134, 142))
        p.fillRect(QRectF(5, 0.5, 6, 4.5), QColor(60, 64, 72))
        p.setBrush(QColor(255, 255, 255, 190))
        p.drawEllipse(QRectF(5.2, 6.5, 2.2, 4))
        p.end()
        self.tray.setIcon(QtGui.QIcon(pm))
        self.tray.setToolTip(tr(W_NAME))

    def open_panel(self, at=None):
        if at is None:
            g = QtGui.QGuiApplication.primaryScreen().availableGeometry()
            at = QtCore.QPoint(g.right(), g.top() if MAC else g.bottom())
        self.panel.open_(at)

    def command(self, name):
        if name == "stop":
            self.quit()
        elif name == "panel" and not self.panel.isVisible():
            self.open_panel()
        elif name == "reload":
            self.set.read()
            use_language(self.set.lang)
            self.set_icon()
            self.rebuild = self.repaint = True

    def listen(self):
        SOCKET.unlink(missing_ok=True)
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(str(SOCKET))
        os.chmod(SOCKET, 0o600)
        self.server.listen(4)
        self.server.setblocking(False)

    def poll(self):
        try:
            c, _ = self.server.accept()
        except BlockingIOError:
            return
        with c:
            c.settimeout(0.3)
            try:
                name = c.recv(64).decode("ascii", "replace").strip()
                c.sendall(b"ok\n")
            except OSError:
                return
        self.command(name)

    def tick(self):
        now = time.monotonic() - self.start
        dt, self.last = min(now - self.last, 0.1), now
        self.poll()
        if now - self.last_check > 0.5:
            self.last_check = now
            d = self.describe()
            if d and d != self.layout:
                self.layout, self.rebuild = d, False
                log("monitors: " + d)
                self.build()
            for s in self.strips:
                s.covered = self.is_covered(s)
                s.show()
            if now - self.last_raise > 3 and not self.panel.isVisible():
                self.last_raise = now
                for s in self.strips:
                    s.raise_()
        if self.rebuild and now - self.last_build > 0.15:
            self.rebuild, self.last_build = False, now
            self.build()
        if self.lights.step(dt, self.total) or self.repaint:
            self.repaint = False
            for s in self.strips:
                if not s.covered:
                    s.update()
        self.panel.animate(dt)
        self.frames += 1
        if self.test_seconds and now > self.test_seconds:
            self.quit()
        if self.quitting:
            self.quit_in -= dt
            if self.quit_in < 0:
                self.qt.quit()

    def safe_tick(self):
        try:
            self.tick()
        except Exception:
            import traceback
            log("FAILED: " + traceback.format_exc())
            self.failed = True
            self.qt.exit(1)

    def run(self):
        self.qt = QtWidgets.QApplication(["garland"])
        self.qt.setQuitOnLastWindowClosed(False)
        self.qt.setApplicationDisplayName("Garland")
        if MAC:
            objc(mac_app(), "setActivationPolicy:", 1, res=ctypes.c_bool, types=[ctypes.c_long])      # no icon in the Dock
        elif self.qt.platformName() == "xcb":
            self.x11 = X11()
            if not self.x11.composited() and not os.environ.get("WAYLAND_DISPLAY"):      # Wayland always has one
                log("FAILED: this desktop has no compositor, so windows cannot be transparent. Turn compositing on in the settings, or start picom.")
                return 1
        elif self.qt.platformName() == "wayland":
            log("note: running on plain Wayland, the garland may not stay where it belongs; XWayland works better")
        use_language(self.set.lang)
        self.tray = QtWidgets.QSystemTrayIcon()
        self.panel = Panel(self, self.set, self.lights)
        self.set_icon()
        if not MAC:
            menu = self.menu = QtWidgets.QMenu()
            menu.addAction(tr(W_BOX), lambda: self.command("panel"))
            menu.addAction(tr(W_EXIT), self.quit)
            self.tray.setContextMenu(menu)
        self.tray.activated.connect(lambda why: why != QtWidgets.QSystemTrayIcon.Context and self.open_panel(QtGui.QCursor.pos()))
        self.tray.show()
        self.start, self.last, self.last_check, self.last_raise, self.last_build, self.failed = time.monotonic(), 0.0, -1.0, 0.0, 0.0, False
        cpu = time.process_time()
        self.listen()
        self.tick()                   # answers the launcher: from here on `garland status` says "up"
        timer = QtCore.QTimer()
        timer.setTimerType(Qt.PreciseTimer)
        timer.timeout.connect(self.safe_tick)
        timer.start(33)
        self.qt.exec()
        sec = time.monotonic() - self.start
        SOCKET.unlink(missing_ok=True)
        log(f"bye: {sec:.0f} s, {self.frames / sec:.1f} fps, cpu {100 * (time.process_time() - cpu) / sec:.1f}% of one core, "
            f"{self.total} bulbs, tray {QtWidgets.QSystemTrayIcon.isSystemTrayAvailable()}")
        for s in self.strips:
            s.close()
        return 1 if self.failed else 0


# ---- diagnostics: pictures and checks without touching the desktop
def pictures(folder):
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    qt = QtWidgets.QApplication(["garland"])
    bad = []

    def check(what, ok):
        print(("ok    " if ok else "WRONG ") + what)
        if not ok:
            bad.append(what)

    for style, name in enumerate(STYLES):
        for tag, params, size in (("", None, 0.4), ("_min", [0.0] * 3, 0.0), ("_max", [1.0] * 3, 1.0)):
            s = Settings()
            s.style, s.mode, s.common[2] = style, 7, size
            if params:
                s.shape[style] = params
            lights = Lights(s)
            t = time.perf_counter()
            strip = make_strip(s, lights, (0, 0, 1920, 1080), 1.0)
            built = time.perf_counter() - t
            for _ in range(40):
                lights.step(0.033, len(strip.spots))
            strip.picture()
            t = time.perf_counter()
            img = strip.picture()
            print(f"{name}{tag}: {len(strip.spots)} bulbs, built in {built * 1000:.0f} ms, {(time.perf_counter() - t) * 1000:.1f} ms a frame")
            img.save(str(folder / f"{name}{tag}.png"))
            r = (MID - 4) * strip.u
            check(f"{name}{tag}: bulbs stay on the screen", all(-r < q[0] < 1920 + r and 0 <= q[1] and q[4] < 1080 for q in strip.spots))

    class Stub:
        rebuild = repaint = False

        def toggle(self):
            s.on = not s.on

        def quit(self):
            pass
    for lang in (1, 2, 3):
        use_language(lang)
        s, app = Settings(), Stub()
        s.mode = s.style = 2
        lights = Lights(s)
        for _ in range(40):
            lights.step(0.033, 8)
        p = Panel(app, s, lights)
        p.picture().save(str(folder / f"panel_{LANGS[lang]}.png"))
        if lang > 1:
            continue

        def click(x, y, to=None):
            p.down(x, y)
            if to is not None:
                p.move_(to, y)
            p.up()
        click(90, 242)
        check("button -> next mode", s.mode == 3)
        click(300, 204)
        check("list -> mode 5", s.mode == 4)
        click(170, 340)
        check("tile -> swags, rebuild asked", s.style == 1 and app.rebuild)
        app.rebuild = False
        click(152, 408)
        check("swatch 3", s.palette == 2)
        click(114, 454)
        check("speed to min, no rebuild", s.common[0] == 0 and not app.rebuild)
        click(150, 486, 400)
        check("brightness drag to max", s.common[1] == 1)
        click(400, 486)
        check("length of swags to max, others untouched", s.shape[1][1] == 1 and s.shape[2][1] == 0.35 and app.rebuild)
        click(80, 90)
        check("plug pulled", not s.on)
        for _ in range(60):
            lights.step(0.033, 8)
            p.animate(0.033)
        check("lights went out", lights.level[0] == 0)
        p.picture().save(str(folder / "panel_off.png"))
    del qt
    return 1 if bad else 0


# ------------------------------------------------------------ command line
def ask(command):
    """Send a word to the running garland; False when there is none."""
    try:
        with socket.socket(socket.AF_UNIX) as c:
            c.settimeout(3)
            c.connect(str(SOCKET))
            c.sendall(command.encode() + b"\n")
            return c.recv(16).startswith(b"ok")
    except OSError:
        return False


def take_lock():
    """The lock is held for as long as a garland is up; None when somebody else holds it."""
    lock = open(LOCK, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return lock
    except OSError:
        lock.close()
        return None


def free():
    lock = take_lock()
    if lock:
        lock.close()
    return bool(lock)


def percent(text):
    n = int(text)
    if not 0 <= n <= 100:
        raise argparse.ArgumentTypeError("a number from 0 to 100")
    return n / 100


def color(text):
    if text.lower() in COLORS:
        return COLORS.index(text.lower()), None
    if re.fullmatch(r"#?[0-9a-fA-F]{6}", text):
        return 7, int(text.lstrip("#"), 16)
    raise argparse.ArgumentTypeError(f"one of {', '.join(COLORS)}, or #RRGGBB")


def main():
    ap = argparse.ArgumentParser(
        prog="garland", description="Christmas lights along the edges of every monitor.", formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="commands:\n  start    hang it up (if it is already up: open the control box)\n  stop     take it down\n  panel    open the control box\n"
               "  status   is it up?\n\nOptions work together with start or on their own while it is up.\n"
               "Example:  garland --style icicles --colors warm --mode twinkle --length 60")
    ap.add_argument("command", nargs="?", default="start", choices=("start", "stop", "panel", "status", "help"))
    ap.add_argument("--style", type=str.lower, choices=STYLES)
    ap.add_argument("--mode", type=str.lower, choices=MODES)
    ap.add_argument("--colors", type=color, metavar="{" + ",".join(COLORS) + ",#RRGGBB}")
    for name in Settings.COMMON:
        ap.add_argument("--" + name, type=percent, metavar="0..100")
    for name in Settings.SHAPE:
        ap.add_argument("--" + name, type=percent, metavar="0..100", help="remembered for each style")
    ap.add_argument("--lang", type=str.lower, choices=LANGS)
    ap.add_argument("--run", action="store_true", help=argparse.SUPPRESS)                       # the process that owns the windows
    ap.add_argument("--shot", metavar="FOLDER", help=argparse.SUPPRESS)                         # diagnostics
    ap.add_argument("--test-seconds", type=float, default=0, help=argparse.SUPPRESS)            # diagnostics
    a = ap.parse_args()
    if a.command == "help":
        ap.print_help()
        return 0
    DATA.mkdir(parents=True, exist_ok=True, mode=0o700)
    if a.shot:
        load_qt()
        make_window_classes()
        return pictures(a.shot)
    if a.run:
        lock = take_lock()
        if not lock:
            return 0
        if LOG.exists() and LOG.stat().st_size > 200000:
            LOG.unlink()
        log(f"start on {sys.platform}, python {sys.version.split()[0]}")
        try:
            load_qt()
            make_window_classes()
            return Garland(a.test_seconds).run()
        except Exception:
            import traceback
            log("FAILED: " + traceback.format_exc())
            return 1

    up = ask("ping")
    if a.command == "status":
        print("The garland is up." if up else "The garland is down.")
        return 0
    if a.command == "stop":
        if not up or not ask("stop"):
            print("The garland is not up.")
            return 0
        for _ in range(50):                                            # the lights fade out first
            if free():
                print("The garland is taken down.")
                return 0
            time.sleep(0.1)
        print(f"The garland does not answer. Log: {LOG}", file=sys.stderr)
        return 1

    s, changed = Settings(SETTINGS), False
    for name, words in (("style", STYLES), ("mode", MODES), ("lang", LANGS)):
        if getattr(a, name):
            setattr(s, name, words.index(getattr(a, name)))
            changed = True
    if a.colors:
        s.palette, custom = a.colors
        s.custom = s.custom if custom is None else custom
        changed = True
    for i, name in enumerate(Settings.COMMON + Settings.SHAPE):
        if getattr(a, name) is not None:
            s.set_slider(i, getattr(a, name))
            changed = True
    if changed:
        s.save()
    if up:
        if changed:
            ask("reload")
            print("Done.")
        if not changed or a.command == "panel":
            ask("panel")
            print("The garland is up, opening the control box.")
        return 0

    size = LOG.stat().st_size if LOG.exists() else 0
    with open(LOG, "ab") as out:
        p = subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "--run", "--test-seconds", str(a.test_seconds)],
                             stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
    for _ in range(300):
        if ask("ping"):
            print("The garland is up. Settings: click the bulb icon in the " + ("menu bar" if MAC else "tray") + ", or run garland again.")
            if a.command == "panel":
                ask("panel")
            return 0
        if p.poll() is not None and (p.returncode or free()):       # started twice: wait for the first one
            break
        time.sleep(0.1)
    print("The garland did not start.", file=sys.stderr)
    if LOG.exists():
        with open(LOG, "rb") as f:
            f.seek(size if LOG.stat().st_size > size else 0)
            print(f.read().decode("utf-8", "replace")[-1500:], file=sys.stderr)
    print(f"Log: {LOG}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
