#!/usr/bin/env python3
"""Composes SmashAR's original soundtrack into Music/*.flac.

One 16-bar loop (112 BPM, D hirajoshi: D E F A Bb) rendered as layers of identical length, which
the game plays in sync and fades against each other:

    pad      slow, wide space pads and distant bells        (always)
    koto_a   plucked-string melody                          (odd stages)
    koto_b   busier answer to it                            (even stages)
    drive    chiptune arpeggio, bass and drums              (while playing)
    danger   low drone, taiko heartbeat, clashing alarm     (running out of balls)

Tails wrap round to the start, so every layer loops without a seam. Needs numpy and ffmpeg.

    python3 tools/gen_music.py
"""
import math
import os
import subprocess

import numpy as np

SR = 32000
STEP = 4286                     # samples per 16th note -> 112 BPM
BARS = 16
N = STEP * 16 * BARS
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Music")
rng = np.random.default_rng(7)

NOTE = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 10}  # "B" is B flat throughout


def hz(name):
    return 440 * 2 ** ((NOTE[name[0]] + 12 * (int(name[1]) + 1) - 69) / 12)


def t(sec):
    return np.arange(int(sec * SR)) / SR


def fft_filter(x, lo=None, hi=None, order=4):
    """Zero-phase, circular filter: safe on a whole loop because it wraps like the loop does."""
    f = np.fft.rfftfreq(len(x), 1 / SR)
    g = np.ones_like(f)
    if hi:
        g /= np.sqrt(1 + (f / hi) ** (2 * order))
    if lo:
        g *= 1 - 1 / np.sqrt(1 + (f / lo) ** (2 * order))
    return np.fft.irfft(np.fft.rfft(x) * g, len(x))


class Track:
    def __init__(self):
        self.x = np.zeros((2, N))

    def add(self, sig, step, gain=1.0, pan=0.0):
        """pan -1..1; anything past the end wraps to the start."""
        i = (int(step * STEP) + np.arange(len(sig))) % N
        a = (pan + 1) * math.pi / 4
        np.add.at(self.x[0], i, sig * gain * math.cos(a))
        np.add.at(self.x[1], i, sig * gain * math.sin(a))

    def echo(self, steps, feedback, wet, repeats=5):
        """Ping-pong delay, wrapped."""
        dry, src = self.x.copy(), self.x
        for k in range(1, repeats + 1):
            src = src[::-1]
            dry = dry + wet * feedback ** (k - 1) * np.roll(src, int(steps * STEP * k), axis=1)
        self.x = dry

    def reverb(self, seconds, wet, lo=250, hi=5000):
        n = int(seconds * SR)
        for ch in range(2):
            ir = np.zeros(N)
            ir[:n] = rng.standard_normal(n) * np.exp(-np.arange(n) / SR / (seconds / 5))
            ir /= np.sqrt(np.sum(ir ** 2))
            y = np.fft.irfft(np.fft.rfft(self.x[ch]) * np.fft.rfft(ir), N)
            self.x[ch] = self.x[ch] + wet * fft_filter(y, lo, hi, 2)

    def write(self, name, rms_db, ceiling=0.8):
        x = self.x - self.x.mean(axis=1, keepdims=True)
        x *= 10 ** (rms_db / 20) / np.sqrt(np.mean(x ** 2))
        x = np.where(np.abs(x) > ceiling * 0.7, np.sign(x) * ceiling * (0.7 + 0.3 * np.tanh((np.abs(x) / ceiling - 0.7) / 0.3)), x)
        os.makedirs(OUT, exist_ok=True)
        pcm = (x.T * 32767).astype("<i2").tobytes()
        path = os.path.join(OUT, f"music_{name}.flac")
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "s16le", "-ar", str(SR), "-ac", "2",
                        "-i", "-", "-compression_level", "12", path], input=pcm, check=True)
        print(f"  music_{name}.flac  {N / SR:.2f}s  peak {np.abs(x).max():.2f}")


# ---------- Instruments ----------

def koto(f, sec=2.2, bright=0.55, bend=0.0):
    """Karplus-Strong plucked string with a pick-position comb and an optional press-bend."""
    p = max(2, int(round(SR / f - 0.5)))
    n = int(sec * SR * 1.1) + p
    burst = rng.uniform(-1, 1, p)
    burst = bright * burst + (1 - bright) * (burst + np.roll(burst, 1) + np.roll(burst, 2)) / 3
    burst -= np.roll(burst, max(1, p // 7))
    burst -= burst.mean()
    y = np.zeros(n)
    y[:p] = burst
    loss = 0.5 ** (1 / (f * 0.55))       # half-life of about half a second
    for i in range(p, n, p):
        e = min(n, i + p)
        prev = y[i - p:i]
        y[i:e] = (loss * 0.5 * (prev + np.concatenate(([y[i - p - 1] if i > p else prev[-1]], prev[:-1]))))[:e - i]
    tt = t(sec)
    ratio = f / (SR / (p + 0.5))         # correct the integer-period tuning error
    r = ratio * 2 ** (bend * np.exp(-tt / 0.09) / 12)
    out = np.interp(np.cumsum(r), np.arange(n), y)
    knock = np.exp(-tt / 0.006) * np.sin(2 * math.pi * 320 * tt) * 0.25
    fade = np.minimum(1, (sec - tt) / 0.1)
    return (out / (np.abs(out).max() + 1e-9) + knock) * fade


def pulse(f, sec, duty=0.25):
    """Chip pulse wave, band-limited by summing harmonics."""
    tt = t(sec)
    out = np.zeros_like(tt)
    for k in range(1, int(min(24, SR * 0.45 / f)) + 1):
        out += 2 / (k * math.pi) * math.sin(math.pi * k * duty) * np.cos(2 * math.pi * k * f * tt)
    return out


def saw(f, sec, harmonics=30, phase=0.0):
    tt = t(sec)
    out = np.zeros_like(tt)
    for k in range(1, int(min(harmonics, SR * 0.45 / f)) + 1):
        out += np.sin(2 * math.pi * k * f * tt + phase * k) / k
    return out


def kick():
    tt = t(0.35)
    return np.sin(2 * math.pi * (48 * tt + 110 * 0.035 * (1 - np.exp(-tt / 0.035)))) * np.exp(-tt / 0.11)


def taiko(f=62, sec=0.9):
    tt = t(sec)
    s = np.sin(2 * math.pi * (f * tt + 50 * 0.05 * (1 - np.exp(-tt / 0.05)))) * np.exp(-tt / 0.22)
    s += 0.4 * np.sin(2 * math.pi * f * 1.59 * tt) * np.exp(-tt / 0.12)
    return s + 0.25 * rng.standard_normal(len(tt)) * np.exp(-tt / 0.008)


def noise_hit(tau, lo, sec=0.3):
    tt = t(sec)
    return fft_filter(rng.standard_normal(len(tt)), lo=lo) * np.exp(-tt / tau)


# ---------- Score ----------

# Two bars per chord, played twice through.
CHORDS = [("D", ["D3", "A3", "E4", "F4"]), ("B", ["B2", "F3", "A3", "D4"]),
          ("F", ["F2", "A3", "E4", "A4"]), ("A", ["A2", "E3", "A3", "D4"])] * 2
BASS = {"D": "D2", "B": "B1", "F": "F2", "A": "A1"}


def pad():
    tr = Track()
    for i, (_, notes) in enumerate(CHORDS):
        sec = STEP * 32 / SR + 2.0
        tt = t(sec)
        env = np.minimum(1, tt / 1.4) * np.minimum(1, (sec - tt) / 2.0)
        for j, nm in enumerate(notes):
            for det, pan in ((-0.05, -0.8), (0.0, 0.0), (0.06, 0.8)):
                f = hz(nm) * 2 ** (det / 12)
                s = saw(f, sec, 10, rng.uniform(0, 6)) * env
                tr.add(s, i * 32, 0.16 / (1 + 0.2 * j), pan)
    for ch in range(2):
        tr.x[ch] = fft_filter(tr.x[ch], 90, 1100, 2)
    # Distant glassy bells, like signals from far away.
    for bar, nm, pan in ((1, "A5", -.6), (3, "E6", .7), (5, "D6", -.3), (7, "F5", .5),
                         (9, "A5", .6), (11, "D6", -.7), (13, "E6", .2), (15, "B5", -.5)):
        tt = t(3)
        f = hz(nm)
        b = sum(a * np.sin(2 * math.pi * f * r * tt) * np.exp(-tt / d) for r, a, d in ((1, 1, 1), (2.76, .3, .4)))
        tr.add(b * np.minimum(1, tt / 0.004), bar * 16 + 8, 0.12, pan)
    tr.echo(3, 0.55, 0.3)
    tr.reverb(4.5, 0.9)
    tr.write("pad", -23)


# (16th step within an 8-bar phrase, note, bend in semitones)
MELODY_A = [
    (0, "D5", 0), (6, "E5", 0), (8, "F5", -1), (12, "E5", 0), (16, "D5", 0), (20, "A4", 0), (24, "B4", -1), (28, "A4", 0),
    (32, "F4", 0), (38, "A4", 0), (40, "B4", 0), (44, "D5", 0), (48, "E5", -1), (56, "D5", 0),
    (64, "A5", 0), (70, "F5", 0), (72, "E5", 0), (76, "F5", 0), (80, "E5", 0), (84, "D5", 0), (88, "A4", 0),
    (96, "B4", 0), (100, "A4", 0), (104, "D5", 0), (108, "E5", 0), (112, "A4", -1), (124, "A4", 0), (126, "B4", 0),
]
MELODY_B = [
    (0, "A5", -1), (3, "F5", 0), (6, "E5", 0), (8, "D5", 0), (11, "E5", 0), (14, "F5", 0), (16, "A5", 0), (22, "B5", 0), (24, "A5", 0),
    (32, "D6", -1), (35, "B5", 0), (38, "A5", 0), (40, "F5", 0), (43, "A5", 0), (46, "F5", 0), (48, "E5", 0), (56, "D5", 0), (60, "E5", 0),
    (64, "F5", 0), (67, "E5", 0), (70, "D5", 0), (72, "A4", 0), (75, "D5", 0), (78, "E5", 0), (80, "F5", 0), (86, "A5", 0), (88, "E5", 0),
    (96, "D5", 0), (99, "E5", 0), (102, "A5", 0), (104, "B5", 0), (108, "A5", 0), (112, "E5", -1),
    (120, "D5", 0), (121, "E5", 0), (122, "F5", 0), (123, "A5", 0), (124, "B5", 0), (125, "D6", 0),
]


def koto_track(name, melody):
    tr = Track()
    for rep in range(2):
        for s, nm, bend in melody:
            if rep and name == "koto_a" and s in (38, 100):
                continue                                    # leave a little space second time round
            v = rng.uniform(0.8, 1.0)
            tr.add(koto(hz(nm), bend=bend), rep * 128 + s + rng.uniform(0, 0.05), v, rng.uniform(-.25, .25))
            if s % 32 == 0:                                 # low octave answers the downbeat
                low = nm[0] + str(int(nm[1]) - 2)
                tr.add(koto(hz(low), 2.6, 0.4), rep * 128 + s, 0.6 * v, -0.3)
    tr.echo(3, 0.45, 0.28)
    tr.reverb(2.2, 0.35)
    tr.write(name, -21)


def drive():
    tr = Track()
    drums = Track()
    k, clap = kick(), noise_hit(0.07, 1200)
    for bar in range(BARS):
        root, notes = CHORDS[bar // 2]
        # Arcade arpeggio
        arp = [hz(n) * 2 for n in notes]
        for s in range(16):
            sec = STEP / SR * 1.6
            f = arp[[0, 1, 2, 3, 2, 1, 3, 2][s % 8]] * (2 if s % 16 in (6, 14) else 1)
            tr.add(pulse(f, sec, 0.25 if bar % 4 < 2 else 0.125) * np.exp(-t(sec) / 0.07),
                   bar * 16 + s, 0.16 + 0.06 * (s % 4 == 0), 0.5 * math.sin(s * 0.9))
        # Octave bass
        for s in range(0, 16, 2):
            f = hz(BASS[root]) * (2 if s % 4 == 2 else 1)
            sec = STEP / SR * 1.8
            b = saw(f, sec, 7) * np.exp(-t(sec) / 0.16) * np.minimum(1, (sec - t(sec)) / 0.01)
            tr.add(b, bar * 16 + s, 0.42)
        # Drums
        for s in (0, 4, 8, 12) if bar % 8 != 7 else (0, 4, 8):
            drums.add(k, bar * 16 + s, 1.0)
        for s in (4, 12):
            drums.add(clap, bar * 16 + s, 0.4, 0.1)
        for s in range(16):
            drums.add(noise_hit(0.02 if s % 4 != 2 else 0.05, 7000, 0.15), bar * 16 + s, 0.12 + 0.12 * (s % 4 == 2), 0.3)
        if bar % 8 == 7:                                    # taiko fill
            for s, f in ((10, 95), (11, 95), (12, 80), (13, 80), (14, 66), (15, 66)):
                drums.add(taiko(f, 0.5), bar * 16 + s, 0.6, (s - 12.5) * 0.2)
    tr.echo(3, 0.35, 0.18, 3)
    tr.x += drums.x
    tr.write("drive", -19)


def danger():
    tr = Track()
    whole = np.arange(N) / SR
    # Clashing low drone; frequencies are rounded to whole cycles so the loop is seamless.
    for f, g in ((hz("D2"), 1), (hz("D2") * 2 ** (1 / 12), 0.8), (hz("A1") * 2 ** (-1 / 12), 0.6)):
        cyc = 2 * math.pi * round(f * N / SR) / N * SR
        for h in (1, 2, 3, 4, 5):
            swell = 0.75 + 0.25 * np.sin(2 * math.pi * (h + 1) * whole * SR / N * 4)
            tr.x += 0.2 * g / h * np.sin(cyc * h * whole) * swell
    for beat in range(BARS * 2):                            # lub-dub, twice a bar
        s = beat * 8
        tr.add(taiko(58), s, 1.0)
        tr.add(taiko(52), s + 1.5, 0.7)
    for beat in range(BARS * 4):                            # tense two-note alarm on the beat
        sec = STEP / SR * 1.5
        f = hz("D5") if beat % 2 == 0 else hz("D5") * 2 ** (1 / 12)
        tr.add(pulse(f, sec, 0.5) * np.exp(-t(sec) / 0.09), beat * 4, 0.16, 0.4 * (-1) ** beat)
    tr.reverb(2.5, 0.35, lo=120)
    tr.write("danger", -18)


if __name__ == "__main__":
    print("Rendering music into", os.path.normpath(OUT))
    pad()
    koto_track("koto_a", MELODY_A)
    koto_track("koto_b", MELODY_B)
    drive()
    danger()
