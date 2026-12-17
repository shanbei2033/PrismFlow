#!/usr/bin/env python3
"""Generate 135 original short test signals, with a FLAC metadata band spanning track #55."""
import argparse
import concurrent.futures
import json
import pathlib
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("directory", type=pathlib.Path)
args = parser.parse_args()
output = args.directory.resolve()
output.mkdir(parents=True, exist_ok=True)

def run(*argv):
    return subprocess.run(argv, check=True, capture_output=True, text=True).stdout

cover = output / "fixture-portrait.png"
run("ffmpeg", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "color=c=0x584975:s=64x64",
    "-frames:v", "1", "-threads", "1", str(cover))

def fixture(number):
    # An entire contiguous FLAC block crosses #55 and is followed by good tags again.
    extension = "mp3" if number <= 54 else "flac" if number <= 90 else "mp3"
    path = output / f"fixture-{number:03d}.{extension}"
    expected = {"title": f"探针曲目 {number:03d}", "artist": f"Synthetic Artist {number % 9}",
                "album": f"QA Album {number // 10:02d}"}
    argv = list(sum((("-metadata", f"{key}={value}") for key,value in expected.items()), ()))
    codec = ["-c:a", "libmp3lame", "-id3v2_version", "4" if number % 2 else "3"] if extension == "mp3" else ["-c:a", "flac"]
    run("ffmpeg", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", f"sine=frequency={440 + number}:duration=0.32",
        "-i", str(cover), "-map", "0:a:0", "-map", "1:v:0", *codec, "-c:v", "copy",
        "-disposition:v:0", "attached_pic", "-metadata:s:v:0", "comment=Cover (front)", *argv, str(path))
    probe = json.loads(run("ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", str(path)))
    probed = {key.lower(): value for key,value in probe["format"]["tags"].items()}
    assert all(probed.get(key) == value for key,value in expected.items()), (number, probed, expected)
    assert any(s.get("disposition", {}).get("attached_pic") == 1 for s in probe["streams"]), number

with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
    list(pool.map(fixture, range(1, 136)))

for extension,codec in [("ogg","libvorbis"),("opus","libopus")]:
    path = output / f"fixture-comment.{extension}"
    run("ffmpeg", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=400:duration=0.30",
        "-c:a", codec, "-metadata", "title=测试 Ogg", "-metadata", "artist=Comment Artist",
        "-metadata", "album=Comment Album", str(path))
print(f"135 tagged and covered MP3/FLAC files independently verified by ffprobe; 2 extra Vorbis/Opus files: {output}")
