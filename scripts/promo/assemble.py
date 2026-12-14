#!/usr/bin/env python3
"""Assembles the promo: title cards + recorded takes (slowed to real speed) + captions, joined with crossfades.
Usage: assemble.py <work dir with takes/ and cards/> <output.mp4>"""
import subprocess, sys, os, json

work, output = sys.argv[1], sys.argv[2]
SPEED = 1.6      # the recorder writes ~16 fps as 30 fps; this brings motion back to about real time
XF = 0.5         # crossfade length

# (source, caption, trim start in recorded seconds)
scenes = [("s1", "cap1", 0), ("s2", "cap2", 0), ("s3", "cap3", 7.2),
          ("s4", "cap4", 0), ("s5", "cap5", 0), ("s6", "cap6", 0)]

def run(args):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y"] + args, check=True)

def duration(p):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "json", p],
                         capture_output=True, text=True, check=True).stdout
    return float(json.loads(out)["format"]["duration"])

enc = ["-c:v", "libx264", "-preset", "slow", "-crf", "16", "-pix_fmt", "yuv420p", "-r", "30"]
seg_dir = os.path.join(work, "segments"); os.makedirs(seg_dir, exist_ok=True)
segs = []

def card(name, d):
    out = os.path.join(seg_dir, f"{name}.mp4")
    # A slow push-in keeps the card alive.
    run(["-loop", "1", "-framerate", "30", "-t", str(d), "-i", os.path.join(work, "cards", f"{name}.png"),
         "-vf", f"scale=3840:-1,zoompan=z='1+0.00045*on':x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':d=1:s=1920x1080:fps=30",
         "-t", str(d)] + enc + [out])
    segs.append((out, d))

card("intro", 3.4)
for src, cap, start in scenes:
    out = os.path.join(seg_dir, f"{src}.mp4")
    raw = duration(os.path.join(work, "takes", f"{src}.mov"))
    d = (raw - start) * SPEED + 0.5 + 0.9
    fc = (f"[0:v]trim=start={start},setpts={SPEED}*(PTS-STARTPTS),fps=30,"
          f"tpad=start_duration=0.5:start_mode=clone:stop_duration=0.9:stop_mode=clone[v];"
          f"[1:v]format=rgba,fade=in:st=0.35:d=0.45:alpha=1,fade=out:st={d - 0.75:.2f}:d=0.45:alpha=1[c];"
          f"[v][c]overlay=shortest=1,format=yuv420p")
    run(["-i", os.path.join(work, "takes", f"{src}.mov"),
         "-loop", "1", "-t", f"{d:.2f}", "-i", os.path.join(work, "cards", f"{cap}.png"),
         "-filter_complex", fc, "-t", f"{d:.2f}"] + enc + [out])
    segs.append((out, duration(out)))
card("outro", 4.2)

# Join with crossfades; fade in from and out to black.
inputs, chain, offset = [], "", 0.0
for p, _ in segs:
    inputs += ["-i", p]
prev = "[0:v]"
for i in range(1, len(segs)):
    offset += segs[i - 1][1] - XF
    lbl = f"[x{i}]"
    chain += f"{prev}[{i}:v]xfade=transition=fade:duration={XF}:offset={offset:.3f}{lbl};"
    prev = lbl
total = sum(d for _, d in segs) - XF * (len(segs) - 1)
chain += f"{prev}fade=in:st=0:d=0.6,fade=out:st={total - 0.8:.2f}:d=0.8,format=yuv420p[out]"
run(inputs + ["-filter_complex", chain, "-map", "[out]", "-movflags", "+faststart"] + enc + [output])
print(f"{output}: {total:.1f} s")
