"""Cook the flagship's original rain lane into KX's wet surface vertex stream."""

import argparse
import hashlib
import json
import math
import os
import random
import struct
from pathlib import Path

from PIL import ImageFont

TAU = math.tau
sin, cos = math.sin, math.cos
BLACK = (0.014, 0.016, 0.018)
IRON = (0.092, 0.105, 0.118)
ZINC = (0.38, 0.395, 0.39)
CEDAR = (0.265, 0.095, 0.039)
MAROON = (0.245, 0.014, 0.012)
CREAM = (0.67, 0.57, 0.41)
TEAL = (0.018, 0.139, 0.154)
GREEN = (0.081, 0.229, 0.071)
GLASS = (0.051, 0.114, 0.142)
WARM = (4.8, 1.65, 0.42)
PAPER = (3.4, 2.45, 1.46)
COLD = (1.42, 3.05, 3.46)
VERTEX = struct.Struct("<12f")


def mul(v, s):
    return tuple(a * s for a in v)


def add(a, b):
    return tuple(x + y for x, y in zip(a, b))


def normal(v):
    return mul(v, 1 / math.hypot(*v))


def cross(a, b):
    x, y, z = a
    u, v, w = b
    return y * w - z * v, z * u - x * w, x * v - y * u


class Lane:
    def __init__(self, font):
        self.vertices = bytearray()
        self.lights = bytearray()
        self.atlas = bytearray(1024 * 1024)
        self.font = ImageFont.truetype(str(font), 104)
        self.glyphs = {}
        self.rand = random.Random(38947).uniform

    def light(self, p, color, radius, soft=0.26):
        self.lights.extend(struct.pack("<8f", *p, radius, *color, soft))

    def quad(self, corners, n, c, mat=0, uv=None, normals=None):
        uv = uv or ((0, 0), (1, 0), (1, 1), (0, 1))
        verts = [
            VERTEX.pack(*p, *(normals[j] if normals else n), *c, mat, *uv[j])
            for j, p in enumerate(corners)
        ]
        for idx in (0, 1, 2, 0, 2, 3):
            self.vertices.extend(verts[idx])

    def box(self, x, y, z, w, h, d, c, mat=0):
        a, b = x - w * 0.5, x + w * 0.5
        u, v = y - h * 0.5, y + h * 0.5
        f, g = z - d * 0.5, z + d * 0.5
        q = self.quad
        q(((a, v, f), (b, v, f), (b, u, f), (a, u, f)), (0, 0, -1), c, mat)
        q(((b, v, g), (a, v, g), (a, u, g), (b, u, g)), (0, 0, 1), c, mat)
        q(((a, v, g), (a, v, f), (a, u, f), (a, u, g)), (-1, 0, 0), c, mat)
        q(((b, v, f), (b, v, g), (b, u, g), (b, u, f)), (1, 0, 0), c, mat)
        q(((a, v, g), (b, v, g), (b, v, f), (a, v, f)), (0, 1, 0), c, mat)
        q(((a, u, f), (b, u, f), (b, u, g), (a, u, g)), (0, -1, 0), c, mat)

    def pipe(self, p, q, radius, c=IRON, mat=3, sides=8, end=None):
        axis = normal(add(q, mul(p, -1)))
        a = normal(cross(axis, (1, 0, 0) if abs(axis[0]) < 0.9 else (0, 0, 1)))
        b = cross(axis, a)
        for k in range(sides + 1):
            t = k * TAU / sides
            n = add(mul(a, cos(t)), mul(b, sin(t)))
            low, high = add(p, mul(n, radius)), add(q, mul(n, radius if end is None else end))
            if k:
                self.quad((pl, ph, high, low), n, c, mat, normals=(pn, pn, n, n))
            pl, ph, pn = low, high, n

    def glyph(self, ch):
        if ch not in self.glyphs:
            idx = len(self.glyphs)
            if idx >= 64:
                raise ValueError("glyph atlas full")
            x, y = idx % 8 * 128, idx // 8 * 128
            mask = self.font.getmask(ch, mode="L")
            pixels = bytes(mask)
            w, h = mask.size
            for j in range(h):
                dest = (y + (128 - h) // 2 + j) * 1024 + x + (128 - w) // 2
                self.atlas[dest : dest + w] = pixels[j * w : (j + 1) * w]
            self.glyphs[ch] = tuple(
                ((x + u) / 1024, (y + v) / 1024)
                for u, v in ((1, 1), (127, 1), (127, 127), (1, 127))
            )
        return self.glyphs[ch]

    def print_face(self, x, y, z, text, size, c, side=0, vertical=True, material=5):
        # side=-1 is the left facade (+X facing). Text reads towards +Z.
        for i, ch in enumerate(text):
            s = (i - (len(text) - 1) * 0.5) * size
            points = []
            for u, v in ((-1, 1), (1, 1), (1, -1), (-1, -1)):
                dx = u * size * 0.5 + (0 if vertical else s)
                dy = v * size * 0.5 - (s if vertical else 0)
                points.append((x + (0 if side else dx), y + dy, z - side * dx))
            self.quad(points, (-side, 0, 0 if side else -1), c, material, self.glyph(ch))

    def blade(self, side, z, y, text, c, sz=0.35):
        h, w = len(text) * sz + 0.22, sz + 0.135
        x = side * (1.217 if z < 8 else 1.31)
        for a in (-1, 1):
            self.box(
                (2.62 * side + x) / 2, y + a * h * 0.36, z, 2.62 - abs(x), 0.035, 0.075, IRON, 3
            )
        self.box(x, y, z, w + 0.055, h + 0.055, 0.18, BLACK, 3)
        self.box(x, y, z, w, h, 0.195, c, 4)
        self.print_face(x, y, z - 0.099, text, sz, c)
        for s in (-1, 1):
            self.box(x + (w / 2 + 0.009) * s, y, z - 0.096, 0.019, h + 0.04, 0.022, IRON, 3)

    def lamp(self, x, y, z, r, c, kanji=""):
        # Curved paper shade with top and bottom collars.
        for j in range(10):
            t = (j / 10 - 0.5) * 2.46
            for k in range(24):
                points, ns, uvs = [], [], []
                ink = kanji and 9 <= k < 15 and 2 <= j < 8
                atlas = self.glyph(kanji) if ink else ()
                for a, b in ((k, j), (k + 1, j), (k + 1, j + 1), (k, j + 1)):
                    az = (a - 12) * TAU / 24
                    el = (b / 10 - 0.5) * 2.46
                    n = (sin(az) * cos(el), sin(el), -cos(az) * cos(el))
                    points.append(add((x, y, z), (r * n[0], r * 1.45 * n[1], r * n[2])))
                    ns.append(n)
                    if ink:
                        uvs.append((atlas[0][0] + (a - 9) * 0.0205, atlas[0][1] + (8 - b) * 0.0205))
                self.quad(
                    points,
                    None,
                    mul(c, 0.15 + 0.85 * cos(t + 0.123) ** 2),
                    12 if ink else 11,
                    uvs,
                    ns,
                )
        for s in (-1, 1):
            self.box(x, y + s * r * 1.39, z, 0.91 * r, 0.052, 0.91 * r, BLACK, 3)
        self.pipe((x, y + r * 1.4, z), (x, y + r * 2.15, z), 0.01, BLACK)

    def plant(self, x, z, h, r):
        b = self.box
        pot = (0.23, 0.092, 0.057) if self.rand(0, 1) > 0.55 else (0.16, 0.19, 0.16)
        self.pipe((x, 0.01, z), (x, r * 1.62, z), r * 0.68, pot, 0, 12, r)
        self.pipe((x, r * 1.42, z), (x, r * 1.64, z), r * 1.09, pot, 0, 12)
        b(x, r * 1.5, z, r * 1.35, 0.03, r * 1.35, BLACK)
        for j in range(11):
            a = self.rand(0, TAU)
            center = (x, r * 1.51, z)
            direction = (cos(a), 0, sin(a))
            tip = add(
                add(center, mul(direction, self.rand(0.4, 1.9) * r)),
                (0, self.rand(0.24, 0.98) * h, 0),
            )
            self.pipe(center, tip, 0.005, mul(GREEN, 0.43), 8, 4)
            for k in range(7):
                t = self.rand(0.35, 1.0)
                root = add(mul(center, 1 - t), mul(tip, t))
                angle = a + self.rand(-1.7, 1.7)
                side = mul((-sin(angle), 0, cos(angle)), r * self.rand(0.12, 0.25))
                end = add(
                    root,
                    mul((cos(angle), self.rand(-0.7, 0.7), sin(angle)), r * self.rand(0.55, 1.45)),
                )
                mid = add(mul(add(root, end), 0.5), (0, 0.045, 0))
                self.quad(
                    (root, add(mid, side), end, add(mid, mul(side, -1))),
                    normal((self.rand(-1, 1), 0.64, self.rand(-1, 1))),
                    mul(GREEN, self.rand(0.17, 1.48)),
                    8,
                )

    def shop(self, side, z, length, index):
        b = self.box
        s = side
        x = 2.57 * s
        lo = z - length / 2
        warm = (index + int(s == 1)) % 3 != 1
        color = WARM if warm else COLD
        frame = mul(CEDAR, 0.46) if warm else IRON
        b(x, 1.56, z, 0.26, 3.12, length, mul(CREAM, 0.63), 7)
        b(2.31 * s, 0.14, z, 0.43, 0.28, length, IRON)
        b(2.41 * s, 1.27, z, 0.115, 2.1, length - 0.23, frame, 2)
        n = round(length / 0.91)
        bay = (length - 0.4) / n
        for i in range(n):
            pos = lo + 0.2 + (i + 0.5) * bay
            # Recessed backlit glazing behind cedar louvers.
            b(2.34 * s, 0.59, pos, 0.055, 0.72, bay - 0.035, frame, 2)
            lit = mul(color, self.rand(0.065, 0.427))
            b(2.34 * s, 1.46, pos, 0.052, 1.1, bay - 0.053, lit, 14)
            b(2.30 * s, 1.15, pos - bay / 2, 0.095, 1.96, 0.077, frame, 2)
            slats = 6 if warm else (4 if i % 2 else 2)
            for j in range(1, slats):
                b(s * 2.296, 1.12, pos + (j / slats - 0.5) * bay, 0.06, 1.75, 0.024, frame, 2)
            if not warm and i % 2:
                for j in range(7):
                    b(s * 2.268, 1.57 + j * 0.053, pos, 0.065, 0.028, bay - 0.05, frame, 2)
            for y in (0.39, 0.94, 1.46, 1.9, 2.04):
                b(s * 2.297, y, pos, 0.062, 0.032, bay, frame, 2)
            if i % 2 == 0:
                b(2.273 * s, 0.97, pos, 0.036, 0.16, 0.026, ZINC, 3)
        for p in (lo + 0.085, lo + length - 0.085):
            b(2.31 * s, 1.4, p, 0.24, 2.65, 0.18, frame, 2)
        b(s * 2.21, 2.52, z, 0.57, 0.53, length - 0.04, frame, 2)
        for j in range(5):
            b(1.916 * s, 2.31 + j * 0.108, z, 0.032, 0.016, length - 0.04, BLACK)
        b(s * 2.12, 2.845, z, 1.15, 0.095, length + 0.06, IRON, 3)
        b(s * 1.55, 2.83, z, 0.07, 0.155, length + 0.08, BLACK, 3)
        b(s * 1.64, 2.79, z, 0.05, 0.024, length - 0.22, mul(color, 0.86), 4)
        for i in range(int(length / 0.15)):
            b(s * 2.04, 2.92, lo + 0.09 + i * 0.15, 1.12, 0.08, 0.105, IRON, 3)
        if warm:
            for i in range(n):
                b(
                    2.12 * s,
                    2.084,
                    lo + 0.2 + bay * (i + 0.5),
                    0.041,
                    0.41,
                    bay - 0.024,
                    MAROON if index else (0.018, 0.034, 0.057),
                )
            for i, ch in enumerate("夜食処"):
                self.print_face(
                    s * 2.095, 2.086, z + (i - 1) * bay, ch, 0.29, mul(PAPER, 0.195), s, False, 13
                )
            for j in range(3):
                p = lo + length - 0.42 - j * 0.56
                self.lamp(1.816 * s, 2.204, p, 0.210, (5.6, 0.47, 0.12), "酒")
            self.light((s * 1.7, 2.1, lo + length - 0.96), (4.1, 0.69, 0.19), 4.6)
        self.light((s * 1.86, 1.68, z), mul(color, 1.87), 5.4, 0.51)

    def vending(self, z):
        b = self.box
        x = 1.997
        b(x, 0.936, z, 0.97, 1.815, 0.62, (0.095, 0.148, 0.176), 3)
        b(x, 1.342, z - 0.322, 0.873, 0.774, 0.042, mul(COLD, 0.57), 4)
        b(x, 0.715, z - 0.324, 0.86, 0.27, 0.046, (0.25, 0.26, 0.27), 3)
        b(x, 0.324, z - 0.33, 0.61, 0.189, 0.04, BLACK)
        b(x, 0.312, z - 0.352, 0.553, 0.116, 0.01, IRON, 3)
        b(x + 0.22, 0.736, z - 0.357, 0.256, 0.193, 0.041, BLACK, 3)
        b(x + 0.208, 0.77, z - 0.379, 0.18, 0.04, 0.019, (0.26, 1.64, 1.14), 4)
        for level in range(3):
            y = 1.124 + 0.232 * level
            b(x, y - 0.092, z - 0.355, 0.879, 0.039, 0.037, IRON, 3)
            for j in range(10):
                a = x + (j - 4.5) * 0.084
                tint = [
                    (0.7, 0.1, 0.036),
                    (0.031, 0.28, 0.32),
                    (0.68, 0.57, 0.23),
                    (0.047, 0.079, 0.13),
                    (0.57, 0.61, 0.57),
                ][(j + level * 3) % 5]
                b(a, y, z - 0.361, 0.06, 0.122, 0.037, tint)
                b(a, y + 0.003, z - 0.383, 0.06, 0.041, 0.002, mul(PAPER, 0.45), 4)
                b(a, y + 0.068, z - 0.364, 0.04, 0.018, 0.032, ZINC, 3)
                b(a, y - 0.089, z - 0.38, 0.044, 0.009, 0.023, (0.06, 1.41, 2.02), 4)
        self.light((x, 1.4, z - 0.63), (0.56, 2.1, 2.95), 3.7)

    def facade(self, s, z, length, levels):
        b = self.box
        c = mul(
            (0.36, 0.29, 0.26) if self.rand(0.42, 1.12) > 0.73 else (0.34, 0.34, 0.31),
            self.rand(0.36, 1.0),
        )
        x = s * 2.88
        b(s * 4.89, levels * 1.52 + 1.53, z, 4.0, levels * 3.0 - 2.95, length, c, 7)
        for floor in range(1, levels):
            bottom = floor * 3.0 + 0.12
            b(x, bottom, z, 0.23, 0.19, length, IRON)
            for i in range(3):
                a = z + length * (i - 1) / 3
                b(x, bottom + 1.3, a, 0.17, 1.78, 1.4, BLACK, 3)
                for j in (-1, 1):
                    lit = self.rand(0, 1) > 0.72
                    tint = (
                        mul(WARM if self.rand(0, 1) > 0.4 else COLD, self.rand(0.08, 0.38))
                        if lit
                        else GLASS
                    )
                    b(
                        x - s * 0.087,
                        bottom + 1.32,
                        a + j * 0.303,
                        0.052,
                        1.53,
                        0.56,
                        tint,
                        4 if lit else 6,
                    )
                    if lit:
                        for k in range(6):
                            b(
                                s * 2.744,
                                bottom + 1.6 + k * 0.077,
                                a + j * 0.303,
                                0.014,
                                0.026,
                                0.55,
                                IRON,
                                3,
                            )
                b(s * 2.70, bottom + 0.44, a, 0.4, 0.083, 1.55, IRON, 3)
            if floor == 1 or self.rand(0, 1) > 0.6:
                b(2.49 * s, bottom + 0.09, z, 0.89, 0.103, length, IRON, 3)
                for j in range(int(length / 0.15)):
                    b(
                        2.075 * s,
                        bottom + 0.64,
                        z - length / 2 + j * 0.15,
                        0.021,
                        0.95,
                        0.021,
                        IRON,
                        3,
                    )
                b(2.075 * s, bottom + 1.09, z, 0.061, 0.05, length, IRON, 3)
                b(2.075 * s, bottom + 0.28, z, 0.033, 0.036, length, IRON, 3)
        for j in range(3):
            a = z - length / 2 + 0.074 + j * 0.108
            x = s * (2.18 + j * 0.09)
            self.pipe((x, 0.03, a), (x, levels * 3, a), 0.044, ZINC if j == 1 else IRON)
            for k in range(1, 10):
                b(x, k * 1.22, a, 0.105, 0.054, 0.107, BLACK, 3)

    def wires(self):
        for i in range(15):
            height = self.rand(4.32, 9.2)
            start = self.rand(2, 20)
            finish = start + self.rand(-3, 6)
            sag = self.rand(0.36, 1.57)
            for j in range(21):
                f = j / 20
                p = (
                    -3 + 6 * f,
                    height - 4 * f * (1 - f) * sag + 0.42 * f,
                    start * (1 - f) + finish * f,
                )
                if j:
                    self.pipe(last, p, 0.011 if i % 3 else 0.018, BLACK, 3, 4)
                last = p
        for s in (-1, 1):
            for i in range(5):
                x = s * (1.71 + i * 0.085)
                y = 4.83 + i * 0.147
                for j in range(49):
                    z = 0.63 * j
                    p = (x, y - 0.45 * sin(z * 0.56 + i * 0.13), z)
                    if j:
                        self.pipe(last, p, 0.016 if i % 2 else 0.025, BLACK, 3, 5)
                    last = p
            for z in ([6.7, 17, 28] if s < 0 else [9.5, 23]):
                x = s * 1.69
                self.pipe((x, 0, z), (x, 8.2, z), 0.094, mul(IRON, 1.3), 0, 12)
                for j in range(8):
                    self.pipe((x, j + 0.41, z), (x, j + 0.469, z), 0.106, BLACK)
                self.box(x, 5.1, z, 1.09, 0.075, 0.09, IRON, 3)
                self.box(x - s * 0.16, 3.876, z, 0.32, 0.59, 0.31, ZINC, 3)
                self.box(x - s * 0.202, 3.21, z, 0.64, 0.076, 0.24, IRON, 3)
                self.box(x - s * 0.442, 3.159, z, 0.18, 0.04, 0.16, PAPER, 4)
                self.light((x - s * 0.41, 3.012, z), mul(PAPER, 0.97), 6.2)

    def bicycle(self):
        def p(x, y, z):
            return 1.715 - 0.241 * z + 0.971 * x + 0.075 * y, y, 3.385 + 0.971 * z + 0.241 * x

        def tube(a, b, r, c=ZINC, mat=3, sides=7):
            self.pipe(p(*a), p(*b), r, c, mat, sides)

        def rim(x, y, z, r, thick, c, mat=3, arc=1.0):
            for j in range(49):
                t = j * TAU / 48 * arc
                q = x, y + r * sin(t), z + r * cos(t)
                if j:
                    tube(last, q, thick, c, mat)
                last = q

        chrome = (0.68, 0.73, 0.75)
        lacquer = (0.61, 0.068, 0.025)
        for z in (-0.516, 0.516):
            rim(0, 0.334, z, 0.313, 0.023, BLACK, 0)
            rim(0, 0.334, z, 0.289, 0.011, chrome)
            rim(0, 0.334, z, 0.361, 0.011, ZINC, arc=0.5)
            tube((-0.061, 0.334, z), (0.061, 0.334, z), 0.036, IRON)
            for i in range(26):
                t = TAU * i / 26
                tube(
                    ((-1) ** i * 0.026, 0.334, z),
                    (0, 0.334 + 0.29 * sin(t), z + 0.29 * cos(t)),
                    0.00145,
                    chrome,
                    sides=4,
                )
        crank = (0, 0.315, 0.064)
        tube(crank, (0, 0.835, 0.194), 0.021, lacquer)
        tube(crank, (0, 0.61, -0.374), 0.023, lacquer)
        tube((0, 0.737, 0.169), (0, 0.79, -0.335), 0.018, lacquer)
        tube((0, 0.61, -0.374), (0, 0.83, -0.319), 0.029, lacquer)
        for s in (-1, 1):
            tube((s * 0.044, 0.334, -0.516), (s * 0.039, 0.674, -0.36), 0.014, lacquer)
            tube((s * 0.044, 0.334, 0.516), (0, 0.744, 0.18), 0.012, lacquer)
            tube((s * 0.044, 0.334, 0.516), crank, 0.012, lacquer)
            tube((s * 0.054, 0.334, 0.516), (s * 0.068, 0.746, 0.62), 0.006, chrome)
            tube((s * 0.068, 0.746, 0.37), (s * 0.068, 0.746, 0.727), 0.008, chrome)
            tube(
                (s * 0.056, 0.315, 0.064),
                (s * 0.06, 0.315 + s * 0.109, 0.064 + s * 0.114),
                0.011,
                chrome,
            )
            tube(
                (s * 0.061, 0.315 + s * 0.109, 0.064 + s * 0.114),
                (s * 0.16, 0.315 + s * 0.109, 0.064 + s * 0.114),
                0.022,
                BLACK,
            )
            tube((0, 1.005, -0.408), (s * 0.24, 1.032, -0.377), 0.014, chrome)
            tube((s * 0.24, 1.032, -0.377), (s * 0.291, 1.051, -0.246), 0.021, BLACK)
            tube((s * 0.16, 1.028, -0.4), (s * 0.097, 0.894, -0.491), 0.003, BLACK)
            tube((s * 0.097, 0.894, -0.491), (s * 0.023, 0.708, -0.397), 0.003, BLACK)
        tube((0, 0.83, -0.319), (0, 1.006, -0.408), 0.016, chrome)
        tube((0, 0.833, 0.191), (0, 0.909, 0.204), 0.016, chrome)
        for i in range(10):
            tube(
                (-0.078 + i * 0.005, 0.924, 0.309 - 0.024 * i),
                (0.078 - i * 0.005, 0.924, 0.309 - 0.024 * i),
                0.029,
                mul(CEDAR, 0.28),
                0,
            )
        rim(-0.052, 0.315, 0.064, 0.089, 0.009, ZINC)
        tube((-0.052, 0.396, 0.064), (-0.052, 0.366, 0.516), 0.011, IRON)
        tube((-0.052, 0.226, 0.064), (-0.052, 0.306, 0.516), 0.006, IRON)
        tube((0, 0.733, 0.711), (0, 0.74, 0.758), 0.036, (0.78, 0.008, 0.001), 4)
        tube((0, 0.742, -0.456), (0, 0.757, -0.536), 0.046, IRON)
        tube((0, 0.757, -0.537), (0, 0.759, -0.55), 0.038, PAPER, 4)
        # The basket is an open grid to let sky and shop light through.
        for j in range(6):
            y = 0.776 + j * 0.043
            r = 0.141 + j * 0.009
            for s in (-1, 1):
                tube((-r, y, -0.607 + s * r), (r, y, -0.607 + s * r), 0.0034, IRON)
                tube((s * r, y, -0.607 - r), (s * r, y, -0.607 + r), 0.0034, IRON)
        for j in range(13):
            f = j / 6.0 - 1
            for s in (-1, 1):
                tube(
                    (s * 0.141, 0.776, -0.607 + 0.141 * f),
                    (s * 0.186, 0.991, -0.607 + 0.186 * f),
                    0.0025,
                    IRON,
                )
                tube(
                    (f * 0.141, 0.776, -0.607 + 0.141 * s),
                    (f * 0.186, 0.991, -0.607 + 0.186 * s),
                    0.0025,
                    IRON,
                )

    def clutter(self):
        b = self.box
        # A cedar-framed paper menu and its small warm pool on the pavement.
        x, z = -1.426, 3.982
        for s in (-1, 1):
            b(x + s * 0.228, 0.513, z, 0.041, 1.021, 0.285, CEDAR, 2)
            b(x + s * 0.228, 0.086, z, 0.057, 0.137, 0.318, BLACK, 3)
        b(x, 0.607, z, 0.433, 0.799, 0.255, mul(PAPER, 0.56), 4)
        for y in (0.202, 1.021):
            b(x, y, z, 0.523, 0.05, 0.335, CEDAR, 2)
        self.print_face(x - 0.061, 0.609, z - 0.13, "おでん", 0.207, mul(PAPER, 0.56))
        self.print_face(x + 0.126, 0.613, z - 0.13, "本日の品", 0.092, mul(PAPER, 0.56))
        self.light((x, 0.566, z - 0.386), (1.05, 0.48, 0.136), 2.21, 0.137)
        # Weathered utility cabinet, meter and drain pipes on the shutter.
        for i in range(4):
            x = 2.255 - 0.061 * i
            p = 3.72 + i * 0.126
            self.pipe((x, 0.081, p), (x, 2.638, p), 0.042, IRON if i % 2 else ZINC)
            for y in (0.413, 1.214, 1.934, 2.422):
                self.pipe((x, y, p), (x, y + 0.043, p), 0.055, BLACK)
        b(2.177, 1.73, 3.843, 0.256, 0.594, 0.467, ZINC, 3)
        b(2.177, 1.735, 3.586, 0.213, 0.48, 0.074, IRON, 3)
        for i in range(10):
            b(2.174, 1.53 + i * 0.036, 3.54, 0.18, 0.009, 0.025, BLACK)
        b(2.168, 1.955, 3.535, 0.154, 0.042, 0.024, CREAM)
        self.bicycle()
        self.light((1.132, 1.016, 2.42), (0.47, 0.917, 1.314), 2.615, 0.265)
        # Pots and a cluster of returnable bottles in slatted crates.
        for z in (4.946, 8.073, 15.92):
            for j in range(2):
                x = -1.97 + j * 0.048
                y = 0.187 + j * 0.28
                for s in (-1, 1):
                    for k in range(4):
                        b(
                            x + s * 0.176,
                            y + k * 0.067,
                            z,
                            0.022,
                            0.042,
                            0.53,
                            (0.37, 0.11, 0.015),
                            2,
                        )
                        b(
                            x,
                            y + k * 0.067,
                            z + s * 0.25,
                            0.35,
                            0.042,
                            0.017,
                            (0.34, 0.08, 0.008),
                            2,
                        )
                    for t in (-1, 1):
                        b(x + s * 0.151, y + 0.091, z + t * 0.217, 0.04, 0.274, 0.04, IRON, 3)
            for j in range(3):
                for i in range(4):
                    p = x + 0.1 * (j - 1), 0.581, z + 0.105 * (i - 1.5)
                    self.pipe(p, add(p, (0, 0.134, 0)), 0.042, (0.033, 0.132, 0.068), 6)
                    self.pipe(
                        add(p, (0, 0.134, 0)), add(p, (0, 0.16, 0)), 0.042, GREEN, 6, 8, 0.018
                    )
                    self.pipe(add(p, (0, 0.16, 0)), add(p, (0, 0.24, 0)), 0.018, GLASS, 6)
                    self.pipe(add(p, (0, 0.232, 0)), add(p, (0, 0.249, 0)), 0.021, ZINC)
        for z in (8.4, 11.44, 21.14):
            s = -1 if z in (8.4, 15.86) else 1
            for j in range(4):
                b(s * 2.39, 3.78 + j * 0.018, z + j * 0.42, 0.23, 0.542, 0.344, IRON, 3)
            b(s * 1.812, 1.01, z, 0.027, 2.077, 0.026, IRON, 3)
            b(s * 1.556, 2.027, z, 0.55, 0.037, 0.044, IRON, 3)
            b(s * 1.556, 1.414, z, 0.46, 1.189, 0.028, MAROON)
            self.print_face(
                s * 1.556,
                1.414,
                z - 0.015,
                "営業中" if s < 0 else "珈琲",
                0.335,
                (0.77, 0.061, 0.035),
            )
        # Fallen leaves collect along the two gutters.
        for i in range(190):
            x = self.rand(-1.5, 1.5) if i < 32 else self.rand(1.11, 1.57) * (-1 if i % 2 else 1)
            z = self.rand(1.6, 15.8)
            a = self.rand(0, TAU)
            d = self.rand(0.014, 0.059)
            u, v = d * cos(a), d * sin(a)
            self.quad(
                (
                    (x + u, 0.009, z + v),
                    (x - v * 0.47, 0.004, z + u * 0.47),
                    (x - u, 0.007, z - v),
                    (x + v * 0.47, 0.002, z - u * 0.47),
                ),
                (0, 1, 0),
                mul((0.47, 0.226, 0.036), self.rand(0.14, 0.74)),
                8,
            )

    def lane(self):
        b = self.box
        self.shop(-1, 3.36, 6.42, 0)
        self.shop(-1, 9.6, 5.73, 1)
        self.shop(1, 8.55, 6.22, 0)
        self.shop(1, 14.68, 5.8, 1)
        self.shop(-1, 15.58, 5.96, 2)
        b(2.59, 1.45, 2.14, 0.36, 2.9, 6.47, (0.23, 0.245, 0.224), 10)
        for j in range(49):
            b(2.37, 0.1 + j * 0.052, 2.11, 0.087, 0.047, 3.61, IRON, 3)
        b(2.34, 2.69, 2.68, 0.56, 0.165, 5.16, BLACK, 3)
        self.vending(4.72)
        for s in (-1, 1):
            for j in range(6):
                self.facade(s, 3.2 + j * 6.46, 6.45, 3 + (j + 2 * int(s > 0)) % 4)
                if j >= 3:
                    b(s * 2.67, 1.55, 3.2 + j * 6.46, 1.07, 3.12, 6.43, IRON, 7)
                    b(s * 2.019, 1.39, 3.2 + j * 6.46, 0.33, 1.92, 4.57, GLASS, 6)
                    for k in range(6):
                        b(s * 1.84, 1.44, 0.95 + j * 6.46 + k * 0.8, 0.081, 2.26, 0.092, BLACK, 3)
                    b(s * 2.06, 2.58, 3.2 + j * 6.46, 1.249, 0.14, 6.19, TEAL, 3)
            # Concrete curbs, drainage channel, grate bars and worn guide line.
            for j in range(45):
                b(s * 2.12, 0.074, j * 0.756, 0.82, 0.148, 0.749, mul(ZINC, self.rand(0.38, 0.68)))
            for j in range(24):
                z = j * 1.4
                b(s * 1.62, 0.007, z, 0.158, 0.014, 1.398, BLACK)
                for i in range(23):
                    b(s * 1.62, 0.018, z - 0.661 + i * 0.06, 0.155, 0.018, 0.028, IRON, 3)
                for dx in (-0.08, 0.08):
                    b(s * (1.62 + dx), 0.021, z, 0.018, 0.017, 1.399, IRON, 3)
            for z in (
                [2.08, 2.61, 5.97, 6.51, 7.3, 9.14, 12.76, 14.0, 17.41]
                if s < 0
                else [2.1, 5.62, 5.95, 6.61, 7.4, 11.27, 12.64, 15.8]
            ):
                self.plant(1.94 * s, z, self.rand(0.42, 1.36), self.rand(0.143, 0.208))
        self.blade(-1, 5.22, 3.056, "雨音酒場", (4.8, 1.85, 0.56), 0.334)
        self.blade(1, 6.71, 3.48, "喫茶青葉", (0.26, 2.45, 2.91), 0.398)
        self.blade(-1, 9.88, 3.21, "串焼", (0.96, 1.91, 2.12), 0.374)
        self.blade(1, 12.64, 2.881, "餃子", (6.3, 0.51, 0.154), 0.414)
        self.blade(-1, 16.3, 3.73, "らあめん", PAPER, 0.48)
        self.blade(1, 19.24, 2.87, "珈琲", COLD, 0.412)
        self.blade(-1, 22.94, 3.24, "小料理", WARM, 0.372)
        self.blade(1, 29.24, 3.52, "映画館", (0.53, 2.84, 3.7), 0.53)
        self.light((-1.54, 2.95, 4.27), (4.1, 1.3, 0.35), 4.6)
        self.light((1.42, 2.99, 6.14), (0.154, 3.27, 4.45), 5.6)
        self.light((1.52, 2.63, 12.41), (4.8, 0.46, 0.12), 4.3)
        self.wires()
        self.clutter()
        # Distant street and the top of the skyline.
        for j in range(7):
            x = (j - 3) * 4.84
            h = self.rand(17, 37)
            z = self.rand(42, 57)
            b(x, h / 2, z, 4.8, h, 4.3, (0.083, 0.126, 0.19), 7)
            for f in range(int(h / 2.87)):
                for a in range(4):
                    lit = self.rand(0, 1) > 0.65
                    b(
                        x - 1.77 + a * 1.16,
                        f * 2.87 + 1.23,
                        z - 2.16,
                        0.82,
                        1.47,
                        0.12,
                        mul(PAPER if a % 2 else COLD, self.rand(0.23, 1.36)) if lit else GLASS,
                        4 if lit else 6,
                    )
        for i in range(5):
            b(0, 2.1, 34 + i * 0.19, 5.6, 0.15, 0.13, PAPER if i % 2 else COLD, 4)
        self.light((0, 2.34, 30), mul(COLD, 3.4), 9.2)
        self.quad(
            ((-9, 0, -1), (-9, 0, 66), (9, 0, 66), (9, 0, -1)), (0, 1, 0), (0.235, 0.242, 0.235), 1
        )

    def save(self, root):
        root.mkdir(parents=True, exist_ok=True)
        hashes = {}
        for name, data in (
            ("lights.bin", self.lights),
            ("triangles.bin", self.vertices),
            ("glyphs.bin", self.atlas),
        ):
            (root / name).write_bytes(data)
            hashes[name] = hashlib.sha256(data).hexdigest()
        info = dict(
            triangles=len(self.vertices) // 144, lights=len(self.lights) // 32, sha256=hashes
        )
        (root / "scene.json").write_text(json.dumps(info, indent=2) + "\n")
        print("Rain lane", info["triangles"], "triangles", info["lights"], "lights")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument(
        "--font",
        default=os.getenv("KX_RAIN_FONT", "/usr/share/fonts/opentype/noto/NotoSerifCJK-Bold.ttc"),
    )
    args = parser.parse_args()
    lane = Lane(args.font)
    lane.lane()
    lane.save(args.out)
