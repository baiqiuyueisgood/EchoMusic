#!/usr/bin/env bash
# 在 arm32v7（armhf）容器内原生编译 EchoMusic 的 7 个 Linux 原生模块。
# 由 .github/workflows/build-linux-armhf.yml 通过 docker run 调用，不要直接在宿主机跑。
#
# 产物：/work/armhf-native-dist/<addon>.node
#
# 注意：Debian 11 (bullseye) 已于 2026-08-31 结束 LTS 并归档，
# deb.debian.org 上的 pool 文件已被清理（索引还在，所以会看到成片 404）。
# 这里改用 archive.debian.org，并关掉 Release 有效期检查。
# 选择 bullseye 而不是 bookworm 的原因：glibc 2.31 编出来的 .node 在
# bookworm(2.36) 及更新的系统上都能加载，反过来不行。
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
NODE_VERSION="${NODE_VERSION:-20.19.0}"

echo "===== 环境 ====="
uname -m
[ "$(uname -m)" = "armv7l" ] || echo "警告：期望 armv7l，当前 $(uname -m)，产物可能不是 armhf"

echo "===== 软件源（Debian 11 archive）====="
rm -f /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources
cat > /etc/apt/sources.list <<'EOF'
deb http://archive.debian.org/debian bullseye main
deb http://archive.debian.org/debian-security bullseye-security main
EOF
APT_OPTS=(-o Acquire::Check-Valid-Until=false -o Acquire::Retries=5 -o Acquire::http::Timeout=60)
apt-get "${APT_OPTS[@]}" update

echo "===== apt 依赖 ====="
apt-get "${APT_OPTS[@]}" install -y --no-install-recommends \
  ca-certificates curl gnupg git xz-utils file patch \
  build-essential pkg-config \
  cmake nasm yasm autoconf automake libtool \
  clang libclang-dev \
  libssl-dev \
  libasound2-dev libpulse-dev libpipewire-0.3-dev \
  libdbus-1-dev libudev-dev

echo "===== Node.js ${NODE_VERSION} (linux-armv7l) ====="
# 不用 NodeSource：它已不再为 EOL 发行版提供索引。直接装上游官方 armv7l 二进制。
curl -fsSL --retry 3 -o /tmp/node.tar.xz \
  "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-armv7l.tar.xz"
tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1
rm -f /tmp/node.tar.xz
node -v
npm -v

echo "===== Rust (host = armv7-unknown-linux-gnueabihf) ====="
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
  | sh -s -- -y --profile minimal --default-host armv7-unknown-linux-gnueabihf
# shellcheck disable=SC1091
. "$HOME/.cargo/env"
rustc -V
cargo -V

echo "===== 应用 armhf 32 位移植补丁 ====="
# 上游只做过 64 位构建，armv7 上有三类编译错误，见 scripts/armhf-32bit.patch：
#   1) src/config.rs  MAX_DEMUXER_BYTES = 4 GiB 超出 32 位 usize
#   2) src/output/alsa_exclusive.rs  alsa::Frames 在 32 位下是 i32，源码按 i64 写死
#   3) cpal 的 pipewire 后端（libspa-sys 需要 >=0.3.4x 的 spa 头，bullseye 只有 0.3.19）
#      连同源码里对 cpal::HostId::PipeWire 的两处引用一起去掉
cd /work
patch -p1 --batch --forward < scripts/armhf-32bit.patch
echo "补丁应用完成"
grep -n 'MAX_DEMUXER_BYTES: usize' native/echo-audio-player/src/config.rs
grep -n 'cpal = .*features' native/echo-audio-player/Cargo.toml

echo "===== 编译 addons（串行，QEMU 下并行会 OOM）====="
mkdir -p /work/armhf-native-dist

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

  # 正常情况下走仓库自带的 napi build；若 armhf 上 @napi-rs/cli 出问题
  # （比如某个平台专属工具没有 armv7l 版本），退回纯 cargo 构建。
  # 这些 addon 的 package.json main 直接指向 <addon>.node，不依赖生成的 JS 包装，
  # 所以把 cdylib 改名成 .node 即可。
  if ! npm run build; then
    echo "WARN: npm run build 失败，回退 cargo build --release"
    cargo build --release
    so_file="$(ls -1 target/release/lib*.so | head -n1)"
    cp "$so_file" "${addon}.node"
  fi
  if [ ! -s "${addon}.node" ]; then
    echo "ERROR: ${addon}.node 未生成"
    exit 1
  fi
  file "${addon}.node" || true
  cp "${addon}.node" /work/armhf-native-dist/
  cd /work
done

echo "===== 产物 ====="
ls -lh /work/armhf-native-dist

# 容器里以 root 写入，交还给 GitHub runner 用户，避免后续步骤权限问题
chown -R 1001:1001 /work/armhf-native-dist
echo "done"
