#!/usr/bin/env python3
"""Draws the working animations: whole pictures for the robots, job props to lay over the other avatars.

Usage: python3 scripts/avatar-gifs.py [output folder]     (needs Pillow)
Each GIF: 128 x 128, 24 frames, about 2 seconds, loops without a jump.
"""
import math, pathlib, sys
from PIL import Image, ImageColor, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent / "Sources/MyteamApp/Resources"
SIZE, K, N, DELAY = 128, 4, 24, 80
PAPER = (254, 249, 238)
INK, WHITE, GOLD, GREEN, RED, BLUE = "#31291f", "#ffffff", "#f5b921", "#36a852", "#e4573d", "#2f7de1"
FONT = "/System/Library/Fonts/Hiragino Sans GB.ttc"
TAU = math.tau


class Frame:
    """One picture, drawn four times too large and reduced at the end. Units are final pixels."""
    def __init__(self): self.im = Image.new("RGBA", (SIZE * K, SIZE * K), (0, 0, 0, 0))

    def _layer(self, draw, angle=0, center=None, alpha=1.0):
        layer = Image.new("RGBA", self.im.size, (0, 0, 0, 0))
        draw(ImageDraw.Draw(layer))
        if angle: layer = layer.rotate(angle, Image.BICUBIC, center=(center[0] * K, center[1] * K))
        if alpha < 1: layer.putalpha(layer.getchannel("A").point(lambda v: int(v * alpha)))
        self.im.alpha_composite(layer)

    def box(self, x, y, w, h, fill, r=0, line=None, width=1.6, alpha=1.0, angle=0):
        self._layer(lambda d: d.rounded_rectangle([x*K, y*K, (x+w)*K, (y+h)*K], r*K, fill, line, int(width*K) if line else 0), angle, (x+w/2, y+h/2), alpha)

    def dot(self, x, y, r, fill=None, line=None, width=1.6, alpha=1.0, flat=1.0):
        self._layer(lambda d: d.ellipse([(x-r)*K, (y-r*flat)*K, (x+r)*K, (y+r*flat)*K], fill, line, int(width*K) if line else 0), alpha=alpha)

    def line(self, pts, fill, width=2.0, alpha=1.0):
        def draw(d):
            p = [(x*K, y*K) for x, y in pts]
            d.line(p, fill, int(width*K), joint="curve")
            for x, y in (p[0], p[-1]):
                r = width*K/2
                d.ellipse([x-r, y-r, x+r, y+r], fill)
        self._layer(draw, alpha=alpha)

    def poly(self, pts, fill, line=None, width=1.4, alpha=1.0):
        def draw(d):
            p = [(x*K, y*K) for x, y in pts]
            d.polygon(p, fill)
            if line: d.line(p + [p[0], p[1]], line, int(width*K), joint="curve")
        self._layer(draw, alpha=alpha)

    def text(self, x, y, s, size, fill, alpha=1.0):
        self._layer(lambda d: d.text((x*K, y*K), s, fill, ImageFont.truetype(FONT, int(size*K), index=1), anchor="mm"), alpha=alpha)

    def paste(self, im, x, y, w, h, angle=0, alpha=1.0):
        im = im.resize((max(1, int(w*K)), max(1, int(h*K))), Image.LANCZOS)
        if angle: im = im.rotate(angle, Image.BICUBIC, expand=True)
        if alpha < 1: im.putalpha(im.getchannel("A").point(lambda v: int(v * alpha)))
        layer = Image.new("RGBA", self.im.size, (0, 0, 0, 0))
        layer.paste(im, (int((x+w/2)*K - im.width/2), int((y+h/2)*K - im.height/2)))
        self.im.alpha_composite(layer)


def wave(t, turns=1, shift=0.0): return math.sin(TAU * (t * turns + shift))
def ramp(t, a, b): return max(0.0, min(1.0, (t - a) / (b - a)))
def fade(t, a, b, soft=0.06): return min(ramp(t, a, a + soft), 1 - ramp(t, b - soft, b))
def bolt(x, y, s): return [(x+a*s, y+b*s) for a, b in [(.15, -1), (-.55, .12), (-.08, .12), (-.22, 1), (.58, -.2), (.1, -.2), (.5, -1)]]
def star(x, y, r, n=4, inner=.35, turn=0.0):
    return [(x + math.cos(TAU*i/(2*n)+turn) * r * (1 if i % 2 == 0 else inner), y + math.sin(TAU*i/(2*n)+turn) * r * (1 if i % 2 == 0 else inner)) for i in range(2*n)]
def flame(x, y, r, lean=0.0): return [(x-r*.62, y), (x-r*.7, y-r*.6), (x-r*.25+lean*.5, y-r*1.05), (x+lean, y-r*2), (x+r*.35+lean*.4, y-r*1.05), (x+r*.72, y-r*.6), (x+r*.6, y)]


def glass(f, x, y, r):
    f.line([(x+r*.75, y+r*.75), (x+r*1.65, y+r*1.65)], INK, 6)
    f.line([(x+r*.8, y+r*.8), (x+r*1.6, y+r*1.6)], "#a9672c", 3.4)
    f.dot(x, y, r, "#dff3ff", INK, 5.2, .96)
    f.dot(x, y, r-1.2, None, "#e9ad3f", 2.6)
    f.line([(x-r*.45, y-r*.1), (x-r*.1, y-r*.45)], WHITE, 2.2)

def person(f, x, y, s, color):
    f.dot(x, y-s*.45, s*.42, color)
    f.box(x-s*.75, y+s*.1, s*1.5, s*.85, color, s*.42)

def coin(f, x, y, r, turn=1.0):
    w = max(.2, abs(turn))
    f._layer(lambda d: d.ellipse([(x-r*w)*K, (y-r)*K, (x+r*w)*K, (y+r)*K], GOLD, "#9a6408", int(1.5*K)))
    if w > .6: f.text(x, y+.3, "¥", r*1.25, "#7a4c00")

def sheet(f, x, y, w, h, angle=0):
    f.box(x, y, w, h, WHITE, 3, INK, 1.8, angle=angle)

def gear(f, x, y, r, turn, color):
    for i in range(8):
        a = TAU*i/8 + turn
        f.line([(x, y), (x+math.cos(a)*r*1.22, y+math.sin(a)*r*1.22)], INK, r*.5)
    for i in range(8):
        a = TAU*i/8 + turn
        f.line([(x, y), (x+math.cos(a)*r*1.16, y+math.sin(a)*r*1.16)], color, r*.34)
    f.dot(x, y, r, color, INK, 1.5)
    f.dot(x, y, r*.4, WHITE, INK, 1.5)


# ---- Job props: shown on top of an unchanged still picture. They never redraw the character. ----

def coding(f, t, art):
    f.box(38, 68, 87, 55, "#17142b", 6, "#6f7fb8", 2.6)
    for i, c in enumerate([RED, GOLD, GREEN]): f.dot(46+i*6, 75.5, 1.9, c)
    for i, (pad, w, c) in enumerate([(0, 30, "#7ee787"), (8, 44, "#79c0ff"), (8, 26, "#ffa657"), (16, 38, "#d2a8ff")]):
        p = ramp(t, .04 + i*.2, .2 + i*.2)
        if p > 0:
            f.box(46+pad, 83+i*9.4, max(3, w*p), 4.6, c, 2)
            if p < 1 or i == 3 and int(t*12) % 2 == 0: f.box(46+pad+w*p+2, 82+i*9.4, 2.6, 6.6, WHITE)

def leads(f, t, art):
    hit = fade(t, .6, .96)
    f.box(6, 86, 116, 38, WHITE, 7, INK, 2)
    p = ramp(t, 0, .55); p = p*p*(3-2*p); x = 24 + 70*p
    if t > .93: x = 94 - 70*ramp(t, .93, 1)
    for px in (24, 59, 94): person(f, px, 105, 11, GREEN if hit and px == 94 else "#c9c3b8")
    glass(f, x, 103, 14)
    if hit:
        person(f, x, 104, 8.5, GREEN); f.dot(114, 84, 9.5, GREEN, WHITE, 2)
        f.line([(109.5, 84), (113, 88), (119, 80)], WHITE, 2.8)

def strategy(f, t, art):
    f.box(48, 68, 77, 56, WHITE, 5, INK, 2); f.line([(55, 117), (119, 117)], "#b9ab97", 1.8)
    tops = []
    for i, h in enumerate([11, 18, 26, 36]):
        g = h*(.35 + .65*ramp(t, .1 + i*.11, .32 + i*.11))
        if t > .92: g = h*(1 - .65*ramp(t, .92, 1))
        x = 58 + i*15.5; f.box(x, 116-g, 10.5, g, ["#9fd0f5", "#66b1ec", "#3f8fdf", BLUE][i], 2); tops.append((x+5, 112-g))
    a = fade(t, .6, .95)
    if a:
        f.line(tops, INK, 2.4, a); x, y = tops[-1]; f.poly([(x+6, y-5), (x-4, y-4), (x+4, y+5)], INK, alpha=a)

def promote(f, t, art):
    k = wave(t, 2)*1.5
    f.poly([(46, 100), (78, 82-k), (78, 122+k), (46, 110)], RED, INK, 2); f.box(36, 98, 13, 14, WHITE, 3, INK, 2); f.box(45, 109, 7, 14, "#7d766a", 2, INK, 1.6)
    for i in range(3):
        u = (t + i/3) % 1; x, y, s = 84 + u*30, 100 - (i-1)*13 - u*(i-1)*7, 4.5 + u*4; a = fade(u, 0, 1, .16)
        if i == 0: f.dot(x-s*.42, y-s*.2, s*.58, RED, alpha=a); f.dot(x+s*.42, y-s*.2, s*.58, RED, alpha=a); f.poly([(x-s*.95, y), (x+s*.95, y), (x, y+s*1.05)], RED, alpha=a)
        elif i == 1: f.box(x-s, y-s*.75, s*2, s*1.45, WHITE, 3, INK, 1.4, a); f.dot(x, y, 1.6, BLUE, alpha=a)
        else: f.poly(star(x, y, s*1.15, 5, .45, -TAU/4), GOLD, "#9a6408", 1.3, a)

def accounts(f, t, art):
    f.box(72, 58, 52, 64, "#4b5a72", 6, INK, 2); f.box(78, 64, 40, 15, "#d4f2cf", 2.5)
    f.text(98, 71.6, ["0", "9", "98", "980", "¥980"][min(4, int(t*6))], 12, "#1d4a22")
    for r in range(3):
        for c in range(3): f.box(79 + c*13.4, 84 + r*12, 10.6, 8.6, GOLD if (r*3 + c) == int(t*N/2) * 5 % 9 else WHITE, 2)
    for i in range(3):
        u = ramp(t, .1 + i*.2, .3 + i*.2)
        if u > 0: coin(f, 13 + i*19, 70 + u*u*44, 9, math.cos(TAU*u))

def tasks(f, t, art):
    sheet(f, 66, 58, 56, 64); f.box(84, 53, 20, 9, "#c08a4a", 3, INK, 1.6)
    for i in range(3):
        y = 74 + i*17; done = ramp(t, .15 + i*.24, .27 + i*.24) * (1 - ramp(t, .94, 1))
        f.box(72, y-5, 10, 10, "#e7f5e4" if done else WHITE, 2, "#6f9d5c", 1.6); f.box(87, y-2, 28, 4, "#c9d6c0" if done else "#8a8072", 2)
        if done: f.line([(73.5, y), (76.5, y+3.4), (76.5 + 6*done, y+3.4 - 8*done)], GREEN, 2.8)


# ---- Robots: the face stays, the tool works ---------------------------------------------------

def robot(f, t, art, lift=2.0): f.paste(art, 0, wave(t)*lift - 1, SIZE, SIZE + 4)

def hr(f, t, art):
    robot(f, t, art)
    k = int(t*3) % 3; u = (t*3) % 1; away = ramp(u, .78, 1)
    for i in (2, 1): sheet(f, 50 + i*3, 82 - i*3, 56, 40)
    sheet(f, 50 + 80*away, 82, 56, 40, -12*away)
    if u < .78:
        person(f, 62, 95, 7.5, ["#8d6bd1", "#3f9bd6", "#e08a3c"][k])
        for j in range(2): f.box(74, 89 + j*7, 25, 3.6, "#9b917f", 1.8)
        f.box(56, 111, 28, 3.6, "#c8bfae", 1.8)
        if u > .4:
            good = k == 2; c = GREEN if good else RED
            f.dot(97, 112, 9, c, WHITE, 2)
            if good: f.line([(92.5, 112), (96, 116), (102, 108)], WHITE, 2.6)
            else: f.line([(93.5, 108.5), (100.5, 115.5)], WHITE, 2.6); f.line([(100.5, 108.5), (93.5, 115.5)], WHITE, 2.6)
    glass(f, 30 + wave(t, 3)*10, 96 + wave(t, 3, .25)*5, 12)

def abacus(f, t, art):
    robot(f, t, art)
    f.box(34, 80, 90, 45, "#8a4b21", 6, INK, 2.2); f.box(40, 85, 78, 35, "#f6e3bd", 3)
    for r in range(3):
        y = 91.5 + r*11; f.line([(41, y), (117, y)], "#5d3a1d", 1.8)
        n = [3, 5, 2][r]; s = fade(t, .08 + r*.16, .66 + r*.12, .12)
        for b in range(6):
            x = 47 + b*8.6 + (18 if b >= n else 0) * 1.0
            if b == n - 1: x += 18*s
            f.dot(x, y, 4.9, GOLD, "#8b5c0a", 1.3)
    drop = int(ramp(t, .15, .75)*3.99)
    f.box(72, 18 + wave(t)*2, 50, 21, GREEN if drop == 3 else RED, 5, WHITE, 2)
    f.text(97, 29 + wave(t)*2, ["¥99", "¥86", "¥73", "¥60"][drop], 14, WHITE)
    a = fade(t, .75, 1.0)
    if a: f.poly(star(118, 14, 9), "#ffe27a", "#a86b00", 1.2, a)

def wrench(f, t, art):
    robot(f, t, art); gear(f, 92, 92, 17, TAU*t/8*2, "#e7a23c"); gear(f, 58, 106, 11, -TAU*t/8*2 + .3, "#7fb2cf")
    for i in range(3):
        u = (t*3 + i/3) % 1; f.poly(star(75 + math.cos(i*2.2)*20*u, 98 - 18*u, 4*(1-u)+1), "#ffd94a", alpha=1-u)

def builder(f, t, art):
    robot(f, t, art)
    for i, (x, y) in enumerate([(42, 106), (66, 106), (90, 106), (54, 90), (78, 90), (66, 74)]):
        u = ramp(t, .03 + i*.13, .15 + i*.13); out = ramp(t, .93, 1)
        if u: f.box(x, y - (1-u)**2*70, 22, 14, ["#e8743b", "#f2a03d"][i % 2], 2, INK, 1.7, 1-out)

def signal(f, t, art):
    robot(f, t, art); f.box(62, 84, 60, 38, "#1d2338", 5, "#57c7e8", 2.2)
    for c in range(6):
        for r in range(3):
            on = (c*7 + r*5 + int(t*12)) % 4 != 0; f.box(68 + c*8.6, 91 + r*9, 5.6, 5.6, "#4fe0c0" if on else "#2b4a5c", 1)
    for i in range(2):
        u = (t*2 + i/2) % 1; f._layer(lambda d: d.arc([(108-10-u*16)*K, (24-10-u*16)*K, (108+10+u*16)*K, (24+10+u*16)*K], 215, 325, "#1fa6de", int(3.6*K)), alpha=1-u)

def gripper(f, t, art):
    robot(f, t, art); go = (1 - math.cos(TAU*t))/2; x, y = 50 + go*50, 74 + (1 - math.sin(math.pi*go))*10
    f.box(36, 115, 88, 6, "#7d766a", 3); f.box(x-11, y+12, 22, 20, "#d79a55", 2.5, INK, 1.8); f.line([(x, y+13), (x, y+31)], "#9a6430", 1.8)
    f.line([(x, 60), (x, y)], INK, 5.4); f.line([(x, 60), (x, y)], "#e78a35", 3)
    for s in (-1, 1): f.line([(x, y), (x+s*13, y+5), (x+s*12, y+17)], INK, 4.2)

def checker(f, t, art):
    robot(f, t, art); sheet(f, 62, 77, 60, 46); f.box(82, 72, 20, 9, "#6d8f4d", 3, INK, 1.6)
    for i in range(3):
        y = 89 + i*12; d = ramp(t, .12 + i*.24, .24 + i*.24)*(1 - ramp(t, .94, 1))
        f.dot(74, y, 5.6, GREEN if d else "#e6dfd2"); f.box(84, y-2, 29, 4, "#a49a88", 2)
        if d: f.line([(71.2, y), (73.4, y+2.4), (77, y-2.6)], WHITE, 2.1)

def brain(f, t, art):
    robot(f, t, art); f.box(56, 74, 67, 50, "#20304a", 6, INK, 2)
    layers = [[(67, 85), (67, 99), (67, 113)], [(89, 83), (89, 99), (89, 115)], [(111, 91), (111, 107)]]
    for a, b in ((0, 1), (1, 2)):
        for i, p in enumerate(layers[a]):
            for j, q in enumerate(layers[b]):
                f.line([p, q], "#4a6488", 1.1); u = (t*2 + a*.5 + (i+j)*.17) % 1
                if (i+j) % 2 == 0: f.dot(p[0]+(q[0]-p[0])*u, p[1]+(q[1]-p[1])*u, 2.1, "#ffe27a")
    for n, layer in enumerate(layers):
        for i, (x, y) in enumerate(layer): f.dot(x, y, 4.8 + max(0, wave(t, 2, -n*.25 + i*.1))*1.5, ["#5cc8f2", "#f08fb3", "#7ee787"][n])

def server(f, t, art):
    robot(f, t, art, 1.2); f.box(52, 82, 72, 40, "#2b2f38", 5, INK, 2)
    for i in range(3):
        p = [ramp(t, 0, .9), ramp(t, .1, .8), ramp(t, .25, .92)][i]; f.box(59, 89 + i*10.5, 46, 5.6, "#4b515e", 2.8); f.box(59, 89 + i*10.5, max(5.6, 46*p), 5.6, ["#f39a3c", "#5cc8f2", "#7ee787"][i], 2.8)
        f.dot(114, 91.8 + i*10.5, 2.8, "#7ee787" if (int(t*12)+i) % 2 else "#3a5b3f")
    for i in range(3):
        u = (t + i/3) % 1; f.dot(96 + i*9 + wave(u)*3, 78 - u*28, 3 + u*3, "#c9c3b8", alpha=(1-u)*.8)

def reader(f, t, art):
    robot(f, t, art); f.poly([(34, 88), (78, 94), (122, 88), (122, 118), (78, 124), (34, 118)], "#8a4b34", INK, 2)
    f.poly([(38, 86), (78, 92), (78, 120), (38, 114)], "#fff8e8", INK, 1.2); f.poly([(118, 86), (78, 92), (78, 120), (118, 114)], "#fff8e8", INK, 1.2)
    for i in range(3): f.line([(44, 94+i*6), (71, 98+i*6)], "#b4a78f", 1.8); f.line([(85, 98+i*6), (112, 94+i*6)], "#b4a78f", 1.8)
    u = (t*2) % 1; x = 78 + math.cos(u*math.pi)*39; lift = math.sin(u*math.pi)*18
    f.poly([(78, 92), (x, 86-lift), (x, 114-lift), (78, 120)], "#ffffff", INK, 1.4)
    for i in range(3):
        v = (t + i/3) % 1; f.poly(star(60 + i*20, 80 - v*24, 4), GOLD, alpha=fade(v, 0, 1, .25))

def support(f, t, art):
    robot(f, t, art)
    for i, (x, y, w, c) in enumerate([(70, 48, 50, WHITE), (48, 74, 56, "#bfe2ff"), (70, 100, 50, WHITE)]):
        a = ramp(t, .04 + i*.28, .12 + i*.28)*(1 - ramp(t, .92, 1))
        if not a: continue
        f.box(x, y + (1-a)*6, w, 20, c, 8, INK, 1.8, a)
        typing = t < .26 + i*.28
        for k in range(3):
            if typing: f.dot(x + w/2 - 9 + k*9, y+10 - max(0, wave(t, 5, -k*.15))*3, 2.6, BLUE, alpha=a)
        if not typing: f.box(x+8, y+6, w-16, 3.2, "#7b7468", 1.6, alpha=a); f.box(x+8, y+12, w-26, 3.2, "#b4ab9b", 1.6, alpha=a)

def rocket(f, t, art):
    robot(f, t, art); u = ramp(t, .25, .95); y = 88 - u*u*130; shake = wave(t, 8)*1.2 if t < .4 else 0; x = 98 + shake
    if t > .12:
        for i in range(5): v = (t*4 + i/5) % 1; f.dot(98 + wave(i*.23)*14*(.4+v), 118 + v*4, 3 + v*5, "#d9d2c6", alpha=(1-v)*.9*(1 - ramp(t, .75, 1)))
        f.poly(flame(x, y+38, -9 - wave(t, 7)*2), "#ff8b22"); f.poly(flame(x, y+36, -5), "#ffe27a")
    f.poly([(x-10, y+16), (x-18, y+32), (x-8, y+28)], RED, INK, 1.4); f.poly([(x+10, y+16), (x+18, y+32), (x+8, y+28)], RED, INK, 1.4)
    f.poly([(x, y-14), (x+8, y-3), (x+11, y+12), (x+8, y+29), (x-8, y+29), (x-11, y+12), (x-8, y-3)], WHITE, INK, 1.8); f.dot(x, y+8, 4.6, "#5cc8f2", INK, 1.5)


PROPS = {12: coding, 13: tasks, 14: leads, 15: strategy, 16: promote, 17: accounts}
ROBOTS = [hr, wrench, builder, signal, gripper, checker, brain, abacus, server, reader, support, rocket]


def artwork(index):
    if index in PROPS: return None
    x, y = (21 if index < 6 else 1191), [73, 226, 374, 521, 665, 808][index % 6]
    return Image.open(ROOT / "role-art.png").convert("RGBA").crop((x, y, x+106, y+106))


def render(index, folder):
    art, work = artwork(index), PROPS.get(index) or ROBOTS[index]
    flat, masks = [], []
    for n in range(N):
        f = Frame(); work(f, n/N, art)
        im = f.im.resize((SIZE, SIZE), Image.LANCZOS)
        back = Image.new("RGBA", im.size, PAPER + (255,)); back.alpha_composite(im)
        flat.append(back.convert("RGB")); masks.append(im.getchannel("A").point(lambda v: 255 if v < 100 else 0))
    # One palette for all frames, so that colours do not flicker. The last entry is transparent.
    strip = Image.new("RGB", (SIZE, SIZE*N))
    for n, im in enumerate(flat): strip.paste(im, (0, SIZE*n))
    accents = [INK, WHITE, GOLD, GREEN, RED, BLUE, "#ffe23a", "#5cc8f2"]
    room = 255 - len(accents)
    colors = strip.quantize(room, Image.MEDIANCUT, dither=Image.Dither.NONE).getpalette()[:room*3]
    colors += [0] * (room*3 - len(colors)) + [v for c in accents for v in ImageColor.getrgb(c)] + list(PAPER)
    palette = Image.new("P", (1, 1)); palette.putpalette(colors)
    frames = []
    for im, mask in zip(flat, masks):
        p = im.quantize(palette=palette, dither=Image.Dither.NONE); p.paste(255, mask=mask); frames.append(p)
    target = folder / f"work-{index}.gif"
    frames[0].save(target, save_all=True, append_images=frames[1:], duration=DELAY, loop=0, transparency=255, disposal=2, optimize=False)
    return target, frames


if __name__ == "__main__":
    folder = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "Motion"
    folder.mkdir(parents=True, exist_ok=True)
    for index in range(18):
        if index == 12: continue  # 耿鬼 plays the picture the user provided
        target, _ = render(index, folder); print(target.name, target.stat().st_size // 1024, "KB")
