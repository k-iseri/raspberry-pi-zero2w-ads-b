#!/bin/bash
# 特権 Docker コンテナ (linux/arm64) の中で実行される。build.sh から呼ばれる。
#   /cache  : ベースイメージ (.img.xz)        (ro)
#   /scripts: このディレクトリ                 (ro)
#   /out    : 完成イメージの出力先
set -euo pipefail
: "${BASE_XZ:?}" "${OUT_NAME:?}" "${GROW_MB:=1024}"

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq xz-utils parted fdisk e2fsprogs dosfstools >/dev/null

WORK=/work/build.img
ROOT=/mnt/root
mkdir -p /work "$ROOT"

echo ">> 展開: $BASE_XZ"
xz -dc -T0 "/cache/$BASE_XZ" > "$WORK"

echo ">> rootfs を ${GROW_MB}MB 拡張"
truncate -s "+${GROW_MB}M" "$WORK"
parted -s "$WORK" resizepart 2 100% 2>/dev/null

# パーティションのバイトオフセット (コンテナ内では loopXpN が見えないので offset 指定で扱う)
part() { parted -ms "$WORK" unit B print | awk -F: -v n="$1" '$1==n{gsub("B","");print $2, $4}'; }
read -r BOOT_START BOOT_SIZE < <(part 1)
read -r ROOT_START ROOT_SIZE < <(part 2)

loop_attach() { # offset size -> /dev/loopN
  local dev
  dev=$(losetup -f)
  [ -b "$dev" ] || mknod "$dev" b 7 "${dev#/dev/loop}"
  losetup -o "$1" --sizelimit "$2" "$dev" "$WORK"
  echo "$dev"
}

LOOP_ROOT="" LOOP_BOOT=""
cleanup() {
  set +e
  for m in dev/pts dev proc sys run boot/firmware ""; do
    mountpoint -q "$ROOT/$m" && umount "$ROOT/$m"
  done
  [ -n "$LOOP_BOOT" ] && losetup -d "$LOOP_BOOT"
  [ -n "$LOOP_ROOT" ] && losetup -d "$LOOP_ROOT"
}
trap cleanup EXIT

LOOP_ROOT=$(loop_attach "$ROOT_START" "$ROOT_SIZE")
e2fsck -fy "$LOOP_ROOT" >/dev/null || [ $? -le 1 ]
resize2fs "$LOOP_ROOT" >/dev/null
mount "$LOOP_ROOT" "$ROOT"
LOOP_BOOT=$(loop_attach "$BOOT_START" "$BOOT_SIZE")
mount "$LOOP_BOOT" "$ROOT/boot/firmware"

mount -t proc proc "$ROOT/proc"
mount -t sysfs sys "$ROOT/sys"
mount --bind /dev "$ROOT/dev"
mount --bind /dev/pts "$ROOT/dev/pts"
mount -t tmpfs tmpfs "$ROOT/run"

# chroot 内で名前解決できるようにする (元の resolv.conf は後で戻す)
RESOLV="$ROOT/etc/resolv.conf"
mv "$RESOLV" "$RESOLV.orig" 2>/dev/null || true
cp /etc/resolv.conf "$RESOLV"

# scripts/rootfs/ 以下のファイルを、そのままの配置でイメージにコピーする
echo ">> rootfs ファイルをコピー"
cp -r --no-preserve=mode,ownership /scripts/rootfs/. "$ROOT/"
(cd /scripts/rootfs && find usr/local/bin usr/local/sbin -type f 2>/dev/null) | while read -r f; do chmod 755 "$ROOT/$f"; done

echo ">> chroot でプロビジョニング"
install -m 755 /scripts/provision-chroot.sh "$ROOT/tmp/provision.sh"
chroot "$ROOT" /usr/bin/env -i \
  PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root \
  EXTRA_PACKAGES="${EXTRA_PACKAGES:-}" GEN_LOCALES="${GEN_LOCALES:-}" FULL_UPGRADE="${FULL_UPGRADE:-0}" INSTALL_TAR1090="${INSTALL_TAR1090:-1}" \
  /bin/bash /tmp/provision.sh
rm -f "$ROOT/tmp/provision.sh"

rm -f "$RESOLV"
[ -e "$RESOLV.orig" ] || [ -L "$RESOLV.orig" ] && mv "$RESOLV.orig" "$RESOLV"

echo ">> rootfs 空き容量:"; df -h "$ROOT" | tail -1
# 未使用ブロックを解放してイメージをスパースにする
fstrim "$ROOT" 2>/dev/null || true
cleanup; trap - EXIT
LOOP_ROOT="" LOOP_BOOT=""

echo ">> 出力: /out/$OUT_NAME"
cp --sparse=always "$WORK" "/out/$OUT_NAME.tmp"
mv "/out/$OUT_NAME.tmp" "/out/$OUT_NAME"
sync
echo ">> 完了"
