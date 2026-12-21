#!/usr/bin/env python3
"""Renderiza animações de exercícios (boneco de perfil) a partir de poses.json.

Uso: python tool/exercise_anim/render.py [--only "Nome"]... [--group costas]

Mundo em metros, y para cima, chão em y=0, o boneco olha para +x quando em pé.
Ângulos em graus: dir(a) = (sin a, -cos a) → 0 = para baixo, 90 = para frente
(+x), 180 = para cima, 270 = para trás. Veja README.md.
"""
from __future__ import annotations

import argparse
import copy
import json
import math
import re
import sys
import unicodedata
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
POSES = HERE / "poses.json"
RESEARCH = ROOT / "reference" / "exercicios" / "pesquisa.json"
SEED = ROOT / "assets" / "seed" / "exercises.json"
OUT_DIR = ROOT / "assets" / "exercises"
CONTACT = HERE / "out" / "contact.png"

# --- estilo -----------------------------------------------------------------
SIZE = 320
SS = 3  # supersampling
FPS = 20
BG = (0x25, 0x26, 0x2A)
BODY = (0xE8, 0xE1, 0xE6)
BODY_FAR = (0x8E, 0x87, 0x90)
EQUIP = (0xA9, 0xA1, 0xA8)
EQUIP_FAR = (0x74, 0x6E, 0x74)
PLATE_FILL = (0x34, 0x35, 0x3A)
HL = (0xF2, 0xB3, 0xDC)
HL_FAR = (0x9C, 0x74, 0x8E)
MARGIN = 22  # px na saída
MAX_SCALE = 135.0  # px por metro na saída (boneco em pé ~ 240 px)

# --- esqueleto (metros) ------------------------------------------------------
TORSO = 0.50  # quadril → ombro
NECK = 0.07
HEAD_C = 0.12  # topo do pescoço → centro da cabeça
HEAD_R = 0.105
UPPER_ARM = 0.30
FOREARM = 0.31  # cotovelo → pegada
THIGH = 0.45
SHIN = 0.45  # joelho → tornozelo
LEG = THIGH + SHIN
FOOT = 0.17  # tornozelo → ponta do pé (tornozelo a ~8 cm do chão)
FOOT_FRONT = 0.07  # pé visto de frente
FOOT_REL = 65.0  # pé em relação à canela quando não especificado
FOOT_FLAT = 65.0  # ângulo absoluto do pé apoiado no chão
W_TORSO = 0.13
W_LIMB = 0.062
W_NECK = 0.06
DEPTH = (-0.03, 0.0)  # perfil: deslocamento dos membros do lado afastado
SHOULDER_HALF = 0.18  # vista de frente: meia largura dos ombros
HIP_HALF = 0.09

# Músculo → trechos destacados: (segmento, t0, t1, lado) com lado +1 frente, -1 costas.
MUSCLES = {
    "peito": [("torso", 0.55, 0.92, 1)],
    "costas": [("torso", 0.35, 0.95, -1)],
    "lombar": [("torso", 0.05, 0.45, -1)],
    "abdomen": [("torso", 0.08, 0.6, 1)],
    "gluteos": [("torso", 0.0, 0.18, -1), ("thigh", 0.0, 0.35, 0), ("hips", 0.0, 1.0, 0)],
    "quadriceps": [("thigh", 0.08, 0.95, 0)],
    "posteriores": [("thigh", 0.08, 0.95, 0)],
    "panturrilhas": [("shin", 0.05, 0.6, 0)],
    "biceps": [("upper_arm", 0.12, 0.95, 0)],
    "triceps": [("upper_arm", 0.12, 0.95, 0)],
    "ombros": [("upper_arm", 0.0, 0.4, 0)],
    "antebraco": [("forearm", 0.05, 0.8, 0)],
}
MUSCLES["panturrilha"] = MUSCLES["panturrilhas"]


# --- matemática ---------------------------------------------------------------
def d(a: float) -> tuple[float, float]:
    r = math.radians(a)
    return (math.sin(r), -math.cos(r))


def ang(v: tuple[float, float]) -> float:
    return math.degrees(math.atan2(v[0], -v[1]))


def add(p, v, k=1.0):
    return (p[0] + v[0] * k, p[1] + v[1] * k)


def sub(a, b):
    return (a[0] - b[0], a[1] - b[1])


def norm(v):
    n = math.hypot(*v) or 1.0
    return (v[0] / n, v[1] / n)


def dot(a, b):
    return a[0] * b[0] + a[1] * b[1]


def mix(c1, c2, f):
    return tuple(round(a + (b - a) * f) for a, b in zip(c1, c2))


def wrap(a: float) -> float:
    return (a + 180.0) % 360.0 - 180.0


def ik2(root, target, l1, l2, knee: bool):
    """IK de 2 ossos. Cotovelo dobra para frente (rel ≥ 0); joelho para trás
    (rel ≤ 0); passe knee invertido para a outra solução ("flip").
    Retorna (meio, fim, erro) — erro = quanto faltou para alcançar o alvo."""
    v = sub(target, root)
    dist = math.hypot(*v)
    miss = max(0.0, dist - (l1 + l2))
    dc = min(max(dist, abs(l1 - l2) + 1e-4), l1 + l2 - 1e-6)
    phi = ang(v) if dist > 1e-9 else 0.0
    alpha = math.degrees(math.acos(max(-1.0, min(1.0, (l1 * l1 + dc * dc - l2 * l2) / (2 * l1 * dc)))))
    end = add(root, d(phi), dc)
    for up in (phi + alpha, phi - alpha):
        mid = add(root, d(up), l1)
        rel = wrap(ang(sub(end, mid)) - up)
        if (rel <= 1e-6) if knee else (rel >= -1e-6):
            return mid, end, miss
    return add(root, d(phi + alpha), l1), end, miss


# --- interpolação -------------------------------------------------------------
def lerp(a, b, f):
    if isinstance(a, (int, float)) and isinstance(b, (int, float)) and not isinstance(a, bool):
        return a + (b - a) * f
    if isinstance(a, list) and isinstance(b, list) and len(a) == len(b):
        return [lerp(x, y, f) for x, y in zip(a, b)]
    if isinstance(a, dict) and isinstance(b, dict):
        return {k: lerp(a[k], b[k], f) if k in a and k in b else (a.get(k) if k in a else b[k])
                for k in {**a, **b}}
    return a if f < 0.5 else b


def merge(base: dict, kf: dict) -> dict:
    out = copy.deepcopy(base)
    for k, v in kf.items():
        if k == "props" and isinstance(v, dict):
            out.setdefault("props", {})
            for pid, pv in v.items():
                cur = out["props"].get(pid)
                out["props"][pid] = {**cur, **pv} if isinstance(cur, dict) and isinstance(pv, dict) else pv
        else:
            out[k] = copy.deepcopy(v)  # membros são atômicos
    return out


def ease(u: float) -> float:
    return (1 - math.cos(math.pi * u)) / 2


def pose_at(spec: dict, p: float) -> dict:
    """p em [0,1] ao longo dos keyframes (início → fim)."""
    base = spec.get("base", {})
    kfs = [merge(base, k) for k in spec["keyframes"]]
    if len(kfs) == 1:
        return kfs[0]
    ts = [k.get("t", i / (len(kfs) - 1)) for i, k in enumerate(spec["keyframes"])]
    for i in range(len(kfs) - 1):
        if p <= ts[i + 1] or i == len(kfs) - 2:
            span = ts[i + 1] - ts[i]
            f = 0.0 if span <= 0 else min(max((p - ts[i]) / span, 0.0), 1.0)
            a, b = align_limbs(spec, kfs[i], kfs[i + 1])
            return lerp(a, b, f)
    return kfs[-1]


LIMBS = ("arm", "leg", "arm_far", "leg_far")


def limb_spec(pose: dict, limb: str) -> dict:
    return pose.get(limb) or pose.get(limb.removesuffix("_far")) or {"angles": [0, 0]}


def align_limbs(spec: dict, a: dict, b: dict) -> tuple[dict, dict]:
    """Membro em modos diferentes nos dois keyframes (ângulos × alvo): converte
    o lado com alvo em ângulos, para interpolar sem salto nem mistura de campos."""
    a, b = copy.deepcopy(a), copy.deepcopy(b)
    for limb in LIMBS:
        sa, sb = limb_spec(a, limb), limb_spec(b, limb)
        if ("target" in sa) == ("target" in sb):
            if limb in a or limb in b:  # far herdado de um lado só: torna explícito
                a.setdefault(limb, copy.deepcopy(sa))
                b.setdefault(limb, copy.deepcopy(sb))
            continue
        for pose, s in ((a, sa), (b, sb)):
            pose[limb] = solved_angles(spec, pose, limb) if "target" in s else copy.deepcopy(s)
        la, lb = a[limb], b[limb]
        conv, other = (la, lb) if "target" in sa else (lb, la)
        conv["angles"] = [o + wrap(c - o) for c, o in zip(conv["angles"], other["angles"])]
        if not limb.startswith("arm") and "foot" not in other:
            pose = b if other is lb else a
            other["foot"] = solved_angles(spec, pose, limb)["foot"]
            other["foot"] = conv["foot"] + wrap(other["foot"] - conv["foot"])
    return a, b


def solved_angles(spec: dict, pose: dict, limb: str) -> dict:
    sk = Skeleton(pose, spec.get("props", []), spec.get("view", "side"))
    arm = limb.startswith("arm")
    sfx = "_far" if limb.endswith("_far") else ""
    root = sk.joint(("shoulder" if arm else "hip") + sfx)
    mid = sk.joint(("elbow" if arm else "knee") + sfx)
    end = sk.joint(("hand" if arm else "ankle") + sfx)
    upper, lower = ang(sub(mid, root)), ang(sub(end, mid))
    a1 = wrap(upper - (sk.torso - 180))
    a2 = wrap(lower - upper) if arm else wrap(upper - lower)
    if sfx and sk.view == "front":
        a1, a2 = -a1, -a2
    s = limb_spec(pose, limb)
    out = {"angles": [a1, a2]}
    if "scale" in s:
        out["scale"] = s["scale"]
    if not arm:  # preserva o pé como ângulo absoluto
        toe = sk.joint("toe" + sfx)
        out["foot"] = ang(sub(toe, end))
    return out


def is_iso(spec: dict) -> bool:
    return len(spec["keyframes"]) == 1


def frame_states(spec: dict) -> list[tuple[dict, float]]:
    """(pose, pulso) por quadro. Movimento: pausa, vai (ease), pausa, volta.
    Isométrico (1 keyframe): respiração leve + pulso no destaque."""
    iso = is_iso(spec)
    dur = float(spec.get("duration", 2.4 if iso else 2.0))
    n = max(2, round(dur * FPS))
    out = []
    if iso:
        for i in range(n):
            pose = pose_at(spec, 0.0)
            pose["_breath"] = float(spec.get("breath", 0.9)) * math.sin(2 * math.pi * i / n)
            out.append((pose, 0.5 - 0.5 * math.cos(2 * math.pi * i / n)))
        return out
    if spec.get("cycle"):  # ciclo contínuo (cardio): percorre os keyframes sem pausa nem volta
        return [(pose_at(spec, i / n), 1.0) for i in range(n)]
    hold = float(spec.get("hold", 0.1))
    move = (1 - 2 * hold) / 2
    for i in range(n):
        u = i / n
        if u < hold:
            p = 0.0
        elif u < hold + move:
            p = ease((u - hold) / move)
        elif u < 2 * hold + move:
            p = 1.0
        else:
            p = 1 - ease((u - 2 * hold - move) / move)
        out.append((pose_at(spec, p), 1.0))
    return out


# --- resolução da pose --------------------------------------------------------
class Skeleton:
    """Resolve juntas e props sob demanda (props presos a juntas, membros
    mirando props), detectando ciclos.

    Raiz: "hip" + "torso"; ou fixe uma articulação e o resto se resolve:
    "shoulder" + "torso" (ombro fixo); "hip" + "shoulder" (ombro fixo, tronco
    aponta do quadril para ele); "line_from" (tornozelo) + "shoulder" (corpo reto
    do tornozelo em direção ao ombro: prancha, flexão)."""

    LIMB_JOINTS = {"elbow": "arm", "hand": "arm", "knee": "leg", "ankle": "leg", "toe": "leg"}

    def __init__(self, pose: dict, props: list[dict], view: str):
        self.pose = pose
        self.view = view
        self.props = {p["id"]: p for p in props}
        self.pts: dict[str, tuple[float, float]] = {}
        self.busy: set[str] = set()
        self.misses: dict[str, float] = {}
        tl = TORSO * float(pose.get("torso_scale", 1.0))
        sh = pose.get("shoulder")
        if "line_from" in pose:
            a = tuple(pose["line_from"])
            u = norm(sub(tuple(sh), a))
            t = ang(u)
            hip = add(a, u, LEG * float(pose.get("leg_scale", 1.0)))
        elif sh is not None and "hip" in pose:
            t = ang(sub(tuple(sh), tuple(pose["hip"])))
            hip = add(tuple(sh), d(t), -tl)
        elif sh is not None:
            t = float(pose.get("torso", 180))
            hip = add(tuple(sh), d(t), -tl)
        else:
            t = float(pose.get("torso", 180))
            hip = tuple(pose.get("hip", [0.0, 0.95]))
        breath = float(pose.get("_breath", 0.0))
        if breath:  # gira o tronco em torno do quadril (ou do ombro, se ele estiver fixo)
            if sh is not None and "line_from" not in pose:
                hip = add(tuple(sh), d(t + breath), -tl)
            t += breath
        self.torso = t
        self.up = d(t)
        self.front = d(t - 90)
        shoulder = add(hip, self.up, tl)
        self.pts["spine_hip"] = hip
        self.pts["spine_shoulder"] = shoulder
        self.pts["neck"] = add(shoulder, self.up, NECK)
        self.pts["head"] = add(self.pts["neck"], d(t + float(pose.get("head", 0))), HEAD_C)
        if view == "front":
            f = self.front
            self.pts["shoulder"] = add(shoulder, f, SHOULDER_HALF)
            self.pts["shoulder_far"] = add(shoulder, f, -SHOULDER_HALF)
            self.pts["hip"] = add(hip, f, HIP_HALF)
            self.pts["hip_far"] = add(hip, f, -HIP_HALF)
        else:
            self.pts["shoulder"] = shoulder
            self.pts["hip"] = hip
            self.pts["hip_far"] = add(hip, DEPTH)
            self.pts["shoulder_far"] = add(shoulder, DEPTH)

    def far_point(self, p):
        """Ponto do lado próximo → equivalente no lado afastado."""
        if self.view == "front":  # espelha no eixo da coluna
            k = dot(sub(p, self.pts["spine_hip"]), self.front)
            return add(p, self.front, -2 * k)
        return add(p, DEPTH)

    def prop_param(self, pid: str) -> dict:
        p = dict(self.props[pid])
        over = self.pose.get("props", {}).get(pid)
        if isinstance(over, dict):
            p.update(over)
        elif over is not None:
            p["at"] = over
        return p

    def ref(self, r, offset=None, far=False) -> tuple[float, float]:
        """Ponto: [x,y], nome de junta (offset no referencial do tronco:
        [frente, cima]) ou id de prop (offset no mundo). far=True devolve o
        equivalente do lado afastado (junta_far / ponto espelhado ou deslocado)."""
        if isinstance(r, list):
            base = (float(r[0]), float(r[1]))
            base = add(base, offset) if offset else base
            return self.far_point(base) if far else base
        if r in self.props:
            base = self.prop_point(r)
            base = add(base, offset) if offset else base
            return self.far_point(base) if far else base
        name = r + "_far" if far and not r.endswith("_far") and r not in ("neck", "head") else r
        base = self.joint(name)
        if offset:
            fwd = -offset[0] if far and self.view == "front" else offset[0]
            base = add(add(base, self.front, fwd), self.up, offset[1])
        return base

    def prop_point(self, pid: str) -> tuple[float, float]:
        key = "prop:" + pid
        if key in self.pts:
            return self.pts[key]
        if key in self.busy:
            raise ValueError(f"ciclo de referência envolvendo prop '{pid}'")
        self.busy.add(key)
        p = self.prop_param(pid)
        self.pts[key] = self.attach(p)
        self.busy.discard(key)
        return self.pts[key]

    SEGMENTS = {"shin": ("knee", "ankle"), "thigh": ("hip", "knee"),
                "forearm": ("elbow", "hand"), "upper_arm": ("shoulder", "elbow")}

    def attach(self, p: dict, far: bool = False) -> tuple[float, float]:
        """Posição de um prop. Com "frame": "shin"/"thigh"/"forearm"/"upper_arm",
        o offset é [frente do segmento, ao longo do segmento] (ex.: rolo na canela)."""
        seg = p.get("frame")
        if not seg:
            return self.ref(p.get("at", [0.0, 0.0]), p.get("offset"), far=far)
        sfx = "_far" if far else ""
        a, b = (self.joint(j + sfx) for j in self.SEGMENTS[seg])
        v = norm(sub(b, a))
        off = p.get("offset", [0.0, 0.0])
        base = self.ref(p.get("at", self.SEGMENTS[seg][1]), None, far=far)
        return add(add(base, (-v[1], v[0]), off[0]), v, off[1])

    def joint(self, name: str) -> tuple[float, float]:
        if name in self.pts:
            return self.pts[name]
        base = name.removesuffix("_far")
        if base not in self.LIMB_JOINTS:
            raise ValueError(f"junta desconhecida: {name}")
        limb = self.LIMB_JOINTS[base] + ("_far" if name.endswith("_far") else "")
        if limb in self.busy:
            raise ValueError(f"ciclo de referência no membro '{limb}'")
        self.busy.add(limb)
        self.solve_limb(limb)
        self.busy.discard(limb)
        return self.pts[name]

    def solve_limb(self, limb: str):
        far = limb.endswith("_far")
        kind = limb.removesuffix("_far")
        sfx = "_far" if far else ""
        inherited = far and limb not in self.pose
        spec = self.pose.get(limb) or self.pose.get(kind) or {"angles": [0, 0]}
        arm = kind == "arm"
        mirror = far and self.view == "front"
        root = self.pts[("shoulder" if arm else "hip") + sfx]
        l1, l2 = (UPPER_ARM, FOREARM) if arm else (THIGH, SHIN)
        if "scale" in spec:  # escorço: membro saindo do plano (ex.: cotovelos abertos no supino)
            l1, l2 = l1 * spec["scale"][0], l2 * spec["scale"][1]
        if "target" in spec:
            tg = spec["target"]
            joint_ref = isinstance(tg, str) and tg not in self.props and tg not in ("neck", "head")
            if inherited or (far and joint_ref):
                tgt = self.ref(tg, spec.get("offset"), far=True)
            else:
                tgt = self.ref(tg, spec.get("offset"))
            knee = arm == bool(spec.get("flip"))
            if mirror:
                knee = not knee
            mid, end, miss = ik2(root, tgt, l1, l2, knee=knee)
            if miss > 0.01:
                self.misses[limb] = max(self.misses.get(limb, 0.0), miss)
        else:
            a1, a2 = spec["angles"]
            if mirror:
                a1, a2 = -a1, -a2
            upper = self.torso - 180 + a1
            lower = upper + (a2 if arm else -a2)
            mid = add(root, d(upper), l1)
            end = add(mid, d(lower), l2)
        if arm:
            self.pts["elbow" + sfx] = mid
            self.pts["hand" + sfx] = end
            return
        self.pts["knee" + sfx] = mid
        self.pts["ankle" + sfx] = end
        shin = ang(sub(end, mid))
        if self.view == "front":
            fa = float(spec["foot"]) if "foot" in spec else shin + (-90 if mirror else 90)
            self.pts["toe" + sfx] = add(end, d(fa), FOOT_FRONT)
            return
        if "foot" in spec:
            fa = float(spec["foot"])
        elif "target" in spec and not spec.get("foot_rel"):
            fa = FOOT_FLAT
        else:
            fa = shin + FOOT_REL
        self.pts["toe" + sfx] = add(end, d(fa), FOOT)


# --- primitivas de desenho (coordenadas do mundo) ----------------------------
def line(pts, w, color):
    return ("line", [tuple(p) for p in pts], w, color)


def circle(c, r, fill=None, outline=None, w=0.0):
    return ("circle", tuple(c), r, fill, outline, w)


def seg_part(a, b, t0, t1, shift=(0.0, 0.0)):
    return [add(add(a, sub(b, a), t0), shift), add(add(a, sub(b, a), t1), shift)]


DEFAULT_LAYER = {"dumbbell": "near", "kettlebell": "near", "grip": "near", "band": "near",
                 "roller": "near", "ball": "near", "loop": "near"}


def build_scene(spec: dict, pose: dict, pulse: float = 1.0):
    view = spec.get("view", "side")
    sk = Skeleton(pose, spec.get("props", []), view)
    layers = {"back": [], "far": [], "near": []}
    for pr in spec.get("props", []):
        layer = pr.get("layer") or DEFAULT_LAYER.get(pr["type"], "back")
        draw_prop(sk, pr["id"], "near" if layer == "front" else layer, layers, pair=bool(pr.get("pair")))

    muscle = MUSCLES.get(spec.get("highlight", ""), [])
    hl_near = mix(mix(BODY, HL, 0.35), HL, pulse)
    hl_far = mix(mix(BODY_FAR, HL_FAR, 0.35), HL_FAR, pulse)
    hw = 0.85 + 0.15 * pulse

    def limb_shapes(sfx: str, color, hl_color):
        sh, el, ha = sk.joint("shoulder" + sfx), sk.joint("elbow" + sfx), sk.joint("hand" + sfx)
        hp, kn, an, to = (sk.joint(j + sfx) for j in ("hip", "knee", "ankle", "toe"))
        legs = [line([hp, kn, an], W_LIMB, color), line([an, to], W_LIMB * 0.85, color)]
        arms = [line([sh, el, ha], W_LIMB, color), circle(ha, W_LIMB * 0.62, fill=color)]
        segs = {"upper_arm": (sh, el), "forearm": (el, ha), "thigh": (hp, kn), "shin": (kn, an)}
        for seg, t0, t1, _side in muscle:
            if seg in segs:
                a, b = segs[seg]
                (arms if seg in ("upper_arm", "forearm") else legs).append(
                    line(seg_part(a, b, t0, t1), W_LIMB * 0.92 * hw, hl_color))
        return legs, arms

    far_leg, far_arm = limb_shapes("_far", BODY_FAR, hl_far)
    near_leg, near_arm = limb_shapes("", BODY, hl_near)

    hip, shoulder, neck, head = (sk.pts[k] for k in ("spine_hip", "spine_shoulder", "neck", "head"))
    torso = [line([hip, shoulder], W_TORSO, BODY)]
    if view == "front":
        torso += [line([sk.pts["shoulder_far"], sk.pts["shoulder"]], W_LIMB * 1.1, BODY),
                  line([sk.pts["hip_far"], sk.pts["hip"]], W_LIMB * 1.3, BODY)]
    for seg, t0, t1, side in muscle:
        if seg == "torso":
            k = 0.0 if view == "front" else side * W_TORSO * 0.22
            shift = (sk.front[0] * k, sk.front[1] * k)
            torso.append(line(seg_part(hip, shoulder, t0, t1, shift), W_TORSO * 0.55 * hw, hl_near))
        elif seg == "hips" and view == "front":  # vista de frente: glúteo na faixa do quadril
            torso.append(line([sk.pts["hip_far"], sk.pts["hip"]], W_LIMB * 1.3 * hw, hl_near))
    head_shapes = [line([shoulder, neck, head], W_NECK, BODY), circle(head, HEAD_R, fill=BODY)]
    # fundo, props afastados, membros afastados, tronco, membros próximos, props próximos, cabeça
    if spec.get("far_arm_front"):  # braço afastado por cima (ex.: mão que puxa o braço cruzado)
        shapes = (layers["back"] + layers["far"] + far_leg + torso + near_leg + near_arm + far_arm
                  + layers["near"] + head_shapes)
    else:
        shapes = (layers["back"] + layers["far"] + far_leg + far_arm + torso + near_leg + near_arm
                  + layers["near"] + head_shapes)
    return shapes, sk


def draw_prop(sk: Skeleton, pid: str, layer: str, layers: dict, pair: bool):
    p = sk.prop_param(pid)
    t = p["type"]
    col = EQUIP_FAR if layer == "far" else EQUIP
    w = 0.035
    out = layers[layer]

    if t == "floor":
        out.append(("hline", float(p.get("y", 0.0)), col, 0.025))
        return
    if t in ("pad", "rod"):  # pad: assento/encosto/banco; rod: haste/trilho/parede
        pts = [sk.ref(q) for q in p["points"]]
        th = float(p.get("thickness", 0.08 if t == "pad" else 0.03))
        for lx in p.get("legs", []):  # x dos pés até o chão
            y = min(q[1] for q in pts)
            out.append(line([(lx, y), (lx, float(p.get("floor", 0.0)))], w, col))
        out.append(line(pts, th, col))
        return
    if t == "barbell":  # anilha afastada atrás do corpo, próxima (aro) na frente
        pos = sk.prop_point(pid)
        r = float(p.get("r", 0.2))
        layers["far"].append(circle(sk.far_point(pos), r, fill=PLATE_FILL, outline=EQUIP_FAR, w=w))
        layers["near"].append(circle(pos, r, outline=EQUIP, w=w))
        layers["near"].append(circle(pos, max(0.02, r * 0.16), fill=EQUIP))
        return
    if t == "pulley":  # roldana fixa + cabo até 'to'
        pos = sk.prop_point(pid)
        to = sk.ref(p["to"], p.get("to_offset"))
        mount = p.get("mount", [0.0, 0.25])
        out += [line([pos, add(pos, mount)], w, col), line([pos, to], 0.014, col),
                circle(pos, 0.055, fill=PLATE_FILL, outline=col, w=w * 0.8)]
        return
    if t == "pullup_bar":
        pos = sk.prop_point(pid)
        # barra horizontal vista de perfil = seção circular, presa por trave em L
        # (braço horizontal até o suporte, depois sobe); "mount": [dx, dy]
        dx, dy = p.get("mount", [-0.4, 0.45])
        corner = add(pos, (dx, 0.0))
        out.append(line([pos, corner, add(corner, (0.0, dy))], w, col))
        layers["near"].append(circle(pos, 0.045, outline=col, w=w * 0.8))  # aro sobre a mão: pegada fechada
        return
    if t == "point":  # âncora invisível (ponta de corda, ponto de fixação animado)
        return
    if t == "rope":  # corda em arco: mão → ponta (at) → mão afastada, curvas para lados opostos
        apex = sk.prop_point(pid)
        bulge = float(p.get("bulge", 0.3))
        pts = []
        for a, b, sgn in ((sk.ref(p.get("from", "hand")), apex, 1), (apex, sk.ref(p.get("to", "hand_far")), -1)):
            v = sub(b, a)
            c = add(add(a, v, 0.5), (-v[1] * sgn, v[0] * sgn), bulge)
            pts += [add(add(a, sub(c, a), 2 * k * (1 - k)), sub(b, a), k * k) for k in (i / 12 for i in range(13))]
        out.append(line(pts, float(p.get("thickness", 0.014)), col))
        return
    if t == "ball":  # bola medicinal, roda abdominal, volante
        pos = sk.prop_point(pid)
        r = float(p.get("r", 0.11))
        out += [circle(pos, r, fill=PLATE_FILL, outline=col, w=w), circle(pos, max(0.015, r * 0.18), fill=col)]
        return
    if t == "loop":  # mini band em volta das coxas (perfil)
        pos = sk.prop_point(pid)
        out.append(circle(pos, float(p.get("r", 0.06)), outline=HL_FAR, w=0.022))
        return
    if t == "parallel_bars":
        pos = sk.prop_point(pid)
        out += [line([pos, (pos[0], 0.0)], w, col), circle(pos, 0.035, fill=col)]
        return
    if t == "platform":  # plataforma (leg press): segmento girado
        pos = sk.prop_point(pid)
        v = d(float(p.get("angle", 0.0)))
        half = float(p.get("len", 0.5)) / 2
        for rail in p.get("rails", []):  # trilho: [ângulo, comprimento] a partir do centro
            out.append(line([pos, add(pos, d(rail[0]), rail[1])], w * 0.8, col))
        out.append(line([add(pos, v, -half), add(pos, v, half)], 0.06, col))
        return

    # props que podem existir aos pares (um por mão/pé): "pair": true
    for far, lay in [(False, layer)] + ([(True, "far")] if pair else []):
        c = EQUIP_FAR if lay == "far" else EQUIP
        dst = layers[lay]
        pos = sk.attach(p, far=far)
        if t == "dumbbell":
            dst += [circle(pos, float(p.get("r", 0.075)), fill=PLATE_FILL, outline=c, w=w),
                    circle(pos, 0.022, fill=c)]
        elif t == "kettlebell":
            r = float(p.get("r", 0.09))
            dst += [line([add(pos, (-0.05, -0.06)), pos, add(pos, (0.05, -0.06))], w, c),
                    circle(add(pos, (0, -r - 0.05)), r, fill=PLATE_FILL, outline=c, w=w)]
        elif t == "grip":  # barra/puxador/manopla vista de lado
            dst.append(circle(pos, float(p.get("r", 0.03)), fill=c))
        elif t == "roller":  # rolo acolchoado (extensora, flexora) ou apoio de ombro
            dst.append(circle(pos, float(p.get("r", 0.06)), outline=c, w=w))
        elif t == "band":
            to = sk.ref(p["to"], p.get("to_offset"), far=far)
            dst.append(line([pos, to], 0.018, HL_FAR if not far else mix(HL_FAR, BG, 0.4)))
        else:
            raise ValueError(f"prop desconhecido: {t}")


# --- rasterização --------------------------------------------------------------
def shapes_bbox(shapes):
    xs, ys = [], []
    for s in shapes:
        if s[0] == "line":
            for q in s[1]:
                xs += [q[0] - s[2] / 2, q[0] + s[2] / 2]
                ys += [q[1] - s[2] / 2, q[1] + s[2] / 2]
        elif s[0] == "circle":
            xs += [s[1][0] - s[2], s[1][0] + s[2]]
            ys += [s[1][1] - s[2], s[1][1] + s[2]]
        elif s[0] == "hline":
            ys += [s[1] - 0.02]
    return xs, ys


def make_view(all_shapes, max_scale: float = MAX_SCALE):
    xs, ys = [], []
    for sh in all_shapes:
        a, b = shapes_bbox(sh)
        xs += a
        ys += b
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    avail = SIZE - 2 * MARGIN
    scale = min(max_scale, avail / max(x1 - x0, 1e-3), avail / max(y1 - y0, 1e-3))
    return scale, (x0 + x1) / 2, (y0 + y1) / 2


def rasterize(shapes, view) -> Image.Image:
    scale, cx, cy = view
    S = SIZE * SS
    k = scale * SS
    img = Image.new("RGB", (S, S), BG)
    dr = ImageDraw.Draw(img)

    def tp(q):
        return ((q[0] - cx) * k + S / 2, S / 2 - (q[1] - cy) * k)

    for s in shapes:
        if s[0] == "hline":
            y = tp((0, s[1]))[1]
            dr.line([(0, y), (S, y)], fill=s[2], width=max(1, round(s[3] * k)))
        elif s[0] == "line":
            pts = [tp(q) for q in s[1]]
            wpx = max(1, round(s[2] * k))
            dr.line(pts, fill=s[3], width=wpx, joint="curve")
            r = wpx / 2
            for x, y in (pts[0], pts[-1]):
                dr.ellipse([x - r, y - r, x + r, y + r], fill=s[3])
        elif s[0] == "circle":
            x, y = tp(s[1])
            r = s[2] * k
            ow = max(1, round(s[5] * k)) if s[4] else 0
            dr.ellipse([x - r, y - r, x + r, y + r], fill=s[3], outline=s[4], width=ow)
    return img.resize((SIZE, SIZE), Image.LANCZOS)


# --- pipeline ------------------------------------------------------------------
def slugify(name: str) -> str:
    s = unicodedata.normalize("NFKD", name).encode("ascii", "ignore").decode()
    return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")


def catalog() -> dict[str, dict]:
    """Exercícios conhecidos (pesquisa.json, senão o seed) por nome."""
    src = RESEARCH if RESEARCH.exists() else SEED
    return {e["name"]: e for e in json.loads(src.read_text(encoding="utf-8"))["exercises"]}


def render_exercise(name: str, spec: dict):
    scenes, warn = [], {}
    for pose, pulse in frame_states(spec):
        shapes, sk = build_scene(spec, pose, pulse)
        scenes.append(shapes)
        for limb, m in sk.misses.items():
            warn[limb] = max(warn.get(limb, 0.0), m)
    view = make_view(scenes, MAX_SCALE * float(spec.get("zoom", 1.0)))
    frames = [rasterize(s, view) for s in scenes]
    for limb, m in warn.items():
        print(f"  aviso: {name}: '{limb}' não alcança o alvo (falta {m * 100:.1f} cm)")
    return frames


def save_webp(frames, path: Path):
    path.parent.mkdir(parents=True, exist_ok=True)
    frames[0].save(path, save_all=True, append_images=frames[1:], duration=round(1000 / FPS),
                   loop=0, lossless=False, quality=80, method=6, minimize_size=True)


def wrap_label(text: str, font, width: float) -> list[str]:
    """Quebra o rótulo em até 2 linhas que caibam em `width` px (reticências se sobrar)."""
    lines, cur = [], ""
    for word in text.split():
        trial = f"{cur} {word}".strip()
        if cur and font.getlength(trial) > width:
            lines.append(cur)
            cur = word
        else:
            cur = trial
    lines.append(cur)
    if len(lines) > 2:
        lines = [lines[0], " ".join(lines[1:])]
    while font.getlength(lines[-1]) > width and len(lines[-1]) > 2:
        lines[-1] = lines[-1][:-2].rstrip() + "…"
    return lines


def contact_sheet(items, path: Path):
    cols, cell, label = 6, 180, 36
    rows = (len(items) + cols - 1) // cols
    sheet = Image.new("RGB", (cols * cell, rows * (cell + label)), (0x18, 0x18, 0x1B))
    try:
        font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 11)
    except OSError:
        font = ImageFont.load_default()
    dr = ImageDraw.Draw(sheet)
    for i, (name, frames) in enumerate(items):
        x, y = (i % cols) * cell, (i // cols) * (cell + label)
        sheet.paste(frames[len(frames) // 2].resize((cell, cell), Image.LANCZOS), (x, y))
        for j, ln in enumerate(wrap_label(name, font, cell - 10)):
            dr.text((x + 5, y + cell + 4 + j * 14), ln, fill=BODY, font=font)
    path.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(path)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--only", action="append", default=[], help="nome exato do exercício (repetível)")
    ap.add_argument("--group", help="só o grupo muscular principal (ex.: costas), conforme pesquisa.json")
    ap.add_argument("--new", action="store_true", help='só os marcados "novo" em pesquisa.json')
    args = ap.parse_args(argv)
    poses = json.loads(POSES.read_text(encoding="utf-8"))
    poses = {k: v for k, v in poses.items() if not k.startswith("_")}
    cat = catalog()
    unknown = [n for n in args.only if n not in poses]
    if unknown:
        sys.exit(f"sem pose para: {', '.join(unknown)}")
    names = [n for n in poses if (not args.only or n in args.only)
             and (not args.group or cat.get(n, {}).get("primary") == args.group)
             and (not args.new or cat.get(n, {}).get("novo"))]
    items, sizes = [], []
    for name in names:
        spec = dict(poses[name])
        spec.setdefault("highlight", cat.get(name, {}).get("primary", ""))
        frames = render_exercise(name, spec)
        items.append((name, frames))
        out = OUT_DIR / f"{slugify(name)}.webp"
        save_webp(frames, out)
        kb = out.stat().st_size / 1024
        sizes.append(kb)
        print(f"{out.relative_to(ROOT)}  {len(frames)} quadros  {kb:.1f} KB" + ("  ⚠ > 120 KB" if kb > 120 else ""))
    if items:
        contact_sheet(items, CONTACT)
        print(f"{len(items)} gerados · média {sum(sizes) / len(sizes):.1f} KB · folha: {CONTACT.relative_to(ROOT)}")
    missing = [n for n in cat if n not in poses]
    if missing and not args.only and not args.group and not args.new:
        print(f"sem pose ({len(missing)}): {', '.join(missing)}")


if __name__ == "__main__":
    main()
