"""Draws 墨泡, an original ink ghost that jumps onto a desk and types. Needs Pillow.
Usage: python3 scripts/mopao-gif.py [output folder]"""
import math, pathlib, random, sys
from PIL import Image, ImageDraw, ImageFilter

S, N, W = 4, 48, 192                       # supersampling, frames, size
DESK = 146                                 # height of the desk top
INK, EDGE, LIGHT = (28, 92, 104), (12, 44, 56), (72, 158, 160)
CREAM, GLOW, SCARF = (255, 246, 222), (255, 190, 84), (240, 112, 72)
random.seed(4)

def mix(a, b, t): return tuple(round(x + (y - x) * t) for x, y in zip(a, b))
def ease(t): t = max(0, min(1, t)); return t * t * (3 - 2 * t)
def p(*xy): return [(x * S, y * S) for x, y in xy]

class Pen:
    def __init__(self, image): self.d = ImageDraw.Draw(image, "RGBA")
    def oval(self, x, y, rx, ry, c): self.d.ellipse([(x-rx)*S, (y-ry)*S, (x+rx)*S, (y+ry)*S], fill=c)
    def box(self, a, b, c, e, fill, r=0): self.d.rounded_rectangle([a*S, b*S, c*S, e*S], r*S, fill=fill)
    def poly(self, pts, c): self.d.polygon(p(*pts), fill=c)
    def line(self, pts, c, w): self.d.line(p(*pts), fill=c, width=round(w*S), joint="curve")

def room(pen):
    pen.box(0, 0, W, W, (244, 235, 216))
    pen.box(0, 168, W, W, (222, 203, 172))
    pen.box(20, 18, 82, 70, (176, 148, 112), 4)          # window at night
    pen.box(24, 22, 78, 66, (58, 78, 112), 2)
    pen.oval(64, 35, 7, 7, (255, 238, 190)); pen.oval(60, 33, 6, 6, (58, 78, 112))
    for x, y in [(32, 30), (42, 44), (35, 56), (55, 57), (70, 53)]: pen.oval(x, y, 1, 1, CREAM)
    pen.box(50, 22, 52, 66, (176, 148, 112))
    pen.box(124, 40, 180, 44, (176, 148, 112), 1)         # shelf
    for x, h, c in [(130, 18, SCARF), (137, 22, (92, 132, 120)), (144, 16, (222, 174, 92)), (151, 20, (112, 110, 150))]:
        pen.box(x, 40-h, x+6, 40, c, 1)

def desk(pen, dy):
    y = DESK + dy
    pen.box(26, y+6, 34, 190, (134, 92, 58)); pen.box(170, y+6, 178, 190, (134, 92, 58))
    pen.box(126, y+6, 172, y+32, (158, 110, 70), 2); pen.box(144, y+17, 154, y+20, (96, 64, 42), 1)
    pen.box(14, y, 186, y+8, (186, 132, 84), 3); pen.box(16, y+1, 184, y+3, (214, 162, 108), 1)

def mug(pen, dy, hop):
    y = DESK + dy - hop
    pen.oval(43, y-7, 4, 4, (92, 132, 120)); pen.oval(43, y-7, 2, 2, (244, 235, 216))
    pen.box(27, y-14, 41, y, (92, 132, 120), 2); pen.box(27, y-9, 41, y-6, CREAM)

def laptop(pen, dy, lit, tick):
    y = DESK + dy
    pen.poly([(142, y-3), (170, y-5), (180, y-45), (151, y-43)], (70, 74, 84))
    pen.poly([(145, y-6), (168, y-8), (176, y-42), (153, y-40)], mix((40, 48, 60), (24, 54, 66), lit))
    if lit:
        for i in range(6):                                # code scrolling up
            v = (i + (tick % 6) / 6) / 6
            if v > .93: continue
            bx, by = 146 + 8*(1-v) + 1.5, y - 38 + 30*v
            n = [12, 7, 15, 9, 13, 6][(i - tick // 6) % 6]
            ind = [0, 3, 3, 5, 2, 0][(i - tick // 6) % 6]
            pen.line([(bx+ind, by), (bx+ind+min(n, 16-ind), by-.8)], [GLOW, (126, 220, 200), CREAM][(i - tick // 6) % 3], 1.8)
    pen.poly([(106, y), (144, y), (144, y-4), (110, y-4)], (112, 116, 126))
    pen.line([(111, y-4), (143, y-4)], (156, 160, 168), 1.2)

def ghost(pen, x, y, sx, sy, f, look, arms, happy, alpha=255):
    """(x, y) is the middle of the hem. A drop of ink: round below, one curled wick on top."""
    c = lambda rgb: (*rgb, alpha)
    def at(u, v): return x + u*sx, y + v*sy
    def body(g):
        pts = []
        for i in range(41):                               # dome
            a = math.pi * (1 - i/40)
            pts.append(at(math.cos(a)*(25+g), -20 - math.sin(a)*(27+g)))
        for i in range(25):                               # rippling hem
            u = 1 - i/12
            pts.append(at(u*(25+g), -2 + g + 3*math.sin(u*9 + f*.8)))
        return pts
    sway = math.sin(f*.55)*3
    def wick(g):
        left, right = [], []
        for i in range(13):
            t = i/12
            cx, cy = sway*t + 9*math.sin(t*2.6), -42 - 24*t
            w = (9*(1-t)**.8 + .5) + g
            left.append(at(cx-w, cy)); right.append(at(cx+w, cy))
        return left + right[::-1]
    pen.poly(body(2), c(EDGE)); pen.poly(wick(1.8), c(EDGE))
    pen.poly(body(0), c(INK)); pen.poly(wick(0), c(INK))
    tip = at(sway + 9*math.sin(2.6), -67)
    pen.oval(*tip, 6, 6, (*GLOW, alpha//3)); pen.oval(*tip, 3.4, 3.4, c(GLOW)); pen.oval(*tip, 1.5, 1.5, c(CREAM))
    pen.oval(*at(-13, -32), 4*sx, 7*sy, c(LIGHT))
    pen.poly([at(-25, -17), at(0, -11), at(25, -17), at(25, -11), at(0, -5), at(-25, -11)], c(SCARF))
    flap = math.sin(f*.9)*3
    pen.poly([at(-21, -15), at(-38, -18+flap), at(-36, -9+flap), at(-21, -9)], c(SCARF))
    for u in (-3, 14):                                    # eyes
        ex, ey = at(u + look, -29)
        if happy: pen.line([(ex-4, ey+1), (ex, ey-3), (ex+4, ey+1)], c(CREAM), 2.2)
        else:
            pen.oval(ex, ey, 5, 6, c(CREAM)); pen.oval(ex+1.5, ey+1.5, 2.3, 3, c(EDGE))
    mx, my = at(6 + look, -20)
    pen.line([(mx-3, my-1), (mx, my+1), (mx+3, my-1)], c(CREAM), 1.6)
    for ax, ay in arms:
        pen.oval(ax, ay, 6.4, 5, c(EDGE)); pen.oval(ax, ay, 5, 3.7, c(LIGHT))

GLYPHS = ["{", "}", "<", ">", "/", ";", "=", "#"]
def glyph(pen, g, x, y, k, c):
    shapes = {"<": [[(3,-4),(-3,0),(3,4)]], ">": [[(-3,-4),(3,0),(-3,4)]], "/": [[(3,-5),(-3,5)]],
              "{": [[(3,-5),(0,-4),(0,-1),(-2,0),(0,1),(0,4),(3,5)]], "}": [[(-3,-5),(0,-4),(0,-1),(2,0),(0,1),(0,4),(-3,5)]],
              "=": [[(-4,-2),(4,-2)],[(-4,2),(4,2)]], "#": [[(-2,-5),(-3,5)],[(3,-5),(2,5)],[(-5,-2),(5,-2)],[(-5,2),(5,2)]],
              ";": [[(0,-3),(0,-2)],[(0,2),(-1.5,5)]]}
    for s in shapes[g]: pen.line([(x+a*k, y+b*k) for a, b in s], c, 2)

def frame(f):
    im = Image.new("RGB", (W*S, W*S)); pen = Pen(im)
    room(pen)
    typing = 20 <= f < 43
    shake = {17: 3, 18: 1.5, 19: .5}.get(f, 0)
    hop = {17: 2, 18: 7, 19: 5, 20: 1}.get(f, 0)
    lit = 1 if 19 <= f < 46 else 0
    if lit:
        mask = Image.new("L", im.size)
        ImageDraw.Draw(mask).ellipse([98*S, 84*S, 182*S, 152*S], fill=90 + 20*(f % 2))
        im.paste((255, 216, 140), (0, 0, *im.size), mask.filter(ImageFilter.GaussianBlur(10*S)))
        pen = Pen(im)
    cast = f >= 30                                        # second half: the skill
    def hands(phase, ox=0, oy=0):
        a, b = (f + phase) % 2, (f + phase + 1) % 2
        return [(115+ox, DESK-8-5*a+oy), (128+ox, DESK-8-5*b+oy)]
    if f < 9:                                             # peek up from behind the desk, then crouch
        rise = ease(f/4); crouch = ease((f-5)/3)
        ghost(pen, 70, 196 - 34*rise + 10*crouch, 1+.14*crouch, 1-.2*crouch, f, 1, [], False)
    desk(pen, shake); mug(pen, shake, hop); laptop(pen, shake, lit, f*2)
    if 9 <= f < 17:                                       # leap
        t = (f-8)/9
        x, y = 70 + 15*t, 170 + (DESK-170)*t - 74*math.sin(math.pi*t)
        k = abs(math.cos(math.pi*t))
        for back, al in ((2, 50), (1, 95)):
            u = max(0, t - back*.1)
            ghost(pen, 70+15*u, 170+(DESK-170)*u-74*math.sin(math.pi*u), .88, 1.1, f, 1, [], False, al)
        ghost(pen, x, y, 1-.14*k, 1+.16*k, f, 2, [(x-27, y-30-6*k), (x+27, y-32-6*k)], False)
    elif 17 <= f < 20:                                    # land
        q = [(1.3, .66), (.9, 1.12), (1.04, .96)][f-17]
        ghost(pen, 85, DESK+shake, *q, f, 2, [(60, DESK-14), (112, DESK-14)], f == 17)
        r = (f-17)*9
        for s in (-1, 1):
            for i in range(3): pen.oval(85+s*(30+r+i*7), DESK-3-i*3-r*.3, 5-i-(f-17)*.8, 4-i-(f-17)*.7, (255, 250, 236, 210-60*(f-17)))
    elif typing:
        bob = 1.5*(f % 2)
        if cast:                                          # skill: ink doubles, every pair of hands types
            grow = ease((f-30)/3) * ease((43-f)/2)
            for i, (dx, dy) in enumerate([(-34, -22), (-8, -48)]):
                if grow > .05: ghost(pen, 85+dx*grow, DESK+dy*grow-math.sin(f*.7+i)*2, .72, .72, f+i*4, 2, [], True, round(120*grow))
            ghost(pen, 85, DESK, 1.02, .97+.02*(f % 2), f, 2, [], True)
            for i in range(3):
                al = round(90+45*i)
                for hx, hy in hands(i, [10, -8, 0][i], [-9, -6, 0][i]): pen.oval(hx, hy, 5.5, 4.2, (*(LIGHT if i == 2 else GLOW), 255 if i == 2 else al))
        else: ghost(pen, 85, DESK, 1, 1-.02*bob, f, 2, hands(0), f % 11 == 0)
        for i in range(8 if cast else 3):                 # symbols fly off the keys
            life = 10
            age = (f - 20 - i*(1.25 if cast else 3.3)) % life
            if f - 20 < i*1.25 or f + (life-age) > 49: continue
            t = age/life; a = -1.25 + (i*.37 % 1)*1.5
            x = 126 + math.cos(a)*t*(46 if cast else 30); y = DESK-14 - t*(86 if cast else 52) - 3*math.sin(i)
            glyph(pen, GLYPHS[(i*3) % 8], x, y, 1-.3*t, (*(SCARF if i % 2 else INK), round(255*(1-t)**.6)))
    elif 43 <= f < 46:                                    # done: a happy bounce
        j = [0, 9, 3][f-43]
        ghost(pen, 85, DESK-j, 1, 1+.05*(j > 3), f, 0, [(58, DESK-32-j), (112, DESK-34-j)], True)
    elif f >= 46:                                         # sinks back through the desk as ink
        t = (f-45)/3
        ghost(pen, 85-8*t, DESK+2, 1+.5*t, 1-.62*t, f, 0, [], True, round(255*(1-t*.75)))
    return im.resize((W, W), Image.LANCZOS)

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "docs/motion"); out.mkdir(parents=True, exist_ok=True)
frames = [frame(f) for f in range(N)]
sheet = Image.new("RGB", (W*8, W*6))
for i, im in enumerate(frames): sheet.paste(im, (i % 8*W, i//8*W))
def save(name, size, colors):
    palette = sheet.quantize(colors, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    imgs = [(im if size == W else im.resize((size, size), Image.LANCZOS)).quantize(palette=palette, dither=Image.Dither.NONE) for im in frames]
    imgs[0].save(out/name, save_all=True, append_images=imgs[1:], duration=[90]*9+[60]*11+[80]*23+[110]*5, loop=0, optimize=True, disposal=1)
    print(name, (out/name).stat().st_size)
save("mopao-work.gif", W, 64)
if len(sys.argv) > 2: sheet.save(sys.argv[2])
