#!/usr/bin/env python3
"""Synthesises SmashAR's sound effects into Sounds/*.wav (mono, 44.1 kHz, 16-bit).

Physically-informed synthesis: glass is modelled as clusters of inharmonic, fast-decaying
resonant modes excited by sharp noise transients; the steel ball as a clack + floor thud +
faint metallic ring. Several random variants of each sound are rendered so repeats never
sound identical. Drop a recorded WAV with the same name into Sounds/ to replace any of them.

    python3 tools/gen_sounds.py
"""
import math
import os
import wave

import numpy as np

SR = 44100
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Sounds")


# ---------- DSP helpers ----------

def biquad(x, kind, f, q=0.707):
    w = 2 * math.pi * f / SR
    cw, sw = math.cos(w), math.sin(w)
    al = sw / (2 * q)
    if kind == "lp":
        b = [(1 - cw) / 2, 1 - cw, (1 - cw) / 2]
    elif kind == "hp":
        b = [(1 + cw) / 2, -(1 + cw), (1 + cw) / 2]
    else:  # band-pass, 0 dB peak
        b = [al, 0.0, -al]
    a0, a1, a2 = 1 + al, -2 * cw, 1 - al
    b0, b1, b2 = b[0] / a0, b[1] / a0, b[2] / a0
    a1, a2 = a1 / a0, a2 / a0
    y = np.zeros_like(x)
    x1 = x2 = y1 = y2 = 0.0
    for i in range(len(x)):
        xi = x[i]
        yi = b0 * xi + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        y[i] = yi
        x2, x1, y2, y1 = x1, xi, y1, yi
    return y


def tvec(dur):
    return np.arange(int(dur * SR)) / SR


def place(buf, sig, at):
    i = int(at * SR)
    if i >= len(buf):
        return
    n = min(len(sig), len(buf) - i)
    buf[i:i + n] += sig[:n]


def modes(rng, dur, f_lo, f_hi, n, decay, tilt=0.35):
    """Inharmonic glass resonances: higher modes decay faster."""
    t = tvec(dur)
    out = np.zeros_like(t)
    for _ in range(n):
        f = math.exp(rng.uniform(math.log(f_lo), math.log(f_hi)))
        a = rng.uniform(0.35, 1.0) * (f_lo / f) ** tilt
        tau = decay * rng.uniform(0.5, 1.6) * (3000 / f) ** 0.7
        beat = 1 + rng.uniform(-0.002, 0.002)  # slightly detuned twin mode -> shimmer
        ph = rng.uniform(0, 2 * math.pi)
        env = np.exp(-t / tau)
        out += a * env * (np.sin(2 * math.pi * f * t + ph) + 0.5 * np.sin(2 * math.pi * f * beat * t + ph))
    return out * (1 - np.exp(-t / 0.0002))


def click(rng, dur, tau, hp=2000):
    t = tvec(dur)
    n = rng.standard_normal(len(t)) * np.exp(-t / tau)
    return biquad(n, "hp", hp)


def micro_impact(rng, f_lo=2500, f_hi=12000, size=1.0):
    """One fragment chipping off / striking: a tick plus a few ringing modes."""
    dur = 0.3
    s = modes(rng, dur, f_lo, f_hi, rng.integers(3, 7), rng.uniform(0.03, 0.11) * size)
    s *= 0.6 / (np.max(np.abs(s)) + 1e-9)
    s += 0.5 * click(rng, dur, rng.uniform(0.0004, 0.0012))
    return s


def finish(x, peak=0.89, drive=1.0, fade=0.02):
    if drive != 1.0:
        x = np.tanh(x * drive) / math.tanh(drive)
    x = x - np.mean(x)
    n = int(fade * SR)
    if n:
        x[-n:] *= np.linspace(1, 0, n)
    return x * (peak / (np.max(np.abs(x)) + 1e-9))


def write(name, x):
    os.makedirs(OUT, exist_ok=True)
    pcm = (np.clip(x, -1, 1) * 32767).astype("<i2")
    with wave.open(os.path.join(OUT, name + ".wav"), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(pcm.tobytes())
    print(f"  {name}.wav  {len(x) / SR:.2f}s")


# ---------- Sounds ----------

def shatter(seed, heavy=False):
    rng = np.random.default_rng(seed)
    dur = 1.5 if heavy else 1.25
    out = np.zeros(int(dur * SR))
    t = tvec(0.25)
    # 1. The crack: an extremely sharp broadband transient.
    noise = rng.standard_normal(len(t))
    crack = biquad(noise * np.exp(-t / 0.004), "hp", 1500)
    crack += 0.6 * biquad(noise * np.exp(-t / 0.007), "bp", 3200, 0.8)
    place(out, 1.3 * crack, 0)
    # 2. Crunch: granular fracturing as cracks race through the glass.
    t2 = tvec(0.3)
    gate = (rng.random(len(t2)) < 0.06).astype(float)
    gate = np.convolve(gate, np.hanning(40), "same")
    crunch = biquad(rng.standard_normal(len(t2)) * gate * np.exp(-t2 / 0.05), "bp", 4500, 0.5)
    place(out, 0.9 * crunch / (np.max(np.abs(crunch)) + 1e-9), 0.001)
    # 3. Body thump of the slab letting go.
    tb = tvec(0.3)
    body = np.sin(2 * math.pi * (150 - 50 * tb / 0.3) * tb) * np.exp(-tb / 0.045)
    body += 0.6 * biquad(rng.standard_normal(len(tb)) * np.exp(-tb / 0.03), "lp", 500)
    place(out, (0.9 if heavy else 0.45) * body, 0)
    # 4. Cascade of fragments separating and ringing, dense at first then thinning out.
    n = 140 if heavy else 110
    for _ in range(n):
        at = rng.uniform(0, 0.05) if rng.random() < 0.45 else min(rng.gamma(1.3, 0.12), dur - 0.32)
        amp = rng.uniform(0.12, 0.55) * math.exp(-at / 0.45)
        size = rng.uniform(0.6, 1.4)
        place(out, amp * micro_impact(rng, size=size), at)
    # 5. Bright air: shimmering high-frequency hiss decaying with the cascade.
    ta = tvec(dur)
    air = biquad(rng.standard_normal(len(ta)), "hp", 7000) * np.exp(-ta / 0.25) * 0.12
    out += air
    if heavy:
        tb = tvec(0.8)
        boom = np.sin(2 * math.pi * (70 - 25 * tb) * tb) * np.exp(-tb / 0.16)
        boom += 0.8 * biquad(rng.standard_normal(len(tb)) * np.exp(-tb / 0.09), "lp", 220)
        place(out, 1.6 * boom, 0)
    return finish(out, drive=1.6 if heavy else 1.25)


def tink(seed):
    """A small shard landing on the floor, with one or two little rebounds."""
    rng = np.random.default_rng(seed)
    out = np.zeros(int(0.45 * SR))
    place(out, micro_impact(rng, 2800, 11000, size=rng.uniform(0.8, 1.5)), 0)
    at, amp = 0.0, 1.0
    for _ in range(rng.integers(0, 3)):
        at += rng.uniform(0.03, 0.09)
        amp *= rng.uniform(0.25, 0.45)
        place(out, amp * micro_impact(rng, 3000, 11000, size=0.7), at)
    return finish(out, peak=0.8)


def ball_bounce(seed):
    """Steel ball on a hard floor: sharp clack, floor thud, faint metallic ring."""
    rng = np.random.default_rng(seed)
    dur = 0.35
    t = tvec(dur)
    noise = rng.standard_normal(len(t))
    clack = biquad(noise * np.exp(-t / 0.0009), "bp", rng.uniform(2200, 3000), 1.2)
    clack += 0.5 * biquad(noise * np.exp(-t / 0.0006), "bp", rng.uniform(5500, 7000), 1.5)
    f0 = rng.uniform(140, 175)
    thud = np.sin(2 * math.pi * (f0 - 60 * t) * t) * np.exp(-t / 0.022)
    thud += 0.6 * biquad(noise * np.exp(-t / 0.012), "lp", 380)
    ring = np.zeros_like(t)
    for f in (4200, 7300, 9800, 12600):
        f *= rng.uniform(0.95, 1.05)
        ring += rng.uniform(0.5, 1) * np.sin(2 * math.pi * f * t) * np.exp(-t / rng.uniform(0.03, 0.08))
    x = 1.3 * clack / (np.max(np.abs(clack)) + 1e-9) + 0.9 * thud + 0.07 * ring
    return finish(x, drive=1.3)


def whoosh(seed):
    """Ball leaving the hand: band-passed air sweeping up then down."""
    rng = np.random.default_rng(seed)
    dur = 0.38
    n = int(dur * SR)
    noise = rng.standard_normal(n)
    out = np.zeros(n)
    block = 128
    x1 = x2 = y1 = y2 = 0.0
    for s in range(0, n, block):
        p = s / n
        fc = 500 + 2200 * math.sin(math.pi * min(1, p * 1.3)) ** 2
        w = 2 * math.pi * fc / SR
        al = math.sin(w) / (2 * 1.4)
        a0 = 1 + al
        b0, b2, a1, a2 = al / a0, -al / a0, -2 * math.cos(w) / a0, (1 - al) / a0
        for i in range(s, min(s + block, n)):
            xi = noise[i]
            yi = b0 * xi + b2 * x2 - a1 * y1 - a2 * y2
            out[i] = yi
            x2, x1, y2, y1 = x1, xi, y1, yi
    t = tvec(dur)[:n]
    env = np.sin(np.pi * np.clip(t / 0.09, 0, 0.5)) * np.exp(-np.clip(t - 0.045, 0, None) / 0.09)
    return finish(out * env, peak=0.7)


def bell(rng, f, dur, amp=1.0):
    t = tvec(dur)
    x = np.zeros_like(t)
    for r, a, tau in ((1, 1, 1.1), (2.76, 0.45, 0.55), (5.40, 0.22, 0.28), (8.93, 0.1, 0.14)):
        ff = f * r * rng.uniform(0.998, 1.002)
        x += a * (np.sin(2 * math.pi * ff * t) + 0.4 * np.sin(2 * math.pi * ff * 1.0015 * t)) * np.exp(-t / tau)
    x *= 1 - np.exp(-t / 0.0015)
    return amp * (x + 0.4 * click(rng, dur, 0.0008, 3000))


def bonus():
    rng = np.random.default_rng(11)
    out = np.zeros(int(1.8 * SR))
    for i, f in enumerate((1318.5, 1661.2, 1975.5, 2637.0)):
        place(out, bell(rng, f, 1.5, 1 - i * 0.12), i * 0.065)
    return finish(out, peak=0.75)


def multiplier():
    rng = np.random.default_rng(23)
    out = np.zeros(int(1.6 * SR))
    notes = (1046.5, 1318.5, 1568.0, 2093.0, 2637.0)
    for i, f in enumerate(notes):
        place(out, bell(rng, f, 1.3, 0.7 + 0.3 * (i == len(notes) - 1)), i * 0.05)
    return finish(out, peak=0.75)


def alarm():
    """Low-ball warning: two clipped, clashing electronic tones."""
    t = tvec(0.42)
    x = np.zeros_like(t)
    for at, f in ((0.0, 740.0), (0.15, 698.5)):
        u = t - at
        on = (u >= 0) & (u < 0.12)
        tone = sum(np.sin(2 * math.pi * f * h * u) / h for h in (1, 3, 5, 7))
        x += on * tone * np.minimum(1, np.clip(u, 0, None) / 0.003) * np.minimum(1, np.clip(0.12 - u, 0, None) / 0.02)
    return finish(x, peak=0.7)


def stage():
    """New stage: a rising sweep opening into a wide bell chord."""
    rng = np.random.default_rng(41)
    out = np.zeros(int(2.6 * SR))
    t = tvec(0.6)
    sweep = np.sin(2 * math.pi * (180 * t + 700 * t ** 2)) * (t / 0.6) ** 2 * np.minimum(1, (0.6 - t) / 0.03)
    place(out, 0.7 * sweep, 0)
    for i, f in enumerate((587.3, 880.0, 1174.7, 1396.9, 1760.0)):
        place(out, bell(rng, f, 1.9, 0.8), 0.58 + i * 0.03)
    return finish(out, peak=0.8)


def note(f, sec, harmonics, tau, bend=0.0, vib=0.0):
    """Clean synth note with soft edges. bend: semitones fallen by the end; vib: vibrato depth."""
    t = tvec(sec)
    p = t / sec
    fr = f * 2 ** ((-bend * p ** 1.5 + vib * np.sin(2 * math.pi * 5.5 * t) * np.minimum(1, t / 0.25)) / 12)
    ph = 2 * math.pi * np.cumsum(fr) / SR
    x = sum(g * np.sin(k * ph) for k, g in harmonics)
    return x * np.exp(-t / tau) * np.minimum(1, t / 0.006) * np.minimum(1, (sec - t) / 0.06)


SOFT_SQUARE = [(1, 1.0), (3, 0.26), (5, 0.10), (7, 0.04)]
BRASSY = [(1, 1.0), (2, 0.55), (3, 0.32), (4, 0.16), (5, 0.08)]
ROUND = [(1, 1.0), (2, 0.18), (3, 0.05)]


def game_over(style):
    """Classic game-over jingle: a short falling tune that slows down. No noise, no distortion."""
    out = np.zeros(int(3.2 * SR))
    if style == "arcade":       # stepping down, then a low final note
        tune = [(0.00, 698.5, 0.16), (0.17, 587.3, 0.16), (0.34, 523.3, 0.16), (0.53, 415.3, 0.22),
                (0.78, 392.0, 0.28), (1.12, 349.2, 1.3)]
        for i, (at, f, sec) in enumerate(tune):
            last = i == len(tune) - 1
            place(out, note(f, sec, SOFT_SQUARE, 0.55 if last else 0.3, vib=0.25 if last else 0), at)
            place(out, 0.5 * note(f / 2, sec, ROUND, 0.6 if last else 0.3), at)
        echo, gain = 0.17, 0.22
    elif style == "wah":        # wah, wah, wah, waaah
        for at, f, sec, bend, vib in ((0.0, 466.2, 0.34, 0.5, 0), (0.38, 440.0, 0.34, 0.5, 0),
                                      (0.76, 415.3, 0.34, 0.5, 0), (1.14, 392.0, 1.4, 2.0, 0.5)):
            place(out, note(f, sec, BRASSY, 1.2, bend, vib), at)
            place(out, 0.4 * note(f / 2, sec, ROUND, 1.2, bend, vib), at)
        echo, gain = 0.19, 0.12
    else:                       # space: soft falling chime over a warm chord
        for at, f, sec in ((0.0, 1046.5, 0.9), (0.24, 830.6, 0.9), (0.48, 698.5, 0.9), (0.76, 523.3, 1.0), (1.1, 349.2, 1.6)):
            place(out, note(f, sec, ROUND, 0.45), at)
        for f in (174.6, 261.6, 415.3):
            place(out, 0.35 * note(f, 1.9, ROUND, 0.8), 1.1)
        echo, gain = 0.24, 0.35
    for k in range(1, 5):
        d = int(echo * k * SR)
        out[d:] += gain ** k * out[:-d]
    return finish(biquad(out, "lp", 4500), peak=0.6, fade=0.5)


if __name__ == "__main__":
    print("Rendering sounds into", os.path.normpath(OUT))
    for i in range(4):
        write(f"shatter_{i + 1}", shatter(100 + i))
    for i in range(2):
        write(f"crash_{i + 1}", shatter(200 + i, heavy=True))
    for i in range(8):
        write(f"tink_{i + 1}", tink(300 + i))
    for i in range(4):
        write(f"bounce_{i + 1}", ball_bounce(400 + i))
    for i in range(3):
        write(f"throw_{i + 1}", whoosh(500 + i))
    write("bonus_1", bonus())
    write("multiplier_1", multiplier())
    write("alarm_1", alarm())
    write("stage_1", stage())
    write("gameover_1", game_over("arcade"))      # other styles: "wah", "space"
