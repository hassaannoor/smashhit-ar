#!/usr/bin/env python3
"""Composes SmashAR's original soundtrack into Music/*.flac.

Futuristic space electronica: one 16-bar loop (120 BPM, F minor) rendered as layers of identical
length, which the game plays in sync and fades against each other:

    pad      vast, slowly opening supersaw pads and sub              (always)
    lead_a   gliding, weightless lead                                (odd stages)
    lead_b   glassy FM sequence with a high answer                   (even stages)
    drive    kick, rolling bass, pumping chords, 16th-note sequencer (while playing)
    danger   detuned drone, heartbeat, ticking pulse, siren          (running out of balls)

Tails wrap round to the start, so every layer loops without a seam. Needs numpy and ffmpeg.

    python3 tools/gen_music.py
"""
import math
import os
import subprocess
from concurrent.futures import ProcessPoolExecutor

import numpy as np

SR = 44100
STEP = 5512                     # samples per 16th note -> 120 BPM
BARS = 16
BAR = STEP * 16
N = BAR * BARS
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Music")
rng = np.random.default_rng(1)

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

    def write(self, name, rms_db, ceiling=0.85):
        x = self.x - self.x.mean(axis=1, keepdims=True)
        # Everything below 120 Hz in mono keeps the low end solid.
        low = np.stack([filt(c, None, 120, 2) for c in x])
        x = x - low + low.mean(axis=0)
        x *= 10 ** (rms_db / 20) / np.sqrt(np.mean(x ** 2))
        k = 0.65 * ceiling
        x = np.where(np.abs(x) > k, np.sign(x) * (k + (ceiling - k) * np.tanh((np.abs(x) - k) / (ceiling - k))), x)
        os.makedirs(OUT, exist_ok=True)
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "s16le", "-ar", str(SR), "-ac", "2", "-i", "-",
                        "-compression_level", "12", os.path.join(OUT, f"music_{name}.flac")],
                       input=(x.T * 32767).astype("<i2").tobytes(), check=True)
        return f"  music_{name}.flac  {N / SR:.2f}s  peak {np.abs(x).max():.2f}"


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
    tr.write("pad", -21)
    return "pad"


def lead_a():
    """One long, gliding voice. (start step, length in steps, note)"""
    tune = [(0, 12, "C5"), (12, 4, "Eb5"), (16, 14, "G5"), (32, 12, "F5"), (44, 4, "Eb5"), (48, 14, "C5"),
            (64, 12, "Eb5"), (76, 4, "G5"), (80, 14, "Bb5"), (96, 10, "G5"), (106, 6, "F5"), (112, 14, "Bb4"),
            (128, 12, "C5"), (140, 4, "Eb5"), (144, 14, "G5"), (160, 12, "Ab5"), (172, 4, "G5"), (176, 14, "F5"),
            (192, 12, "Db5"), (204, 4, "F5"), (208, 14, "C6"), (224, 12, "Bb5"), (236, 4, "G5"), (240, 14, "F5")]
    pitch, amp = np.zeros(N), np.zeros(N)
    pitch[:] = math.log2(hz("F5"))
    for k, (s, d, nm) in enumerate(tune):
        end = tune[k + 1][0] if k + 1 < len(tune) else 256
        pitch[s * STEP:end * STEP] = math.log2(hz(nm))
        amp[s * STEP:(s + d) * STEP] = 1
    glide = np.exp(-np.arange(N) / (0.035 * SR))
    glide /= glide.sum()
    pitch = np.fft.irfft(np.fft.rfft(pitch) * np.fft.rfft(glide), N)
    k = np.hanning(int(0.12 * SR))
    ker = np.zeros(N); ker[:len(k)] = k / k.sum()
    amp = np.fft.irfft(np.fft.rfft(amp) * np.fft.rfft(ker), N)
    tt = np.arange(N) / SR
    f = 2 ** (pitch + 0.10 / 12 * np.sin(2 * math.pi * 5.0 * tt))
    tr = Track()
    for det, pan in ((-0.07, -0.6), (0.07, 0.6), (0.0, 0.0)):
        tr.x += np.stack([math.cos((pan + 1) * math.pi / 4) * np.ones(N), math.sin((pan + 1) * math.pi / 4) * np.ones(N)]) \
            * saw(f * 2 ** (det / 12), N) * amp * 0.3
    tr.filter(250, 4800, 2)
    tr.x += 0.35 * np.sin(2 * math.pi * np.cumsum(f) / SR) * amp
    tr.echo(3, 0.55, 0.4)
    tr.reverb(5, 0.75)
    tr.write("lead_a", -22)
    return "lead_a"


def fm(f, sec, ratio, index, decay):
    tt = t(sec)
    m = np.sin(2 * math.pi * f * ratio * tt) * index * np.exp(-tt / (decay * 0.35))
    return np.sin(2 * math.pi * f * tt + m) * np.exp(-tt / decay) * np.minimum(1, tt / 0.002) * np.minimum(1, (sec - tt) / 0.02)


def lead_b():
    """Glassy syncopated FM sequence that follows the chords, with sparse high replies."""
    tr = Track()
    rhythm = [(0, 3), (3, 1), (6, 4), (8, 2), (11, 3), (14, 1), (16, 4), (19, 2), (22, 3), (24, 1), (27, 4), (30, 2)]
    for i, (_, notes) in enumerate(CHORDS):
        for s, d in rhythm:
            f = hz(notes[d]) * 2
            accent = 1.0 if s % 8 == 0 else 0.7
            tr.add(fm(f, 0.9, 2.0, 1.6 * accent, 0.28), i * 32 + s, 0.5 * accent, 0.55 * math.sin(s * 1.3 + i))
        for s, d in ((4, 4), (20, 3)):
            tr.add(fm(hz(notes[d]) * 4, 1.6, 3.5, 0.9, 0.6), i * 32 + s, 0.16, 0.7 if s == 4 else -0.7)
    tr.echo(3, 0.5, 0.45)
    tr.reverb(4, 0.5)
    tr.write("lead_b", -22)
    return "lead_b"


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
    mix.write("drive", -16.5)
    return "drive"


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
    tr.write("danger", -16.5)
    return "danger"


def run(fn):
    global rng
    rng = np.random.default_rng(sum(map(ord, fn.__name__)))
    return fn()


if __name__ == "__main__":
    print("Rendering music into", os.path.normpath(OUT))
    with ProcessPoolExecutor(max_workers=3) as pool:
        for name in pool.map(run, (pad, lead_a, lead_b, drive, danger)):
            print("  music_" + name + ".flac")
