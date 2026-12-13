#!/bin/bash
# 闯关 update mirror sync: pull update files from GitHub/jsDelivr
# into /opt/chuangguan-relay/update/ on the Guangzhou ECS, so the
# relay can serve them at http://<ecs>:26522/update/<path>
# (replaces the banned Gitee mirror). Run as root on the ECS:
#   bash sync-update.sh
# Idempotent: files already present with the right sha256 are kept.
# Every download is size+sha256 verified before it goes live;
# manifests are moved into place last.
set -u
DEST="${UPDATE_DIR:-/opt/chuangguan-relay/update}"
JS="https://cdn.jsdelivr.net/gh/YXJ-nb/chuangguan-update@main"
GCORE="https://gcore.jsdelivr.net/gh/YXJ-nb/chuangguan-update@main"
RAW="https://raw.githubusercontent.com/YXJ-nb/chuangguan-update/main"
APK94="https://github.com/YXJ-nb/chuangguan-update/releases/download/v94/chuangguan-v94.apk"
mkdir -p "$DEST/code" "$DEST/res/fx" "$DEST/res/models" "$DEST/releases"
FAIL=0

# fetch <relpath> <sha256> <size> <url...>
fetch() {
  local rel="$1" want="$2" size="$3"; shift 3
  local out="$DEST/$rel"
  if [ -f "$out" ] && [ "$(sha256sum "$out" | cut -d' ' -f1)" = "$want" ]; then
    echo "keep  $rel"; return 0
  fi
  mkdir -p "$(dirname "$out")"
  local url
  for url in "$@"; do
    echo "get   $rel <- $url"
    if curl -fL --connect-timeout 10 --max-time 600 --retry 2 \
         -o "$out.part" "$url" 2>/dev/null \
       && [ "$(stat -c%s "$out.part")" = "$size" ] \
       && [ "$(sha256sum "$out.part" | cut -d' ' -f1)" = "$want" ]; then
      mv "$out.part" "$out"; echo "ok    $rel ($size bytes)"; return 0
    fi
    echo "retry $rel (source failed or hash mismatch)"
    rm -f "$out.part"
  done
  echo "FAIL  $rel"; FAIL=1; return 1
}

# data files first, manifests last (clients must never see a
# manifest pointing at files that are not here yet)
fetch "code/game-10.dex" 04ace072421d2f1d63d1d4a0d4c7107bc301f5a1ab15e9a0830cd28fe1d247cf 318628 \
  "$JS/code/game-10.dex" "$GCORE/code/game-10.dex" "$RAW/code/game-10.dex"

while read -r rel sha size; do
  [ -n "$rel" ] || continue
  fetch "$rel" "$sha" "$size" "$JS/$rel" "$GCORE/$rel" "$RAW/$rel"
done <<'RESFILES'
res/bgm_battle.ogg 7cd849674f4f0915d3a09a44ed3f9bc400a4de4e2d27b8dc54bc6504f16020c6 4115
res/bgm_boss.ogg 3811b8068d89902373a606d5bb3628d72182fa7fd9fa77f869e05a06fba15171 602655
res/bgm_menu.ogg af7661358db30047ea728bdf0df5aff925cbdbfbb256f7a867dd5c2ec7cb42ed 2319927
res/models/char_belial.mdl2 124b48159f27afb38ff40191e49e08a7a4f6a02f0f2d6c821befd7b8a033ecc6 758376
res/models/industry_Material_037.mdl2 684a64e83cf810ed8183f2311981cb2e213c37c09509d72eccefa72f3c9bdde7 7982
res/models/industry_Material_051.mdl2 92f55eb4cb4d2ccc62a662825a4225759f6c867a461b462a7b99031b121f07c4 7998
res/models/industry_k1_003.mdl2 d26ae8698a4747d1dbdbe89f9fc81c2e5921d4e792e9650b59cae6096285a26c 70286
res/models/industry_mat_1.mdl2 92aa55f1a8e8a8153b7a445c6ecdad602848dd6004af8efda69d26ed5e6133ff 12734
res/fx/LICENSES.txt dcb6142c1778c6b744578c68e763835ab93b26ebad711a5035e6045a84233186 669
res/fx/blood.png 4730cfc08275415709d1d1eeed7df4e60a5835b7e62ae1376e1ff6964186f367 39132
res/fx/debris.png e171d2615f4cb17d6cb62ef7896586cc9a7c9ca354d061ccc5214f4f1577e4d4 54812
res/fx/dust.png bd39826ad0b326190048f2471ab624bdf3000ff6254718f8a87c74104c39de66 49603
res/fx/fire.png 46512a16f16c9f185b8448306643a9a1834d3e2682fb99ece82f8414ca39f794 65926
res/fx/glow.png fb1c55c6e1c1bb046062c546a5a664e0408891194ea66358243c75d982ebdce2 48487
res/fx/hurt.png d201c8f7c94aade9347269db660a620f875c4b8e9ada6f11a6e6b3e3c95cdf05 41965
res/fx/laser.png 1c9a310cc65c99ce5587b2c38eeb57223a4f5daab81801870480c9668bff9589 26896
res/fx/ring.png 2eaf915dae3a3da7316b59e5c2563597dd52c2cefd3cd409b642e7bd590b45dc 48208
res/fx/scorch.png a593be5ab4df229555ad8432a41874d60256e5ff948adc9cc1a2faffb7a2c5d2 36051
res/fx/smoke.png e730559a99fc8af13d3b84cb62d72939865a5d022f18d8e72851cce55c550afa 50603
res/fx/spark.png 9328125d23b63d66b554519b74b2d68525ef50512b07e21aff179c506ec0761d 12017
res/fx/tracer.png bbeb4bd1ffc4970d55e96af520d849860370f96eda855a1675d678bc49ebe331 17705
res/fx/trail.png 8cca9499b8f8831e024bfec2bcfedadc471e34be765ff808090ba356459a46f6 57656
RESFILES

fetch "releases/chuangguan-v94.apk" a8c697b4b2d35db85f089dc1914a3b60a7a2a61602ae37e59583d5aee5e66abb 70469433 \
  "$APK94" "https://gh-proxy.com/$APK94" "https://ghfast.top/$APK94" \
  "https://mirror.ghproxy.com/$APK94"

fetch "res-manifest.json" 827140171de618cd8635bf4178b7aef49bdd8b1d29ca04af5660d31ba40fa701 23675 \
  "$JS/res-manifest.json" "$GCORE/res-manifest.json" "$RAW/res-manifest.json"
fetch "code-manifest.json" 5b54178f029e2816f011929e6f3e3c594372b0ab3e1d187a04696a7244219b10 257 \
  "$JS/code-manifest.json" "$GCORE/code-manifest.json" "$RAW/code-manifest.json"
fetch "version.json" 7a0d06d9aba6b86f59450b959ccb0f697d44d26598b5792037756f85544b3fc4 440 \
  "$JS/version.json" "$GCORE/version.json" "$RAW/version.json"

echo "---- $DEST ----"
find "$DEST" -type f | sort | while read -r f; do
  printf "%10s  %s\n" "$(stat -c%s "$f")" "${f#$DEST/}"
done
if [ "$FAIL" = 0 ]; then echo "SYNC OK"; else echo "SYNC INCOMPLETE (see FAIL above)"; exit 1; fi
