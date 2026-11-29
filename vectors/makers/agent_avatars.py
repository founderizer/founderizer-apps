"""The vectors of the agents' avatars (agent-avatars.json; the owner's "Yes, use these" of 28 November 2026 to the avatars
drawn by code). A port of FleetMark's own rules (Sources/FleetMark/AvatarLook.swift), made apart from it so that the
two check each other: the 26 shapes as signed distance functions, each cast to 44 outline points; the 28 colours; the
24 eye personalities; the choice of a name's avatar and of a team's avatars; and the first 48 avatars and those of the
sample names, fitted into a square of side 1. Tests/FleetMarkTests/AvatarVectorsTests.swift holds FleetMark equal to
this file, and the Windows app's library ports the same rules from it.

Every length is sqrt(x*x + y*y), never hypot, and the sums go in the order that the Swift code writes them, so the
numbers agree to far more places than the file keeps (6)."""

import math

POINTS = 44
PREFIX = "fleet-avatar:"

# name, eyes from the top (a share of the height), eyes apart (a share of the width)
SHAPES = [("pebble", .46, .3), ("egg", .46, .28), ("bean", .5, .3), ("squircle", .44, .28), ("triangle", .62, .22),
          ("dome", .5, .3), ("capsule", .3, .36), ("drop", .6, .3), ("bun", .52, .3), ("hexagon", .46, .28),
          ("peanut", .27, .36), ("pear", .58, .3), ("lemon", .48, .26), ("loaf", .46, .28), ("cone", .62, .28),
          ("gumdrop", .42, .3), ("diamond", .48, .26), ("barrel", .4, .32), ("pentagon", .5, .28), ("tower", .32, .34),
          ("star", .5, .22), ("mochi", .5, .28), ("onigiri", .6, .24), ("clover", .48, .26), ("blob", .46, .3),
          ("bell", .44, .3)]

# the bold colours: the eight that the owner approved (29 November 2026), in their order, then lime, sky and crimson
PALETTE = ["#F9670F", "#14C371", "#905AFB", "#1A84FC", "#FB3499", "#14B8A3", "#FFB83F", "#FF6B59",
           "#B8D115", "#2BC2F0", "#F02252"]
COUNT = 26 * len(PALETTE) * 24
ATTEMPTS = 400

FIELDS = ["name", "size", "roundness", "lid", "slope", "gaze", "range", "blink_min", "blink_max", "double_blink", "habit",
          "firmness"]
PERSONALITIES = [
    ["Calm", 1.0, 1.15, .28, 0, 8, .8, 3.5, 7, .05, "slowblink", .6],
    ["Curious", 1.15, 1.25, 0, 0, 22, 1.25, 2.5, 5, .15, "tilt", .4],
    ["Sleepy", 1.0, 1.1, .5, 0, 5, .55, 4, 8, 0, "slowblink", .2],
    ["Focused", .9, 1.0, .3, .6, 26, .9, 3, 6, .05, "squint", .9],
    ["Kind", 1.05, 1.2, .15, -.5, 12, 1, 2.8, 6, .2, "smile", .4],
    ["Thoughtful", 1.0, 1.15, .2, 0, 10, .8, 3, 6, .1, "lookup", .6],
    ["Alert", 1.1, 1.3, 0, .2, 30, 1.3, 2, 4.5, .1, "dart", .8],
    ["Shy", .95, 1.2, .1, -.3, 14, 1, 2.2, 5, .25, "shy", .3],
    ["Content", 1.0, 1.1, .2, -.2, 9, .8, 3.5, 7, .1, "smile", .3],
    ["Patient", 1.0, 1.15, .25, 0, 7, .7, 4, 8, .05, "slowblink", .7],
    ["Bright", 1.2, 1.3, 0, 0, 20, 1.1, 2.2, 4.5, .35, "dbl", .2],
    ["Steady", .95, 1.1, .15, .1, 12, .9, 3, 6, .05, "none", 1],
    ["Amused", 1.0, 1.1, .2, -.2, 16, 1, 2.5, 5, .2, "smile", .3],
    ["Dreamy", 1.05, 1.2, .35, -.2, 6, .7, 3.5, 7, .05, "lookup", .2],
    ["Determined", .9, 1.0, .25, .7, 24, 1, 3, 6, .05, "squint", .9],
    ["Gentle", 1.0, 1.2, .2, -.4, 9, .9, 3, 6, .15, "slowblink", .4],
    ["Sceptical", 1.0, 1.1, .3, .4, 14, .9, 3, 6, .05, "oneeye", .8],
    ["Cheerful", 1.15, 1.25, 0, -.2, 20, 1.1, 2.3, 4.8, .3, "smile", .1],
    ["Quiet", .85, 1.1, .2, 0, 8, .7, 3.5, 7, .05, "none", .7],
    ["Wide awake", 1.3, 1.35, 0, 0, 26, 1.3, 4, 9, .05, "dart", .5],
    ["Relaxed", 1.0, 1.05, .4, -.1, 6, .7, 4, 8, .05, "slowblink", .1],
    ["Serious", .9, 1.0, .3, .5, 18, .9, 3.5, 7, 0, "none", 1],
    ["Warm", 1.05, 1.2, .1, -.4, 12, 1, 2.8, 6, .2, "smile", .3],
    ["Wondering", 1.1, 1.25, .05, -.1, 12, 1.1, 2.8, 6, .1, "lookup", .4],
]
WORK_MOTION = {"slowblink": "breathe", "none": "breathe", "squint": "breathe", "oneeye": "breathe", "tilt": "sway",
               "lookup": "sway", "shy": "sway", "smile": "bob", "dbl": "bob", "dart": "bob"}

# the sample fleet's names and teams, as MarkVectorsTests holds the glyphs'
NAMES = ["manager", "wren", "theo", "pax", "orla", "vps", "studio", "mini", "scout", "dev-lead", "web_dev", "worker-1",
         "worker-2", "support", "ops", "qa", "x", "alpha", "beta", "gamma", "delta", "nova", "iris", "juno", "atlas", "ada",
         "leo", "mia", "ivy", "sales-bot", "a1b2c3", "research", "billing", "design", "growth", "Manager"]
TEAMS = [["manager", "wren", "theo", "pax", "orla"],
         ["manager", "vps", "studio", "mini", "scout"],
         ["manager", "nova", "iris", "juno", "atlas", "ada", "leo", "mia", "ivy", "alpha", "beta", "gamma", "delta"],
         ["support", "ops", "qa", "x", "sales-bot", "research", "billing", "design", "growth", "worker-1", "worker-2",
          "dev-lead", "web_dev", "a1b2c3", "manager", "wren", "theo", "pax", "orla", "vps", "studio", "mini", "scout",
          "nova", "iris", "juno", "atlas"],
         ["manager", "manager", "wren"],
         # 48 agents (the reader's S7): agent-21 has no attempt with all three parts free and takes its first attempt
         # that shares the fewest (a port that takes the last one gives 22 of them other avatars), and each part starts
         # again once the team has used all of it
         ["agent-%d" % n for n in range(48)]]


# ---------------------------------------------------------------- the distance functions (unit box, y down)

def length(x, y):
    return math.sqrt(x * x + y * y)


def ellipse(x, y, a, b):
    return (length(x / a, y / b) - 1) * min(a, b)


def circle(x, y, cx, cy, r):
    return length(x - cx, y - cy) - r


def box(x, y, bx, by, r):
    qx, qy = abs(x) - bx + r, abs(y) - by + r
    return length(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - r


def super_ellipse(x, y, a, b, n):
    return (math.pow(math.pow(abs(x / a), n) + math.pow(abs(y / b), n), 1 / n) - 1) * min(a, b)


def smooth_min(a, b, k):
    q = max(k - abs(a - b), 0) / k
    return min(a, b) - q * q * k * 0.25


def smooth_max(a, b, k):
    return -smooth_min(-a, -b, k)


def polygon(x, y, v):
    d, sign, j = (x - v[0][0]) * (x - v[0][0]) + (y - v[0][1]) * (y - v[0][1]), 1.0, len(v) - 1
    for i in range(len(v)):
        ex, ey, wx, wy = v[j][0] - v[i][0], v[j][1] - v[i][1], x - v[i][0], y - v[i][1]
        t = min(max((wx * ex + wy * ey) / (ex * ex + ey * ey), 0), 1)
        bx, by = wx - ex * t, wy - ey * t
        d = min(d, bx * bx + by * by)
        c1, c2, c3 = y >= v[i][1], y < v[j][1], ex * wy > ey * wx
        if (c1 and c2 and c3) or (not c1 and not c2 and not c3):
            sign = -sign
        j = i
    return sign * math.sqrt(d)


def regular(n, radius, turn, inner=None):
    corners = n if inner is None else 2 * n
    out = []
    for index in range(corners):
        angle = turn + index * 2 * math.pi / corners
        r = inner if inner is not None and index % 2 == 1 else radius
        out.append((r * math.cos(angle), r * math.sin(angle)))
    return out


UP = -math.pi / 2
TRIANGLE, HEXAGON, DIAMOND = regular(3, .75, UP), regular(6, .8, UP), regular(4, .76, UP)
PENTAGON, STAR, ONIGIRI = regular(5, .8, UP), regular(5, .82, UP, .48), regular(3, .55, UP)
CONE = [(0, -.62), (.52, .85), (-.52, .85)]


def distance(shape, x, y, seed):
    if shape == "pebble": return super_ellipse(x, y, 1, .78, 3.2 if y > 0 else 2.3)
    if shape == "egg": return ellipse(x, y, .72 * (1 + .16 * y), 1)
    if shape == "bean":
        body = smooth_min(ellipse(x + .38, y + .02, .62, .55), ellipse(x - .4, y - .04, .6, .5), .35)
        return smooth_max(body, -circle(x, y, 0, -.8, .32), .12)
    if shape == "squircle": return super_ellipse(x, y, .88, .88, 4.5)
    if shape == "triangle": return polygon(x, y - .12, TRIANGLE) - .3
    if shape == "dome": return smooth_max(ellipse(x, y - .42, 1, 1), y - .42, .22)
    if shape == "capsule": return box(x, y, .52, 1, .52)
    if shape == "drop": return smooth_min(circle(x, y, 0, .28, .66), ellipse(x, y + .3, .26, .6), .45)
    if shape == "bun": return smooth_min(ellipse(x, y - .08, 1, .7), circle(x, y, 0, -.62, .28), .25)
    if shape == "hexagon": return polygon(x, y, HEXAGON) - .2
    if shape == "peanut": return smooth_min(circle(x, y, 0, -.42, .55), circle(x, y, 0, .42, .62), .3)
    if shape == "pear": return smooth_min(circle(x, y, 0, .36, .64), circle(x, y, 0, -.42, .38), .5)
    if shape == "lemon": return super_ellipse(x, y, 1, .6, 1.7)
    if shape == "loaf": return box(x, y, 1, .56, .42)
    if shape == "cone": return smooth_min(polygon(x, y - .05, CONE) - .32, box(x, y - .7, .8, .25, .2), .2)
    if shape == "gumdrop": return smooth_min(circle(x, y, 0, -.18, .62), box(x, y - .48, .86, .36, .3), .35)
    if shape == "diamond": return polygon(x, y, DIAMOND) - .24
    if shape == "barrel": return super_ellipse(x / (1 + .12 * (1 - y * y)), y, .72, 1, 3)
    if shape == "pentagon": return polygon(x, y + .05, PENTAGON) - .2
    if shape == "tower": return box(x, y, .6, .95, .38)
    if shape == "star": return polygon(x, y + .05, STAR) - .18
    if shape == "mochi": return super_ellipse(x, y - .12 * x * x if y > 0 else y, 1, .6, 2.4)
    if shape == "onigiri": return smooth_min(polygon(x, y - .1, ONIGIRI) - .45, box(x, y - .6, .75, .2, .2), .2)
    if shape == "clover":
        return smooth_min(smooth_min(circle(x, y, .42, 0, .5), circle(x, y, -.42, 0, .5), .15),
                          smooth_min(circle(x, y, 0, .42, .5), circle(x, y, 0, -.42, .5), .15), .15)
    if shape == "blob":
        angle = math.atan2(y, x)
        return length(x, y) - (.9 + .07 * math.sin(3 * angle + seed) + .05 * math.sin(5 * angle + 2 * seed))
    if shape == "bell": return smooth_min(ellipse(x, y + .1, .62, .8), box(x, y - .62, .92, .18, .18), .4)
    raise ValueError(shape)


def outline(shape, seed):
    """A ray from the centre for each point, from the top and clockwise on the screen: out in steps of 0.025 to the
    edge (at most 2.6), then 16 halvings of the last step."""
    points = []
    for index in range(POINTS):
        angle = -math.pi / 2 + index * 2 * math.pi / POINTS
        c, s, r = math.cos(angle), math.sin(angle), 0.0
        while r < 2.6 and distance(shape, r * c, r * s, seed) < 0:
            r += 0.025
        low, high = max(0, r - 0.025), r
        for _ in range(16):
            middle = (low + high) / 2
            if distance(shape, middle * c, middle * s, seed) < 0:
                low = middle
            else:
                high = middle
        points.append((low * c, low * s))
    return points


# ---------------------------------------------------------------- the set and the choice

def step_of(colours):
    """The colour's step of the set: the first of 3, 5, 7, 11 and 13 that shares no factor with the number of colours."""
    return next((k for k in (3, 5, 7, 11, 13) if math.gcd(k, colours) == 1), 1)


def avatar(index):
    """Avatar `index` of the set."""
    return {"shape": index % len(SHAPES), "tone": (index * step_of(len(PALETTE))) % len(PALETTE),
            "personality": (index * 7) % len(PERSONALITIES), "seed": 1 + index * 1.7}


def parts(shape, tone, personality):
    """An avatar of its three parts; its blob's seed from them alone."""
    return {"shape": shape, "tone": tone, "personality": personality,
            "seed": 1 + (shape + 26 * (tone + 64 * personality)) * 1.7}


def fnv(name, attempt=0):
    """FNV-1a (64 bits) of the UTF-8 of the prefix, the name in lower case and, from the second attempt, "#" and it."""
    value = 0xcbf29ce484222325
    for byte in (PREFIX + name.lower() + ("" if attempt == 0 else "#%d" % attempt)).encode("utf-8"):
        value = ((value ^ byte) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    return value


def of_name(name, attempt=0):
    """The hash modulo COUNT, read as shape (modulo 26), then colour, then personality."""
    combination = fnv(name, attempt) % COUNT
    return parts(combination % 26, (combination // 26) % len(PALETTE), combination // (26 * len(PALETTE)))


def team(names):
    """In the hub's order: each agent's first attempt whose shape, colour and personality no earlier agent has, else its
    first attempt that shares the fewest; each of the three starts again once the team has used all of it."""
    looks, shapes, tones, kinds = {}, set(), set(), set()
    for name in names:
        if name in looks:
            continue
        if len(shapes) == len(SHAPES): shapes = set()
        if len(tones) == len(PALETTE): tones = set()
        if len(kinds) == len(PERSONALITIES): kinds = set()
        best = None
        for attempt in range(ATTEMPTS):
            one = of_name(name, attempt)
            shared = (one["shape"] in shapes) + (one["tone"] in tones) + (one["personality"] in kinds)
            if best is None or shared < best[1]:
                best = (one, shared)
            if shared == 0:
                break
        one = best[0]
        looks[name] = one
        shapes.add(one["shape"]); tones.add(one["tone"]); kinds.add(one["personality"])
    return looks


def three(one):
    return [one["shape"], one["tone"], one["personality"]]


def mixed(hex_colour, other, share):
    value = int(hex_colour[1:], 16)
    parts = [value >> 16 & 0xFF, value >> 8 & 0xFF, value & 0xFF]
    return "#%02X%02X%02X" % tuple(int(round_half_away(p + (other - p) * share)) for p in parts)


def round_half_away(value):
    return math.floor(value + 0.5) if value >= 0 else -math.floor(-value + 0.5)


def figure(one, detail=False):
    """The avatar fitted into a square of side 1: bottom at 95%, centred, at most 88% wide and 84% high; every place
    from the anchor at the bottom centre (0.5, 0.95), y down."""
    shape = SHAPES[one["shape"]]
    raw = outline(shape[0], one["seed"])
    xs, ys = [p[0] for p in raw], [p[1] for p in raw]
    min_x, max_x, min_y, max_y = min(xs), max(xs), min(ys), max(ys)
    scale = min(0.88 / (max_x - min_x), 0.84 / (max_y - min_y))
    rest = [((x - (min_x + max_x) / 2) * scale, (y - max_y) * scale) for x, y in raw]
    width, height = (max_x - min_x) * scale, (max_y - min_y) * scale
    y = -height * (1 - shape[1])
    x = min(width * shape[2] * 0.86, height * 0.32)
    seats = []
    for side in (-1.0, 1.0):
        weights = [math.exp(-((px - side * x) ** 2 + (py - y) ** 2) / (height * height * 0.08)) for px, py in rest]
        total = sum(weights)
        seat = {"x": r6(side * x), "y": r6(y), "side": side}
        if detail:
            seat["weights"] = [r6(w / total) for w in weights]
        seats.append(seat)
    personality = PERSONALITIES[one["personality"]]
    more = {"mass": [r6(0.3 + 0.7 * min(max(-py / height, 0), 1)) for _, py in rest]} if detail else {}
    return dict(one, **more, shape_name=shape[0], colour=PALETTE[one["tone"]], top=mixed(PALETTE[one["tone"]], 255, 0.06),
                bottom=mixed(PALETTE[one["tone"]], 0, 0.12), personality_name=personality[0],
                work_motion=WORK_MOTION[personality[10]], seed=r6(one["seed"]),
                rest=[[r6(px), r6(py)] for px, py in rest],
                origin=[r6(-(min_x + max_x) / 2 * scale), r6(-max_y * scale)], width=r6(width), height=r6(height),
                eye=r6(math.sqrt(width * height) * 0.082), seats=seats)


def r6(value):
    rounded = round(value, 6)
    return 0.0 if rounded == 0 else rounded


def python(hub, vault, releases, autopublish):
    shapes = [{"name": name, "eyes": [height, apart],
               "outline": [[r6(x), r6(y)] for x, y in outline(name, 1.0)]} for name, height, apart in SHAPES]
    names = [{"name": name, "parts": three(of_name(name)), "next": [three(of_name(name, a)) for a in (1, 2, 3)]}
             for name in NAMES]
    teams = []
    for names_of_team in TEAMS:
        looks = team(names_of_team)
        seen = []
        for name in names_of_team:
            if name not in seen:
                seen.append(name)
        teams.append({"names": names_of_team, "parts": [three(looks[name]) for name in seen]})
    avatars = [dict(figure(avatar(index), detail=index < 8), index=index) for index in range(48)]
    avatars += [dict(figure(of_name(name)), name=name) for name in NAMES]
    document = {
        "about": "An agent's avatar as FleetMark gives it (Sources/FleetMark/AvatarLook.swift), from a port of its own "
                 "rules: each shape's outline (44 points cast from the centre of its unit box, from the top and "
                 "clockwise, y down; the blob's with the seed 1), the bold colours, the personalities, the choice of a "
                 "name's avatar and of a team's as [shape, colour, personality], and the first 48 avatars of the set "
                 "and those of the sample names fitted into a square of side 1, every place from the anchor at "
                 "(0.5, 0.95); the first 8 also with each outline point's mass and each eye's weights of the outline "
                 "points. Numbers keep 6 places.",
        "made_by": "app/vectors/makers/agent_avatars.py",
        "points": POINTS,
        "count": COUNT,
        "set": "avatar i of the set: shape i %% 26, colour (i * %d) %% %d, personality (i * 7) %% 24, blob seed 1 + i * 1.7"
               % (step_of(len(PALETTE)), len(PALETTE)),
        "parts_seed": "an avatar of its parts has the blob seed 1 + (shape + 26 * (colour + 64 * personality)) * 1.7",
        "choice": {"hash": "FNV-1a, 64 bits, offset 0xcbf29ce484222325, prime 0x100000001b3, of the UTF-8 of the text",
                   "text": PREFIX + "<the name in lower case>, then #<attempt> from attempt 1",
                   "parts": "c = the hash modulo count; shape c % 26, colour (c // 26) % colours, personality "
                            "c // (26 * colours)",
                   "team": "in the hub's order, each agent takes its first attempt (0 to %d) whose shape, colour and "
                           "personality no earlier agent has, else its first attempt that shares the fewest; each of "
                           "the three starts again once the team has used all of it" % (ATTEMPTS - 1)},
        "fit": {"anchor": [0.5, 0.95], "width": 0.88, "height": 0.84, "eye_base": 0.082, "small_eyes": [40, 1.2],
                "eye_light_from": 40, "grain_from": 48},
        "shapes": shapes,
        "palette": PALETTE,
        "gradient": {"top": "the colour mixed 0.06 to white", "bottom": "the colour mixed 0.12 to black"},
        "personalities": [dict(zip(FIELDS, row), work_motion=WORK_MOTION[row[10]]) for row in PERSONALITIES],
        "names": names,
        "teams": teams,
        "avatars": avatars,
    }
    return {"agent-avatars.json": document}
