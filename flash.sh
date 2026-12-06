#!/bin/bash
# build.sh で作ったイメージを microSD に書き込み、config.env の内容を
# 初回起動設定 (cloud-init) として boot 領域に書き込む。
#
#   ./flash.sh                 書き込み先候補の一覧を表示
#   ./flash.sh disk4           disk4 にイメージを書き込み + 初回起動設定
#   ./flash.sh --config-only disk4   既に書き込み済みのカードの初回起動設定だけ更新
#   ./flash.sh --verify-only disk4   書き込みは飛ばして、検証 + 初回起動設定だけ行う
set -euo pipefail
cd "$(dirname "$0")"
die() { echo "エラー: $*" >&2; exit 1; }

CONFIG_ONLY=0 VERIFY_ONLY=0
case "${1:-}" in
  --config-only) CONFIG_ONLY=1; shift ;;
  --verify-only) VERIFY_ONLY=1; shift ;;   # 書き込みは飛ばして、検証と初回起動設定だけ行う
esac
DISK="${1:-}"; DISK="${DISK#/dev/}"

if [ -z "$DISK" ]; then
  echo "書き込み先のディスクを指定してください。例: ./flash.sh disk4"; echo
  diskutil list physical
  exit 1
fi
[[ "$DISK" =~ ^disk[0-9]+$ ]] || die "ディスク名は disk4 のような形式で指定してください: $DISK"

[ -f config.env ] || die "config.env がありません。cp config.env.example config.env して編集してください"
# shellcheck disable=SC1091
. ./config.env
IMG="out/${OUT_NAME:-raspios-fr24.img}"

# ---------- 書き込み先の安全確認 ----------
dinfo() { diskutil info -plist "/dev/$1" | plutil -extract "$2" raw - 2>/dev/null || true; }
[ "$(dinfo "$DISK" WholeDisk)" = true ] || die "$DISK はディスク全体ではありません"
[ "$(dinfo "$DISK" VirtualOrPhysical)" = Physical ] || die "$DISK は物理ディスクではありません"
PROTO="$(dinfo "$DISK" BusProtocol)"
if [ "$(dinfo "$DISK" Internal)" = true ] && [ "$PROTO" != "Secure Digital" ]; then
  die "$DISK は内蔵ディスクです (protocol: $PROTO)。書き込みません"
fi
SIZE="$(dinfo "$DISK" TotalSize)"
[ "$SIZE" -ge 7000000000 ] || die "$DISK は小さすぎます ($SIZE bytes)"
[ "$SIZE" -le 300000000000 ] || die "$DISK は 300GB を超えています。microSD ではなさそうなので中止します"
ROOT_DISK="$(diskutil info -plist / | plutil -extract ParentWholeDisk raw -)"
[ "$DISK" != "$ROOT_DISK" ] || die "$DISK は起動ディスクです"

echo "書き込み先: /dev/$DISK  $(dinfo "$DISK" MediaName)  $((SIZE / 1000000000)) GB  ($PROTO)"
diskutil list "/dev/$DISK"

# ---------- 設定値の検証 ----------
: "${PI_HOSTNAME:=adsb-pi}" "${PI_USER:=pi}" "${PI_PASSWORD:=}" "${WIFI_SSID:=}" "${WIFI_PASSWORD:=}"
: "${WIFI_COUNTRY:=JP}" "${TIMEZONE:=Asia/Tokyo}" "${LOCALE:=ja_JP.UTF-8}" "${KEYBOARD_LAYOUT:=jp}"
: "${ENABLE_SSH:=1}" "${SSH_PUBKEY:=}" "${AUTOLOGIN:=1}" "${FR24_KEY:=}" "${RECEIVER_LAT:=}" "${RECEIVER_LON:=}"
: "${FR24_POWER_BUTTONS:=1}"
[ -n "$PI_PASSWORD" ] && [ "$PI_PASSWORD" != "change-me" ] || die "config.env の PI_PASSWORD を設定してください"
[[ "$PI_USER" =~ ^[a-z][a-z0-9_-]*$ ]] || die "PI_USER が不正です"
[[ "$PI_HOSTNAME" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]] || die "PI_HOSTNAME が不正です"
[[ "$FR24_KEY" =~ ^[A-Za-z0-9]*$ ]] || die "FR24_KEY が不正です"
[[ "$FR24_POWER_BUTTONS" =~ ^[01]$ ]] || die "FR24_POWER_BUTTONS は 0 か 1 にしてください"
[[ "$RECEIVER_LAT$RECEIVER_LON" =~ ^[0-9.-]*$ ]] || die "RECEIVER_LAT / RECEIVER_LON が不正です"
[ -n "$WIFI_SSID" ] || echo "注意: WIFI_SSID が空です。Wi-Fi は起動後にデスクトップから設定してください"

if [ "$CONFIG_ONLY" = 0 ]; then
  [ -f "$IMG" ] || die "$IMG がありません。先に ./build.sh を実行してください"
  IMG_SIZE="$(stat -f %z "$IMG")"
  [ "$IMG_SIZE" -le "$SIZE" ] || die "イメージがカードより大きいです"
  # イメージ内のパーティション位置 (512 バイトセクタ)
  read -r BOOT_START_S < <(fdisk "$IMG" 2>/dev/null | sed -n 's/^ *\*\{0,1\}1:.*\[ *\([0-9]*\) *- *[0-9]*\].*/\1/p')
  read -r ROOT_START_S < <(fdisk "$IMG" 2>/dev/null | sed -n 's/^ *\*\{0,1\}2:.*\[ *\([0-9]*\) *- *[0-9]*\].*/\1/p')
  [[ "$BOOT_START_S" =~ ^[0-9]+$ ]] && [[ "$ROOT_START_S" =~ ^[0-9]+$ ]] || die "イメージのパーティション表を読めません"
  BOOT_START=$((BOOT_START_S * 512)); ROOT_START=$((ROOT_START_S * 512))

  if [ "$VERIFY_ONLY" = 0 ]; then
    echo
    echo "!!! /dev/$DISK の内容はすべて消去されます !!!"
    if [ "${FLASH_CONFIRM:-}" != "$DISK" ]; then
      read -r -p "続行するにはディスク名 ($DISK) を入力: " ans
      [ "$ans" = "$DISK" ] || die "中止しました"
    fi
    diskutil unmountDisk "/dev/$DISK"
    echo ">> 書き込み中 (sudo のパスワードを聞かれます)"
    sudo dd if="$IMG" of="/dev/r$DISK" bs=4m status=progress
    sync
    sleep 2
  fi

  # 検証。書き込み直後に macOS が boot 領域 (FAT) を自動マウントして .fseventsd 等を
  # 作るので全体のバイト照合はできない。macOS が触れない領域 (先頭と rootfs) は
  # バイト照合し、boot 領域はファイル単位で照合する。user-data と network-config は
  # このスクリプトが書き換えるファイルなので照合から外す (--verify-only でも通るように)。
  echo ">> 検証中: パーティション表と rootfs (バイト照合)"
  sudo /bin/bash -c '
    cmp -n "$1" "$3" "$4" && cmp -n "$(($5 - $2))" "$3" "$4" "$2" "$2"
  ' _ "$BOOT_START" "$ROOT_START" "$IMG" "/dev/r$DISK" "$IMG_SIZE" \
    || die "書き込み内容がイメージと一致しません (カード不良の可能性)"

  echo ">> 検証中: boot 領域 (ファイル照合)"
  diskutil mount "/dev/${DISK}s1" >/dev/null 2>&1 || true
  CARD_BOOT="$(dinfo "${DISK}s1" MountPoint)"
  [ -n "$CARD_BOOT" ] || die "boot 領域をマウントできません"
  ATTACH="$(hdiutil attach -readonly -nobrowse -plist "$IMG" 2>/dev/null)" || die "イメージをマウントできません"
  IMG_DEV="$(plutil -extract system-entities.0.dev-entry raw - <<<"$ATTACH" | sed 's/s[0-9]*$//')"
  IMG_BOOT="$(plutil -convert json -o - - <<<"$ATTACH" | /usr/bin/python3 -I -c 'import json,sys; print(next((e["mount-point"] for e in json.load(sys.stdin)["system-entities"] if "mount-point" in e), ""))')"
  RC=0
  [ -n "$IMG_BOOT" ] && diff -rq -x '.fseventsd' -x '.Spotlight-V100' -x '.Trashes' -x '._*' -x user-data -x network-config "$IMG_BOOT" "$CARD_BOOT" || RC=1
  hdiutil detach "$IMG_DEV" >/dev/null 2>&1 || true
  [ "$RC" = 0 ] || die "boot 領域の内容がイメージと一致しません"
  echo ">> 検証 OK"
fi

# ---------- boot 領域に cloud-init を書き込む ----------
BOOT_PART="${DISK}s1"
diskutil mount "/dev/$BOOT_PART" >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  BOOT_MNT="$(dinfo "$BOOT_PART" MountPoint)"
  [ -n "$BOOT_MNT" ] && break
  sleep 1; diskutil mount "/dev/$BOOT_PART" >/dev/null 2>&1 || true
done
[ -n "${BOOT_MNT:-}" ] && [ -f "$BOOT_MNT/cmdline.txt" ] || die "boot 領域をマウントできません ($BOOT_PART)"

# SHA-512 crypt ハッシュ (平文パスワードを SD に残さない)
pw_hash() {
  local h
  if h="$(openssl passwd -6 -stdin <<<"$PI_PASSWORD" 2>/dev/null)" && [[ "$h" == '$6$'* ]]; then
    echo "$h"; return
  fi
  docker run --rm -i debian:trixie-slim perl -e \
    'chomp($p=<STDIN>); @c=("a".."z","A".."Z",0..9); $s=join("",map{$c[rand@c]}1..16); print crypt($p,"\$6\$$s\$"),"\n"' \
    <<<"$PI_PASSWORD"
}
HASH="$(pw_hash)"
[[ "$HASH" == '$6$'* ]] || die "パスワードのハッシュ化に失敗しました (openssl も docker も使えません)"

SCRUB_CMD="cd /boot/firmware && echo '#cloud-config' > user-data && echo '# applied and removed at first boot' >> user-data && echo '{}' >> user-data && echo '# applied and removed at first boot' > network-config && sync"

yq() { printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"; }   # YAML の二重引用符文字列

{
  echo "#cloud-config"
  echo "hostname: $PI_HOSTNAME"
  echo "manage_etc_hosts: true"
  echo "timezone: $TIMEZONE"
  echo "locale: $LOCALE"
  echo "keyboard:"
  echo "  model: pc105"
  echo "  layout: $(yq "$KEYBOARD_LAYOUT")"
  echo "users:"
  echo "- name: $PI_USER"
  echo "  groups: users,adm,dialout,audio,netdev,video,plugdev,cdrom,games,input,gpio,spi,i2c,render,sudo"
  echo "  shell: /bin/bash"
  echo "  lock_passwd: false"
  echo "  passwd: $(yq "$HASH")"
  if [ -n "$SSH_PUBKEY" ]; then
    echo "  ssh_authorized_keys:"
    echo "  - $(yq "$SSH_PUBKEY")"
  fi
  echo "ssh_pwauth: true"
  if [ "$AUTOLOGIN" = 1 ]; then
    # userconf-pi はこのファイルがあるとデスクトップ自動ログインに設定する
    echo "write_files:"
    echo "- path: /var/lib/userconf-pi/autologin"
    echo "  content: ''"
  fi
  echo "runcmd:"
  echo "- [ raspi-config, nonint, do_wifi_country, $(yq "$WIFI_COUNTRY") ]"
  echo "- [ rfkill, unblock, wifi ]"
  [ "$ENABLE_SSH" = 1 ] && echo "- [ systemctl, enable, --now, ssh ]"
  [ -n "$RECEIVER_LAT" ] && [ -n "$RECEIVER_LON" ] && echo "- [ readsb-set-location, $(yq "$RECEIVER_LAT"), $(yq "$RECEIVER_LON") ]"
  if [ "$FR24_POWER_BUTTONS" = 1 ]; then echo "- [ fr24-power-buttons, 'on' ]"; else echo "- [ fr24-power-buttons, 'off' ]"; fi
  [ -n "$FR24_KEY" ] && echo "- [ fr24-set-key, $(yq "$FR24_KEY") ]"
  # 最後に、boot 領域 (FAT で誰でも読める) に残るパスワードのハッシュ・Wi-Fi パスワード・
  # FR24 共有キーを消す。中身は初回起動で適用済みなので、コメントだけのファイルに置き換える。
  echo "- [ sh, -c, $(yq "$SCRUB_CMD") ]"
} > "$BOOT_MNT/user-data"

{
  echo "network:"
  echo "  version: 2"
  if [ -n "$WIFI_SSID" ]; then
    echo "  wifis:"
    echo "    wlan0:"
    echo "      dhcp4: true"
    echo "      optional: true"
    echo "      regulatory-domain: $(yq "$WIFI_COUNTRY")"
    echo "      access-points:"
    if [ -n "$WIFI_PASSWORD" ]; then
      echo "        $(yq "$WIFI_SSID"):"
      echo "          password: $(yq "$WIFI_PASSWORD")"
    else
      echo "        $(yq "$WIFI_SSID"): {}"     # パスワード無しのネットワーク
    fi
  fi
} > "$BOOT_MNT/network-config"

rm -rf "$BOOT_MNT/.fseventsd" "$BOOT_MNT/.Spotlight-V100" 2>/dev/null || true
sync
echo ">> 初回起動設定を書き込みました: $BOOT_MNT/user-data, network-config"
diskutil eject "/dev/$DISK"
echo
echo "完了。microSD を Pi Zero 2 W に挿して起動してください (初回起動は数分かかります)。"
[ -n "$FR24_KEY" ] || echo "FR24 共有キー未設定: 起動後に Pi 上で  sudo fr24-signup"
