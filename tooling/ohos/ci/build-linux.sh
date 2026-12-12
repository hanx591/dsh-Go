#!/usr/bin/env bash
# Build all Linux components together; a working settings page needs both.
set -euo pipefail

OUT="$(realpath -m "${1:?Pass a new Linux build output directory}")"
: "${OHOS_SDK:?Set OHOS_SDK to the API 26 SDK directory}"
: "${DSH_OHOS_NATIVE_LIBS:?Set DSH_OHOS_NATIVE_LIBS to the arm64-v8a libraries}"
: "${DSH_NODE_HEADERS:?Set DSH_NODE_HEADERS to the pinned Node headers}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$REPO"
mkdir "$OUT"

python3 -I -B tooling/ohos/research/linux-job/prepare-inputs.py \
  --out "$OUT/inputs" --alpine-mirror https://repo.huaweicloud.com/alpine
python3 -I -B tooling/ohos/ci/prepare-linux-tools.py \
  --inputs "$OUT/inputs" --output "$OUT/tools-root"
python3 -I -B tooling/ohos/build-linux-assets.py \
  --diskimage "$OUT/inputs/diskimage-linux-riscv-2018-09-23.tar.gz" \
  --alpine "$OUT/inputs/alpine-minirootfs-3.24.4-riscv64.tar.gz" \
  --tools-root "$OUT/tools-root" --agent runtime/ohos/linux/guest-agent.py \
  --output "$OUT/images"

curl -fL --proto '=https' --proto-redir '=https' \
  https://bellard.org/tinyemu/tinyemu-2019-12-21.tar.gz -o "$OUT/tinyemu.tar.gz"
printf '%s  %s\n' be8351f2121819b3172fcedce5cb1826fa12c87da1b7ed98f269d3e802a05555 \
  "$OUT/tinyemu.tar.gz" | sha256sum -c -
python3 -I -B runtime/ohos/linux/native/build.py \
  --source-archive "$OUT/tinyemu.tar.gz" --node-headers "$DSH_NODE_HEADERS" \
  --output "$OUT/native" --cc "$OHOS_SDK/native/llvm/bin/clang" \
  --sdk-native "$OHOS_SDK/native" --libnode "$DSH_OHOS_NATIVE_LIBS/libnode.so" \
  --rename-header runtime/ohos/node/napi-rename.h
cp "$OUT/native/libdsh_linux.so" "$DSH_OHOS_NATIVE_LIBS/libdsh_linux.so"
