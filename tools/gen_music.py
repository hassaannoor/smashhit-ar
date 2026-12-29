#!/usr/bin/env python3
"""Composes SmashAR's original soundtrack into Music/*.flac.

Futuristic space electronica, one seamless loop per file:

    title    vast, slowly opening supersaw pads                         F minor
    stage1   LOW ORBIT       120 BPM  gliding lead, rolling bass        F minor
    stage2   SAKURA NEBULA   132 BPM  broken two-step beat, glass bells G minor / B flat
    stage3   JADE AURORA     172 BPM  weightless drum and bass          D minor
    stage4   SATURN GATE     100 BPM  slow, heavy half-time             C minor
    stage5   VIOLET VOID     140 BPM  trance: off-beat bass, gated saws E minor
    stage6   WHITE DWARF     126 BPM  bright four-to-the-floor anthem   A minor / C
    danger   detuned drone, heartbeat, ticking pulse, siren (running out of balls)

Tails wrap round to the start, so every file loops without a seam. Needs numpy and ffmpeg.

    python3 tools/gen_music.py [name ...]
"""
import math
import os
import subprocess
import sys
from concurrent.futures import ProcessPoolExecutor

import numpy as np

SR = 44100
STEP = 5512                     # samples per 16th note -> 120 BPM
BARS = 16
BAR = STEP * 16
N = BAR * BARS
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Music")
rng = np.random.default_rng(1)


def tempo(bpm, bars=16):
    """Sets the length of everything that follows. Each file is rendered in its own process."""
    global STEP, BARS, BAR, N
    STEP = int(SR * 15 / bpm)
    BARS, BAR = bars, STEP * 16
    N = BAR * BARS


NAMES = {"C": 0, "Db": 1, "D": 2, "Eb": 3, "E": 4, "F": 5, "Gb": 6, "G": 7, "Ab": 8, "A": 9, "Bb": 10, "B": 11}


def hz(n):
    return 440 * 2 ** ((NAMES[n[:-1]] + 12 * (int(n[-1]) + 1) - 69) / 12)


def t(sec):
    return np.arange(int(sec * SR)) / SR


def filt(x, lo=None, hi=None, order=3):
    """Zero-phase circular filter; safe on a whole loop because it wraps like the loop does."""
    f = np.fft.rfftfreq(len(x), 1 / SR)
    g = np.ones_like(f)
    if hi:
        g /= np.sqrt(1 + (f / hi) ** (2 * order))
    if lo:
        g *= 1 - 1 / np.sqrt(1 + (f / lo) ** (2 * order))
    return np.fft.irfft(np.fft.rfft(x) * g, len(x))


def saw(f, n, phase=0.0):
    """Band-limited (PolyBLEP) sawtooth. f may be a number or a per-sample array."""
    dt = np.broadcast_to(np.asarray(f, float) / SR, (n,))
    p = (phase + np.cumsum(dt)) % 1.0
    y = 2 * p - 1
    a = p < dt
    u = p[a] / dt[a]
    y[a] -= u + u - u * u - 1
    b = p > 1 - dt
    u = (p[b] - 1) / dt[b]
    y[b] -= u * u + u + u + 1
    return y


def supersaw(f, n, spread=0.14, voices=7):
    """Returns (left, right): detuned saws fanned across the stereo field."""
    l, r = np.zeros(n), np.zeros(n)
    for v in range(voices):
        k = 2 * v / (voices - 1) - 1
        s = saw(f * 2 ** (k * spread / 12), n, rng.uniform())
        a = (k * 0.9 + 1) * math.pi / 4
        l += s * math.cos(a)
        r += s * math.sin(a)
    return l / math.sqrt(voices), r / math.sqrt(voices)


def pluck(f, sec, decay, close):
    """Filtered-saw pluck: each harmonic fades faster than the one below, like a closing filter."""
    tt = t(sec)
    out = np.zeros_like(tt)
    for k in range(1, int(min(40, 15000 / f)) + 1):
        out += np.sin(2 * math.pi * f * k * tt) / k * np.exp(-tt * k * close)
    return out * np.exp(-tt / decay) * np.minimum(1, (sec - tt) / 0.01) * np.minimum(1, tt / 0.001)


class Track:
    def __init__(self):
        self.x = np.zeros((2, N))

    def add(self, sig, step, gain=1.0, pan=0.0):
        a = (pan + 1) * math.pi / 4
        self.add2(sig * math.cos(a), sig * math.sin(a), step, gain)

    def add2(self, l, r, step, gain=1.0):
        i = (int(step * STEP) + np.arange(len(l))) % N
        np.add.at(self.x[0], i, l * gain)
        np.add.at(self.x[1], i, r * gain)

    def filter(self, lo=None, hi=None, order=3):
        self.x = np.stack([filt(c, lo, hi, order) for c in self.x])

    def echo(self, steps, feedback, wet, repeats=7):
        """Ping-pong delay that darkens as it repeats."""
        out, src = self.x.copy(), self.x
        for k in range(1, repeats + 1):
            src = np.stack([filt(c, 200, 6500 * 0.85 ** k, 1) for c in np.roll(src[::-1], int(steps * STEP), axis=1)])
            out += wet * feedback ** (k - 1) * src
        self.x = out

    def reverb(self, seconds, wet, lo=300, hi=8000, predelay=0.025):
        n, d = int(seconds * SR), int(predelay * SR)
        dry = self.x.copy()
        for ch in range(2):
            ir = np.zeros(N)
            tt = np.arange(n) / SR
            ir[d:d + n] = rng.standard_normal(n) * np.exp(-tt * 6.9 / seconds) * np.minimum(1, tt / 0.02)
            ir = filt(ir, lo, hi, 1)
            ir /= np.sqrt(np.sum(ir ** 2))
            y = np.fft.irfft(np.fft.rfft(dry[ch] * 0.75 + dry[1 - ch] * 0.25) * np.fft.rfft(ir), N)
            self.x[ch] += wet * y

    def pump(self, depth, release=0.16):
        """Sidechain: duck on every beat and swell back, the signature 'breathing' of the genre."""
        ph = (np.arange(N) % (STEP * 4)) / SR
        g = 1 - depth * np.exp(-(ph / release) ** 2)
        self.x *= g

    def level(self, rms_db, ceiling=0.85):
        """The finished stereo signal at a given loudness, softly limited."""
        x = self.x - self.x.mean(axis=1, keepdims=True)
        # Everything below 120 Hz in mono keeps the low end solid.
        low = np.stack([filt(c, None, 120, 2) for c in x])
        x = x - low + low.mean(axis=0)
        x *= 10 ** (rms_db / 20) / np.sqrt(np.mean(x ** 2))
        k = 0.65 * ceiling
        x = np.where(np.abs(x) > k, np.sign(x) * (k + (ceiling - k) * np.tanh((np.abs(x) - k) / (ceiling - k))), x)
        return x


def save(name, x):
    os.makedirs(OUT, exist_ok=True)
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "s16le", "-ar", str(SR), "-ac", "2", "-i", "-",
                    "-compression_level", "12", os.path.join(OUT, f"music_{name}.flac")],
                   input=(x.T * 32767).astype("<i2").tobytes(), check=True)


# ---------- Harmony: two bars per chord ----------

CHORDS = [
    ("F1", ["F3", "C4", "Eb4", "G4", "Ab4"]),     # Fm9
    ("Db1", ["Db3", "Ab3", "C4", "Eb4", "F4"]),   # Dbmaj9
    ("Ab1", ["Ab2", "Eb3", "Bb3", "C4", "G4"]),   # Abmaj9
    ("Eb1", ["Eb3", "Bb3", "F4", "G4", "Bb4"]),   # Eb add9
    ("F1", ["F3", "C4", "Eb4", "G4", "Ab4"]),
    ("Db1", ["Db3", "Ab3", "C4", "Eb4", "F4"]),
    ("Bb1", ["Bb2", "F3", "Ab3", "C4", "Db4"]),   # Bbm9
    ("C2", ["C3", "G3", "Bb3", "F4", "G4"]),      # C7sus4, pulling back to F minor
]


# ---------- Layers ----------

def pad():
    dark, bright, sub = Track(), Track(), Track()
    for i, (root, notes) in enumerate(CHORDS):
        n = BAR * 2 + int(1.6 * SR)
        tt = np.arange(n) / SR
        env = np.minimum(1, tt / 0.9) ** 1.5 * np.minimum(1, (n / SR - tt) / 1.6)
        for nm in notes:
            l, r = supersaw(hz(nm), n)
            dark.add2(l * env, r * env, i * 32, 0.2)
            bright.add2(l * env, r * env, i * 32, 0.2)
        sub.add(np.sin(2 * math.pi * hz(root) * 2 * tt) * env, i * 32, 0.5)
    dark.filter(110, 700)
    bright.filter(400, 5200, 2)
    # The filter breathes open and shut across the loop.
    lfo = 0.5 - 0.5 * np.cos(2 * math.pi * np.arange(N) / N * 2)
    tr = Track()
    tr.x = dark.x + bright.x * (0.10 + 0.5 * lfo)
    # Slow solar wind.
    for ch in range(2):
        wind = filt(rng.standard_normal(N), 900, 4500, 1)
        sweep = 0.5 - 0.5 * np.cos(2 * math.pi * (np.arange(N) / N * 4 + 0.25 * ch))
        tr.x[ch] += 0.035 * wind * sweep
    tr.reverb(6, 0.8)
    tr.x += sub.x * 0.6
    return tr.level(-21)


def lead_a():
    return glide(TUNE1).level(-22)


# (start step, length in steps, note)
TUNE1 = [(0, 12, "C5"), (12, 4, "Eb5"), (16, 14, "G5"), (32, 12, "F5"), (44, 4, "Eb5"), (48, 14, "C5"),
            (64, 12, "Eb5"), (76, 4, "G5"), (80, 14, "Bb5"), (96, 10, "G5"), (106, 6, "F5"), (112, 14, "Bb4"),
            (128, 12, "C5"), (140, 4, "Eb5"), (144, 14, "G5"), (160, 12, "Ab5"), (172, 4, "G5"), (176, 14, "F5"),
            (192, 12, "Db5"), (204, 4, "F5"), (208, 14, "C6"), (224, 12, "Bb5"), (236, 4, "G5"), (240, 14, "F5")]


def glide(tune, octave=0, cutoff=4800, wet=0.75):
    """One long, weightless voice sliding from note to note."""
    pitch, amp = np.zeros(N), np.zeros(N)
    pitch[:] = math.log2(hz(tune[-1][2]))
    for k, (s, d, nm) in enumerate(tune):
        end = tune[k + 1][0] if k + 1 < len(tune) else BARS * 16
        pitch[s * STEP:end * STEP] = math.log2(hz(nm))
        amp[s * STEP:(s + d) * STEP] = 1
    slide = np.exp(-np.arange(N) / (0.035 * SR))
    slide /= slide.sum()
    pitch = np.fft.irfft(np.fft.rfft(pitch) * np.fft.rfft(slide), N)
    k = np.hanning(int(0.12 * SR))
    ker = np.zeros(N); ker[:len(k)] = k / k.sum()
    amp = np.fft.irfft(np.fft.rfft(amp) * np.fft.rfft(ker), N)
    tt = np.arange(N) / SR
    f = 2 ** (pitch + octave + 0.10 / 12 * np.sin(2 * math.pi * 5.0 * tt))
    tr = Track()
    for det, pan in ((-0.07, -0.6), (0.07, 0.6), (0.0, 0.0)):
        tr.x += np.stack([math.cos((pan + 1) * math.pi / 4) * np.ones(N), math.sin((pan + 1) * math.pi / 4) * np.ones(N)]) \
            * saw(f * 2 ** (det / 12), N) * amp * 0.3
    tr.filter(250, cutoff, 2)
    tr.x += 0.35 * np.sin(2 * math.pi * np.cumsum(f) / SR) * amp
    tr.echo(3, 0.55, 0.4)
    tr.reverb(5, wet)
    return tr


def fm(f, sec, ratio, index, decay):
    tt = t(sec)
    m = np.sin(2 * math.pi * f * ratio * tt) * index * np.exp(-tt / (decay * 0.35))
    return np.sin(2 * math.pi * f * tt + m) * np.exp(-tt / decay) * np.minimum(1, tt / 0.002) * np.minimum(1, (sec - tt) / 0.02)


def kick():
    tt = t(0.42)
    body = np.sin(2 * math.pi * (46 * tt + 170 * 0.022 * (1 - np.exp(-tt / 0.022)))) * np.exp(-(tt / 0.2) ** 1.5)
    click = filt(rng.standard_normal(len(tt)), 2500) * np.exp(-tt / 0.003) * 0.25
    return np.tanh(1.8 * (body + click)) * np.minimum(1, (0.42 - tt) / 0.02)


def noise(tau, lo, sec, hi=None):
    tt = t(sec)
    return filt(rng.standard_normal(len(tt)), lo, hi) * np.exp(-tt / tau)


def drive():
    chords, seq, bass, drums, claps, fx = (Track() for _ in range(6))
    k = kick()
    for bar in range(BARS):
        root, notes = CHORDS[bar // 2]
        # Pumping supersaw chords
        n = BAR
        env = np.minimum(1, np.arange(n) / (0.01 * SR)) * np.minimum(1, (n - np.arange(n)) / (0.02 * SR))
        for nm in notes[1:]:
            l, r = supersaw(hz(nm), n, 0.18)
            chords.add2(l * env, r * env, bar * 16, 0.27)
        # Sequencer: opens up through each 8-bar half
        openness = (bar % 8) / 7
        for s in range(16):
            note = notes[[0, 2, 4, 1, 3, 2, 4, 3][(s * 3 + bar) % 8 if s % 2 else s // 2 % 8] % len(notes)]
            f = hz(note) * (2 if s % 3 else 4)
            seq.add(pluck(f, 0.32, 0.16, 16 - 12 * openness), bar * 16 + s, 0.38 + 0.14 * (s % 4 == 0), 0.7 * math.sin(s * 2.1))
        # Rolling bass in the gaps between kicks
        f0 = hz(root) * (2 if hz(root) < 50 else 1)
        for s in range(16):
            if s % 4 == 0:
                continue
            sec = STEP / SR * 0.95
            tt = t(sec)
            b = np.tanh(1.6 * (np.sin(2 * math.pi * f0 * tt) + 0.7 * pluck(f0 * (2 if s % 8 == 7 else 1), sec, 0.2, 5)))
            bass.add(b * np.minimum(1, tt / 0.003) * np.minimum(1, (sec - tt) / 0.012), bar * 16 + s, 0.5)
        for s in (0, 4, 8, 12):
            if not (bar % 8 == 7 and s == 12):
                drums.add(k, bar * 16 + s, 0.95)
        for s in (4, 12):
            for o in (0, 0.07, 0.14):
                claps.add(noise(0.05, 900, 0.25, 9000), bar * 16 + s + o, 0.42)
        for s in range(16):
            o = 0.12 if s % 2 else 0                        # slight swing
            drums.add(noise(0.016, 8000, 0.08), bar * 16 + s + o, 0.2 + 0.1 * rng.uniform(), 0.35 * (-1) ** s)
            if s % 4 == 2:
                drums.add(noise(0.055, 7000, 0.2), bar * 16 + s, 0.5, 0.1)
        for s in ((7, 10) if bar % 2 else (3, 14)):         # glassy percussion
            drums.add(fm(1400 if s % 2 else 1050, 0.12, 1.41, 2, 0.03), bar * 16 + s, 0.12, 0.6 * (-1) ** s)
    for half in (0, 128):                                   # riser into each half, then an impact
        n = 32 * STEP
        p = np.arange(n) / n
        hiss = rng.standard_normal(n)
        fx.add2(filt(hiss, 1500, 12000, 1) * p ** 3, filt(np.roll(hiss, 900), 1500, 12000, 1) * p ** 3, half + 96, 0.16)
        fx.add(np.sin(2 * math.pi * np.cumsum(220 * 2 ** (p * 2)) / SR) * p ** 3, half + 96, 0.07)
        fx.add(noise(0.7, 2500, 2.5), half, 0.24)
        tt = t(1.8)
        fx.add(np.sin(2 * math.pi * (38 * tt + 8 * (1 - np.exp(-tt / 0.08)))) * np.exp(-tt / 0.5), half, 0.45)
    chords.filter(220, 6500, 2)
    chords.reverb(2.5, 0.3)
    chords.pump(0.92, 0.17)
    seq.echo(3, 0.45, 0.35, 5)
    seq.reverb(2.5, 0.25)
    seq.pump(0.45)
    claps.reverb(1.6, 0.35, 600)
    fx.reverb(3, 0.5)
    mix = Track()
    mix.x = chords.x + seq.x + bass.x + drums.x + claps.x + fx.x
    return mix.level(-16.5)


def danger():
    tr, beats, tick = Track(), Track(), Track()
    whole = np.arange(N) / SR

    def cyc(f):                                             # whole cycles per loop: no seam
        return round(f * N / SR) * SR / N
    for f, g, pan in ((hz("F1"), 1, 0), (hz("F1") * 1.007, 1, -.7), (hz("F1") * 0.993, 1, .7), (hz("Gb2"), .45, -.4), (hz("C2"), .4, .4)):
        s = saw(cyc(f), N, rng.uniform())
        a = (pan + 1) * math.pi / 4
        tr.x += 0.3 * g * np.stack([s * math.cos(a), s * math.sin(a)])
    growl = 0.55 + 0.45 * np.sin(2 * math.pi * cyc(0.25) * whole)
    lo, hi = tr.x.copy(), tr.x.copy()
    tr.x = np.stack([filt(c, None, 220, 2) for c in lo]) + growl * np.stack([filt(c, 220, 2600, 2) for c in hi]) * 2.2
    tt = t(0.5)
    thump = np.tanh(2 * np.sin(2 * math.pi * (43 * tt + 90 * 0.03 * (1 - np.exp(-tt / 0.03)))) * np.exp(-tt / 0.13)) * np.minimum(1, (0.5 - tt) / 0.05)
    for s in range(0, 256, 8):
        beats.add(thump, s, 1.0)
        beats.add(thump, s + 1.6, 0.65)
    for s in range(256):
        tick.add(fm(hz("F5") if s % 4 else hz("C6"), 0.1, 1.0, 1.5, 0.03), s, 0.3 if s % 4 else 0.6, 0.6 * (-1) ** s)
    siren = Track()
    ph = (whole * SR / (STEP * 16)) % 1                     # one slow wail a bar
    f = hz("F4") * 2 ** (np.sin(math.pi * ph) ** 2 * 6 / 12)
    wail = saw(f, N) * np.sin(math.pi * ph) ** 2 * 0.5
    siren.x = np.stack([wail, np.roll(wail, 600)])
    siren.filter(350, 3500, 2)
    tick.echo(3, 0.4, 0.3, 4)
    siren.echo(4, 0.4, 0.3, 3)
    siren.reverb(3, 0.6)
    beats.reverb(1.5, 0.15, 60, 900)
    tr.x += beats.x + tick.x + siren.x
    return tr.level(-16.5)


# ---------- Stages 2 to 6: shared building blocks ----------

def bed(chords, bars_each=2, bright=0.35, wet=0.7):
    """Held supersaw chords, filtered dark with a slow swell."""
    lo, hi = Track(), Track()
    n = BAR * bars_each + int(1.2 * SR)
    tt = np.arange(n) / SR
    env = np.minimum(1, tt / 0.6) ** 1.5 * np.minimum(1, (n / SR - tt) / 1.2)
    for i in range(BARS // bars_each):
        for nm in chords[i % len(chords)][1]:
            l, r = supersaw(hz(nm), n)
            lo.add2(l * env, r * env, i * bars_each * 16, 0.2)
    hi.x = lo.x.copy()
    lo.filter(120, 750)
    hi.filter(450, 5000, 2)
    lfo = 0.5 - 0.5 * np.cos(2 * math.pi * np.arange(N) / N * 2)
    lo.x = lo.x + hi.x * bright * (0.3 + 0.7 * lfo)
    lo.reverb(5, wet)
    return lo


def snare(body=190, tail=0.11):
    tt = t(0.4)
    tone = np.sin(2 * math.pi * (body * tt + 60 * 0.012 * (1 - np.exp(-tt / 0.012)))) * np.exp(-tt / 0.06)
    return (0.7 * tone + 0.75 * noise(tail, 1200, 0.4, 10000)) * np.minimum(1, (0.4 - tt) / 0.03)


def beat(kicks, snares, hats, opens=(), swing=0.0, ghosts=(), body=190, tail=0.11):
    """Each of `kicks` and `snares` is a list of one-bar step lists, cycled bar by bar."""
    dry, wet = Track(), Track()
    k, sn = kick(), snare(body, tail)
    late = lambda s: s + (swing if s % 2 else 0)
    for bar in range(BARS):
        for s in kicks[bar % len(kicks)]:
            dry.add(k, bar * 16 + late(s), 0.95)
        for s in snares[bar % len(snares)]:
            wet.add(sn, bar * 16 + s, 0.6)
        for s in ghosts:
            wet.add(sn, bar * 16 + late(s), 0.12)
        for s in hats:
            dry.add(noise(0.016, 8000, 0.08), bar * 16 + late(s), 0.24 + 0.1 * rng.uniform() + 0.1 * (s % 4 == 2), 0.35 * (-1) ** s)
        for s in opens:
            dry.add(noise(0.06, 7000, 0.22), bar * 16 + s, 0.42, 0.12)
        if bar % 8 == 7:                                    # fill
            for m, s in enumerate((13, 14, 15)):
                wet.add(sn, bar * 16 + s, 0.25 + 0.12 * m)
    wet.reverb(1.4, 0.3, 500)
    dry.x += wet.x
    return dry


def low_root(name):
    f = hz(name)
    return f * 2 if f < 50 else f


def bassline(chords, steps, sec_steps=0.95, close=5, octave=(), bars_each=2):
    tr = Track()
    for bar in range(BARS):
        f0 = low_root(chords[bar // bars_each % len(chords)][0])
        for s in steps:
            f = f0 * (2 if s in octave else 1)
            sec = STEP / SR * sec_steps
            tt = t(sec)
            b = np.tanh(1.6 * (np.sin(2 * math.pi * f * tt) + 0.7 * pluck(f, sec, 0.3, close)))
            tr.add(b * np.minimum(1, tt / 0.003) * np.minimum(1, (sec - tt) / 0.012), bar * 16 + s, 0.5)
    return tr


def reese(chords, bars_each=2, hi=900):
    """Wide, slowly beating detuned bass with a solid sub underneath."""
    tr, sub = Track(), Track()
    n = BAR * bars_each
    tt = np.arange(n) / SR
    env = np.minimum(1, tt / 0.02) * np.minimum(1, (n / SR - tt) / 0.03)
    for i in range(BARS // bars_each):
        f = low_root(chords[i % len(chords)][0])
        l, r = supersaw(f * 2, n, 0.22, 5)
        tr.add2(l * env, r * env, i * bars_each * 16, 0.5)
        sub.add(np.sin(2 * math.pi * f * tt) * env, i * bars_each * 16, 0.42)
    tr.filter(140, hi, 2)
    wob = 0.6 + 0.4 * np.sin(2 * math.pi * np.arange(N) / (STEP * 8) - 0.5 * math.pi)
    tr.x = tr.x * wob + sub.x
    return tr


def arp(chords, order, octave=2, kind="pluck", every=1, gain=0.4, open_bars=8, echo=(3, 0.45, 0.4), bars_each=2):
    """Sequencer running through the chord notes, its filter opening over `open_bars`."""
    tr = Track()
    k = 0
    for bar in range(BARS):
        notes = chords[bar // bars_each % len(chords)][1]
        o = (bar % open_bars) / max(1, open_bars - 1)
        for s in range(0, 16, every):
            f = hz(notes[order[k % len(order)] % len(notes)]) * octave
            k += 1
            sig = pluck(f, 0.3, 0.15, 14 - 10 * o) if kind == "pluck" else fm(f, 0.7, 2.0, 0.7 + 0.9 * o, 0.22)
            tr.add(sig, bar * 16 + s, gain * (1.25 if s % 4 == 0 else 1), 0.7 * math.sin(k * 2.1))
    tr.echo(*echo, 5)
    tr.reverb(2.8, 0.3)
    return tr


def bells(tune, gain=0.55):
    tr = Track()
    for m, (s, d, nm) in enumerate(tune):
        sec = min(2.2, 0.5 + d * STEP / SR)
        tr.add(fm(hz(nm), sec, 2.0, 1.5, 0.45) + 0.35 * fm(hz(nm) * 2, sec, 3.5, 0.8, 0.3), s, gain, 0.35 * (-1) ** m)
    tr.echo(3, 0.5, 0.45)
    tr.reverb(4.5, 0.6)
    return tr


def risers(every=128, gain=1.0):
    tr = Track()
    for start in range(0, BARS * 16, every):
        n = 32 * STEP
        p = np.arange(n) / n
        hiss = rng.standard_normal(n)
        tr.add2(filt(hiss, 1500, 12000, 1) * p ** 3, filt(np.roll(hiss, 900), 1500, 12000, 1) * p ** 3, start + every - 32, 0.15)
        tr.add(noise(0.7, 2500, 2.5), start, 0.22)
        tt = t(1.8)
        tr.add(np.sin(2 * math.pi * (38 * tt + 8 * (1 - np.exp(-tt / 0.08)))) * np.exp(-tt / 0.5), start, 0.4)
    tr.reverb(3, 0.5)
    tr.x *= gain
    return tr


def rms(x):
    return np.sqrt(np.mean(x ** 2))


def blend(**parts):
    """Mixes parts by loudness: each value is (track, level in dB relative to the drums at 0)."""
    mix = Track()
    for tr, db in parts.values():
        mix.x += tr.x / rms(tr.x) * 10 ** (db / 20)
    return mix.level(LOUDNESS)


LOUDNESS = -17.5


# ---------- The files ----------

def title():
    return pad()


def stage1():
    parts = []
    for fn, gain in ((pad, 0.7), (lead_a, 0.8), (drive, 0.75)):
        seed(fn.__name__)
        parts.append(gain * fn())
    return sum(parts)


def stage2():
    tempo(132)
    ch = [("Eb1", ["Eb3", "Bb3", "D4", "F4", "G4"]), ("F1", ["F3", "C4", "F4", "G4", "A4"]),
          ("G1", ["G3", "D4", "F4", "A4", "Bb4"]), ("D1", ["D3", "A3", "C4", "F4", "A4"]),
          ("Eb1", ["Eb3", "Bb3", "D4", "F4", "G4"]), ("F1", ["F3", "C4", "F4", "G4", "A4"]),
          ("Bb1", ["Bb2", "F3", "C4", "D4", "F4"]), ("F1", ["F3", "C4", "F4", "G4", "A4"])]
    tune = [(0, 3, "D5"), (3, 3, "F5"), (6, 6, "G5"), (14, 2, "F5"), (16, 6, "D5"), (24, 4, "Bb4"),
            (32, 3, "C5"), (35, 3, "F5"), (38, 6, "A5"), (46, 2, "G5"), (48, 10, "F5"),
            (64, 3, "D5"), (67, 3, "F5"), (70, 6, "Bb5"), (78, 2, "A5"), (80, 6, "F5"), (88, 4, "D5"),
            (96, 3, "C5"), (99, 3, "F5"), (102, 6, "A5"), (112, 10, "C5"),
            (128, 3, "D5"), (131, 3, "F5"), (134, 6, "G5"), (142, 2, "F5"), (144, 6, "D5"), (152, 4, "G5"),
            (160, 3, "C5"), (163, 3, "F5"), (166, 6, "A5"), (174, 2, "G5"), (176, 10, "C6"),
            (192, 3, "D5"), (195, 3, "F5"), (198, 6, "C6"), (206, 2, "Bb5"), (208, 10, "F5"),
            (224, 3, "C5"), (227, 3, "G5"), (230, 6, "A5"), (240, 10, "C5")]
    pads = bed(ch, bright=0.5)
    pads.pump(0.35)
    return blend(drums=(beat([[0, 10], [0, 7, 10]], [[4, 12]], range(0, 16, 2), swing=0.32, ghosts=(7, 15), opens=(14,)), 0),
                 bass=(bassline(ch, (0, 3, 6, 10, 13), 1.9, 6), -3), pads=(pads, -5), bells=(bells(tune), -4),
                 arp=(arp(ch, (0, 2, 4, 3, 1, 4), 4, "fm", 2, 0.3), -13), fx=(risers(), -13))


def stage3():
    tempo(172, 32)
    ch = [("D1", ["D3", "A3", "C4", "E4", "F4"]), ("Bb1", ["Bb2", "F3", "A3", "C4", "D4"]),
          ("F1", ["F3", "C4", "E4", "G4", "A4"]), ("C2", ["C3", "G3", "D4", "E4", "A4"]),
          ("D1", ["D3", "A3", "C4", "E4", "F4"]), ("Bb1", ["Bb2", "F3", "A3", "C4", "D4"]),
          ("G1", ["G2", "D3", "F3", "A3", "Bb3"]), ("A1", ["A2", "E3", "G3", "D4", "E4"])]
    half = [(0, 24, "A4"), (24, 8, "C5"), (32, 24, "D5"), (56, 8, "C5"), (64, 24, "G4"), (88, 8, "A4"), (96, 28, "E5"),
            (128, 24, "F5"), (152, 8, "E5"), (160, 28, "D5"), (192, 24, "A4"), (216, 8, "D5"), (224, 28, "E5")]
    tune = half + [(s + 256, d, n) for s, d, n in half[:-3]] + [(448, 24, "F5"), (472, 8, "G5"), (480, 26, "A5")]
    pads = bed(ch, bright=0.45, wet=0.9)
    return blend(drums=(beat([[0, 10], [0, 10], [0, 10], [0, 7, 10]], [[4, 12]], range(0, 16, 2), ghosts=(7, 9, 15), body=210, tail=0.08), 0),
                 bass=(reese(ch, hi=600), -3), pads=(pads, -5), lead=(glide(tune, cutoff=3200, wet=1.0), -5),
                 arp=(arp(ch, (0, 3, 1, 4, 2, 3, 4, 1), 4, "pluck", 1, 0.3, 16), -9), fx=(risers(256), -13))


def stage4():
    tempo(100)
    ch = [("C2", ["C3", "G3", "Bb3", "D4", "Eb4"]), ("Ab1", ["Ab2", "Eb3", "G3", "C4", "Eb4"]),
          ("F1", ["F2", "C3", "Eb3", "G3", "Ab3"]), ("G1", ["G2", "D3", "F3", "C4", "D4"]),
          ("C2", ["C3", "G3", "Bb3", "D4", "Eb4"]), ("Bb1", ["Bb2", "F3", "Bb3", "C4", "D4"]),
          ("Ab1", ["Ab2", "Eb3", "G3", "C4", "Eb4"]), ("G1", ["G2", "D3", "F3", "C4", "D4"])]
    tune = [(0, 8, "C5"), (8, 4, "D5"), (12, 4, "Eb5"), (16, 14, "G5"), (32, 8, "Ab5"), (40, 4, "G5"), (44, 4, "Eb5"), (48, 14, "C5"),
            (64, 8, "F5"), (72, 4, "G5"), (76, 4, "Ab5"), (80, 14, "C6"), (96, 8, "Bb5"), (104, 8, "F5"), (112, 14, "D5"),
            (128, 8, "Eb5"), (136, 4, "F5"), (140, 4, "G5"), (144, 14, "Bb5"), (160, 8, "D5"), (168, 8, "F5"), (176, 14, "Bb5"),
            (192, 8, "C6"), (200, 8, "G5"), (208, 14, "Eb5"), (224, 8, "D5"), (232, 8, "G5"), (240, 14, "D5")]
    return blend(drums=(beat([[0, 7, 10], [0, 3, 10, 14]], [[8]], range(16), body=150, tail=0.18, opens=(6,)), 0),
                 bass=(reese(ch, hi=1300), -2), pads=(bed(ch, bright=0.3), -7), lead=(glide(tune, -1, 3600), -5),
                 arp=(arp(ch, (0, 1, 2, 4, 3, 2), 4, "fm", 1, 0.3), -9), fx=(risers(), -12))


def stage5():
    tempo(140)
    ch = [("E1", ["E3", "B3", "D4", "Gb4", "G4"]), ("C2", ["C3", "G3", "B3", "D4", "E4"]),
          ("G1", ["G2", "D3", "A3", "B3", "D4"]), ("D1", ["D3", "A3", "D4", "E4", "Gb4"]),
          ("E1", ["E3", "B3", "D4", "Gb4", "G4"]), ("C2", ["C3", "G3", "B3", "D4", "E4"]),
          ("A1", ["A2", "E3", "G3", "B3", "C4"]), ("B1", ["B2", "Gb3", "A3", "D4", "E4"])]
    gate = Track()                                          # chopped chords carry the tune
    for bar in range(BARS):
        notes = ch[bar // 2][1]
        for s, d in ((0, 2), (3, 2), (6, 1), (8, 2), (11, 2), (14, 1)):
            n = int(d * STEP * 0.9)
            env = np.minimum(1, np.arange(n) / 200) * np.minimum(1, (n - np.arange(n)) / 500)
            top = notes[(2, 3, 4, 3, 4, 2)[(s // 3 + bar) % 6]]
            for nm, g in ((notes[1], 0.16), (notes[2], 0.16), (notes[3], 0.16), (top, 0.3)):
                l, r = supersaw(hz(nm) * 2, n, 0.18)
                gate.add2(l * env, r * env, bar * 16 + s, g)
    gate.filter(300, 6000, 2)
    gate.echo(3, 0.45, 0.35, 5)
    gate.reverb(3, 0.4)
    gate.pump(0.5, 0.12)
    pads = bed(ch, bright=0.3)
    pads.pump(0.8, 0.13)
    return blend(drums=(beat([[0, 4, 8, 12]], [[4, 12]], range(16), opens=(2, 6, 10, 14), tail=0.07), 0),
                 bass=(bassline(ch, (2, 3, 6, 7, 10, 11, 14, 15), 0.95, 4, (3, 11)), -3), pads=(pads, -7),
                 gate=(gate, -4), arp=(arp(ch, (4, 2, 3, 1, 4, 3, 2, 0), 4, "pluck", 1, 0.34), -8), fx=(risers(), -12))


def stage6():
    tempo(126)
    ch = [("F1", ["F3", "C4", "E4", "G4", "A4"]), ("G1", ["G3", "D4", "E4", "A4", "B4"]),
          ("A1", ["A3", "E4", "G4", "B4", "C5"]), ("E1", ["E3", "B3", "D4", "G4", "B4"]),
          ("F1", ["F3", "C4", "E4", "G4", "A4"]), ("G1", ["G3", "D4", "E4", "A4", "B4"]),
          ("C2", ["C3", "G3", "D4", "E4", "G4"]), ("G1", ["G3", "D4", "E4", "A4", "B4"])]
    tune = [(0, 6, "C5"), (6, 6, "E5"), (12, 4, "G5"), (16, 14, "A5"), (32, 6, "B5"), (38, 6, "A5"), (44, 4, "G5"), (48, 14, "D5"),
            (64, 6, "E5"), (70, 6, "G5"), (76, 4, "B5"), (80, 14, "C6"), (96, 6, "B5"), (102, 6, "G5"), (108, 4, "D5"), (112, 14, "E5"),
            (128, 6, "C5"), (134, 6, "E5"), (140, 4, "A5"), (144, 14, "G5"), (160, 6, "B5"), (166, 6, "D6"), (172, 4, "B5"), (176, 14, "A5"),
            (192, 6, "G5"), (198, 6, "E5"), (204, 4, "D5"), (208, 14, "C5"), (224, 6, "D5"), (230, 6, "G5"), (236, 4, "A5"), (240, 14, "B5")]
    pads = bed(ch, bright=0.8)
    pads.pump(0.85, 0.16)
    return blend(drums=(beat([[0, 4, 8, 12]], [[4, 12]], (0, 2, 3, 6, 8, 10, 11, 14), opens=(2, 6, 10, 14), swing=0.1), 0),
                 bass=(bassline(ch, (0, 3, 6, 8, 11, 14), 1.6, 5, (6, 14)), -3), pads=(pads, -4),
                 lead=(glide(tune), -5), bells=(arp(ch, (0, 2, 4, 1, 3), 4, "fm", 1, 0.3), -9), fx=(risers(), -12))


def seed(name):
    global rng
    rng = np.random.default_rng(sum(map(ord, name)))


def run(name):
    # Seeds match the layer names of the first version, so the title and stage 1 sound the same.
    seed({"title": "pad"}.get(name, name))
    tempo(120)              # worker processes are reused, so never inherit the last file's tempo
    save(name, globals()[name]())
    return f"  music_{name}.flac  {N / SR:.1f}s"


FILES = ["title", "stage1", "stage2", "stage3", "stage4", "stage5", "stage6", "danger"]

if __name__ == "__main__":
    print("Rendering music into", os.path.normpath(OUT))
    with ProcessPoolExecutor(max_workers=4) as pool:
        for line in pool.map(run, sys.argv[1:] or FILES):
            print(line)
