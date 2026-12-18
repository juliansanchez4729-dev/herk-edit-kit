#!/usr/bin/env bash
# From repository root on macOS/Linux with Node 22.2+, Python 3.10+, FFmpeg, curl, Chrome:
# bash scripts/upscale.sh                 # synthetic end-to-end test
# bash scripts/upscale.sh /path/to/edited.mp4 [more.mp4 ...]
# Optional UPSCALE_SCENE=/path/to/hyperframes/project adds an intro to real clips.
# Each run creates a new local project outside Git. Open film.html in OpenFilm Studio.
# preview.mp4 is the initial straight cut only. Export subsequent timeline edits from Studio.
set -euo pipefail
export HYPERFRAMES_NO_TELEMETRY=1 DO_NOT_TRACK=1 HYPERFRAMES_NO_UPDATE_CHECK=1
root="$(cd "$(dirname "$0")/.." && pwd)"
cache="${UPSCALE_HOME:-$HOME/.upscale-video}"
mkdir -p "$cache"
cache="$(cd "$cache" && pwd)"
out="$(mktemp -d "$cache/film.XXXXXXXX")"
echo "Project: $out"
for tool in node npm ffmpeg ffprobe python3 curl tar; do command -v "$tool" >/dev/null || exit 1; done
node -e 'const [a,b]=process.versions.node.split(".").map(Number); if(a<22||a===22&&b<2)throw Error("Use Node 22.2+")'
rev=4daa0566053be270ee6109dee0b0c940bcce7301
om="$cache/om-$rev"
if [[ ! -f "$om/tools/video/video_stitch.py" ]]; then
  tmp="$(mktemp -d "$cache/download.XXXXXXXX")"
  curl -fsSL "https://codeload.github.com/OpenMontageInc/OpenMontage/tar.gz/$rev" | tar -xz -C "$tmp" --strip-components=1
  mv "$tmp" "$om"
fi
if [[ ! -x "$root/node_modules/.bin/hyperframes" ]]; then
  (cd "$root"; npm ci --ignore-scripts --no-audit --no-fund)
fi
film="$cache/openfilm-0.5.7"
if [[ ! -x "$film/node_modules/.bin/openfilm" ]]; then
  mkdir -p "$film"
  npm install --prefix "$film" --ignore-scripts --no-audit --no-fund openfilm@0.5.7
fi
scene="${UPSCALE_SCENE:-}"
if (( $# == 0 )); then
  (cd "$root"; npm run test:media)
  set -- "$root/tmp/media-smoke/clean.mp4"
  scene="$out/title"
  mkdir "$scene"
  cp "$root/node_modules/gsap/dist/gsap.min.js" "$scene/"
  cat > "$scene/index.html" <<'HTML'
<!doctype html><html><body style="margin:0"><div data-composition-id="main" data-start="0" data-width="640" data-height="360" data-duration="1" style="position:relative;background:#101620;color:white;width:640px;height:360px;font:bold 40px sans-serif"><div id="logo" style="position:absolute;top:150px;width:100%;text-align:center">Upscale Marketing</div></div><script src="gsap.min.js"></script><script>window.__timelines={main:gsap.timeline({paused:true}).from("#logo",{opacity:0,y:30,duration:1})}</script></body></html>
HTML
fi
if [[ -n "$scene" ]]; then
  "$root/node_modules/.bin/hyperframes" render "$scene" --output "$out/title.mp4" --workers 1
  set -- "$out/title.mp4" "$@"
fi
files=()
i=0
for src in "$@"; do
  i=$((i+1)); name="clip-$i.mp4"
  # Ensure silent titles cannot strip the following clip's soundtrack.
  audio=(-map 0:a:0)
  if [[ -z "$(ffprobe -v error -select_streams a:0 -show_entries stream=index -of csv=p=0 "$src")" ]]; then
    audio=(-f lavfi -i anullsrc=r=48000:cl=stereo -map 1:a:0)
  fi
  ffmpeg -v error -nostdin -i "$src" "${audio[@]}" -map 0:v:0 -c:v libx264 -crf 17 -pix_fmt yuv420p -c:a aac -ac 2 -ar 48000 -af apad -t "$(ffprobe -v error -select_streams v:0 -show_entries stream=duration -of csv=p=0 "$src")" "$out/$name"
  files+=("$name")
done
cd "$out"
touch film.html
"$film/node_modules/.bin/openfilm" cut add "${files[@]}"
PYTHONPATH="$om" python3 -S - "${files[@]}" <<'PY'
import sys,json,subprocess,os,shutil
from tools.video.video_stitch import VideoStitch
clips=list(map(os.path.abspath,sys.argv[1:]))
dst=os.path.abspath("preview.mp4")
if len(clips)==1:
    shutil.copyfile(clips[0],dst)
else:
    result=VideoStitch().execute(dict(operation="stitch",clips=clips,output_path=dst,auto_normalize=True))
    if not result.success: raise SystemExit(result.error)
def probe(p):
    return json.loads(subprocess.check_output(["ffprobe","-v","error","-show_entries","stream=codec_type,duration","-of","json",p]))["streams"]
times={s["codec_type"]:float(s["duration"]) for s in probe(dst)}
expected=sum(float(next(s["duration"] for s in probe(p) if s["codec_type"]=="video")) for p in clips)
if abs(times["video"]-times["audio"])>.12 or abs(times["video"]-expected)>.12:
    raise SystemExit("Review A/V timing: "+str(times))
print(dst,times)
PY
