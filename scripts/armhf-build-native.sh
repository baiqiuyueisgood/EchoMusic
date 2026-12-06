#!/usr/bin/env bash
# 在 arm32v7（armhf）容器内原生编译 EchoMusic 的 7 个 Linux 原生模块。
# 由 .github/workflows/build-linux-armhf.yml 通过 docker run 调用，不要直接在宿主机跑。
#
# 产物：/work/.armhf-native/<addon>.node
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
NODE_MAJOR="${NODE_MAJOR:-20}"

echo "===== 环境 ====="
uname -m
[ "$(uname -m)" = "armv7l" ] || echo "警告：期望 armv7l，当前 $(uname -m)，产物可能不是 armhf"

echo "===== apt 依赖 ====="
apt-get update
apt-get install -y --no-install-recommends \
  ca-certificates curl gnupg git xz-utils \
  build-essential pkg-config \
  cmake nasm yasm autoconf automake libtool \
  clang libclang-dev \
  libssl-dev \
  libasound2-dev libpulse-dev libpipewire-0.3-dev \
  libdbus-1-dev libudev-dev

echo "===== Node.js ${NODE_MAJOR} (armhf) ====="
curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash -
apt-get install -y nodejs
node -v
npm -v

echo "===== Rust (host = armv7-unknown-linux-gnueabihf) ====="
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
  | sh -s -- -y --profile minimal --default-host armv7-unknown-linux-gnueabihf
# shellcheck disable=SC1091
. "$HOME/.cargo/env"
rustc -V
cargo -V

echo "===== 编译 addons（串行，QEMU 下并行会 OOM）====="
mkdir -p /work/.armhf-native

# echo-platform-adaptor 只在 macOS / Windows 打包，Linux 不需要
addons=(
  echo-audio-capture
  echo-media-controls
  echo-audio-player
  echo-sqlite-store
  echo-opencc
  echo-upnp
  echo-airplay
)

for addon in "${addons[@]}"; do
  echo "---------- ${addon} ----------"
  cd "/work/native/${addon}"
  npm install --no-audit --no-fund --cache "/tmp/npm-cache-${addon}"
  npm run build
  if [ ! -s "${addon}.node" ]; then
    echo "ERROR: ${addon}.node 未生成"
    exit 1
  fi
  file "${addon}.node" || true
  cp "${addon}.node" /work/.armhf-native/
  cd /work
done

echo "===== 产物 ====="
ls -lh /work/.armhf-native

# 容器里以 root 写入，交还给 GitHub runner 用户，避免后续步骤权限问题
chown -R 1001:1001 /work/.armhf-native
echo "done"
