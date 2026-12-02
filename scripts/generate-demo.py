#!/usr/bin/env python3
"""Generate original synthetic instrumental demo audio. These recordings are CC0."""
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parents[1]
assets = root / "android/app/src/main/assets"
assets.mkdir(parents=True, exist_ok=True)
expressions = {
    "aurora": "0.065*(sin(2*PI*220*t)+0.6*sin(2*PI*277.18*t)+0.5*sin(2*PI*329.63*t))*(0.7+0.3*sin(2*PI*0.11*t))",
    "pulse": "0.09*sin(2*PI*110*t)*(0.3+0.7*exp(-mod(t\\,0.5)*12))+0.05*sin(2*PI*440*t)*exp(-mod(t\\,0.25)*16)+0.04*sin(2*PI*164.81*t)",
    "dawn": "0.065*(sin(2*PI*261.63*t)+0.45*sin(2*PI*329.63*t)+0.35*sin(2*PI*392*t))*(0.65+0.35*sin(2*PI*0.16*t))",
}
for name, expression in expressions.items():
    output = assets / (name + ".opus")
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", f"aevalsrc={expression}:s=48000:d=30",
        "-af", "afade=t=in:d=2,afade=t=out:st=27:d=3",
        "-ac", "2", "-c:a", "libopus", "-b:a", "96k", "-vbr", "on",
        "-compression_level", "10", str(output),
    ], check=True)
    print(f"{output.name}: {output.stat().st_size} bytes")
