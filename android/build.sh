#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
out=output/native/android
origin=$(python3 deploy/setup.py --client-origin)
sdk=${ANDROID_HOME:?请设置 ANDROID_HOME}
tools="$sdk/build-tools/${ANDROID_BUILD_TOOLS:-36.0.0}"
jar="$sdk/platforms/android-36/android.jar"
keys="${VOICE_LIST_KEYS:-$HOME/.config/voice-list/android}"
umask 077
mkdir -p "$out/classes"
if [ ! -f "$keys/release.p12" ] || [ ! -f "$keys/password" ]; then
  echo '缺少签名。首次构建请按 README 创建，升级时请恢复原签名。' >&2
  exit 1
fi
"$tools/aapt2" compile --dir android/res -o "$out/resources.zip"
"$tools/aapt2" link -o "$out/unsigned.apk" -I "$jar" --manifest android/AndroidManifest.xml "$out/resources.zip"
printf 'package local.suikouji.voice; final class BuildConfig {static final String ORIGIN = "%s";}\n' "$origin" > "$out/BuildConfig.java"
javac -encoding UTF-8 --release 8 -classpath "$jar" -d "$out/classes" android/*.java "$out/BuildConfig.java"
"$tools/d8" --lib "$jar" --min-api 26 --output "$out" "$out"/classes/local/suikouji/voice/*.class
(cd "$out" && zip -q -j unsigned.apk classes.dex)
"$tools/zipalign" -f -p 4 "$out/unsigned.apk" "$out/aligned.apk"
"$tools/apksigner" sign --ks "$keys/release.p12" --ks-pass "file:$keys/password" --v4-signing-enabled false --out "$out/suikouji.apk" "$out/aligned.apk"
"$tools/apksigner" verify --verbose "$out/suikouji.apk"
"$tools/aapt2" dump badging "$out/suikouji.apk" | grep -E 'package:|launchable-activity:|uses-permission:|sdkVersion|targetSdkVersion'
python3 - "$out" <<'PY'
from hashlib import sha256
from pathlib import Path
from xml.etree import ElementTree
import json,sys
out=Path(sys.argv[1])
manifest=ElementTree.parse("android/AndroidManifest.xml").getroot()
ns="{http://schemas.android.com/apk/res/android}"
release=dict(code=int(manifest.get(ns+"versionCode")),name=manifest.get(ns+"versionName"),
             sha256=sha256((out/"suikouji.apk").read_bytes()).hexdigest(),
             notes=Path("android/changes.txt").read_text().strip())
(out/"latest.json").write_text(json.dumps(release,ensure_ascii=False))
PY
