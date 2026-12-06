#!/bin/bash
# Raspberry Pi OS (trixie/arm64) の rootfs に chroot した状態で実行される。
# ADS-B 受信 + Flightradar24 フィード一式を焼き込む:
#   readsb   : RTL-SDR デコーダー (ソースからビルド。Debian 版は RTL-SDR 非対応のため)
#   fr24feed : FR24 公式フィーダー (readsb の Beast 出力 127.0.0.1:30005 を読む)
#   tar1090  : ローカル地図 http://<host>/tar1090/ (任意)
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
umask 022

: "${EXTRA_PACKAGES:=}" "${GEN_LOCALES:=}" "${FULL_UPGRADE:=0}" "${INSTALL_TAR1090:=1}"
: "${READSB_BRANCH:=stale}"   # wiedehopf/readsb の安定ブランチ
# Pi Zero 2 W (Cortex-A53) 向け。ビルドホスト (Mac) の -march=native は絶対に使わない
: "${READSB_CFLAGS:=-O2 -mcpu=cortex-a53}"

# chroot 内ではサービスを起動させない
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
chmod +x /usr/sbin/policy-rc.d
trap 'rm -f /usr/sbin/policy-rc.d' EXIT

APT="apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"

# --- Flightradar24 公式 APT リポジトリ ---
# FR24 の署名鍵はサブキー束縛署名が SHA1 のため、trixie の apt (sqv) の既定ポリシー
# (SHA1 は 2026-02-01 まで) では拒否される。署名検証そのものは維持したまま、
# SHA1 の第二原像耐性の期限だけを延長する (trusted=yes で検証を切るよりも安全)。
install -d -m 0755 /etc/crypto-policies/back-ends
sed 's/^\(sha1\.second_preimage_resistance *= *\)[0-9-]*/\12030-02-01/' \
  /usr/share/apt/default-sequoia.config > /etc/crypto-policies/back-ends/apt-sequoia.config

install -d -m 0755 /etc/apt/keyrings
wget -qO- https://repo-feed.flightradar24.com/flightradar24.pub \
  | gpg --dearmor --yes -o /etc/apt/keyrings/flightradar24.gpg
echo "deb [signed-by=/etc/apt/keyrings/flightradar24.gpg] https://repo-feed.flightradar24.com flightradar24 raspberrypi-stable" \
  > /etc/apt/sources.list.d/fr24feed.list

apt-get update
[ "$FULL_UPGRADE" = 1 ] && $APT full-upgrade

# shellcheck disable=SC2086
$APT install --no-install-recommends \
  git gcc make pkg-config libc6-dev libusb-1.0-0-dev libncurses-dev zlib1g-dev libzstd-dev \
  librtlsdr-dev librtlsdr0 rtl-sdr lighttpd jq curl $EXTRA_PACKAGES

# --- readsb ---
SRC=/usr/local/share/adsb-wiki/readsb-install/git   # wiedehopf のスクリプトと同じ場所 (後で更新しやすい)
mkdir -p "$(dirname "$SRC")"
git clone --depth 1 --single-branch --branch "$READSB_BRANCH" https://github.com/wiedehopf/readsb.git "$SRC"
make -C "$SRC" -j"$(nproc)" RTLSDR=yes OPTIMIZE="$READSB_CFLAGS"
install -m 755 "$SRC/readsb" "$SRC/viewadsb" /usr/bin/
install -m 644 "$SRC/debian/readsb.service" /lib/systemd/system/readsb.service
install -m 644 "$SRC/debian/readsb.default" /etc/default/readsb
make -C "$SRC" clean >/dev/null

if ! id -u readsb >/dev/null 2>&1; then
  adduser --system --no-create-home readsb
  adduser readsb plugdev   # SDR へのアクセス (udev ルール経由)
  adduser readsb dialout
fi
systemctl enable readsb

# RTL-SDR を DVB-T チューナーとしてカーネルに掴ませない
cat > /etc/modprobe.d/blacklist-rtlsdr-adsb.conf <<'EOF'
blacklist dvb_usb_rtl28xxu
blacklist dvb_usb_v2
blacklist rtl2832
blacklist rtl2832_sdr
blacklist rtl2830
blacklist r820t
EOF

# 受信地点の設定: sudo readsb-set-location <緯度> <経度>
cat > /usr/local/bin/readsb-set-location <<'EOF'
#!/bin/bash
set -euo pipefail
lat=$(tr -cd '[:digit:].-' <<<"${1:-}"); lon=$(tr -cd '[:digit:].-' <<<"${2:-}")
if [ -z "$lat" ] || [ -z "$lon" ]; then echo "usage: sudo readsb-set-location 35.6812 139.7671" >&2; exit 1; fi
f=/etc/default/readsb
sed -i -E -e 's/ ?--(lat|lon) [^ "]*//g' -e "s/^DECODER_OPTIONS=\"/DECODER_OPTIONS=\"--lat $lat --lon $lon /" "$f"
systemctl restart readsb 2>/dev/null || true
grep ^DECODER_OPTIONS "$f"
EOF
chmod 755 /usr/local/bin/readsb-set-location

# ゲインの設定: sudo readsb-gain auto | 49.6 | 38.6 ...
cat > /usr/local/bin/readsb-gain <<'EOF'
#!/bin/bash
set -euo pipefail
g="${1:-}"
[[ "$g" =~ ^(auto|-?[0-9]+(\.[0-9]+)?)$ ]] || { echo "usage: sudo readsb-gain auto|<dB>  (例: 49.6)" >&2; exit 1; }
f=/etc/default/readsb
sed -i -E "/^RECEIVER_OPTIONS=/ s/--gain[ =][^ \"]*/--gain $g/" "$f"
systemctl restart readsb 2>/dev/null || true
grep ^RECEIVER_OPTIONS "$f"
EOF
chmod 755 /usr/local/bin/readsb-gain

# --- tar1090 (ローカル地図) ---
if [ "$INSTALL_TAR1090" = 1 ]; then
  curl -fsSL -o /tmp/tar1090-install.sh https://raw.githubusercontent.com/wiedehopf/tar1090/master/install.sh
  bash /tmp/tar1090-install.sh /run/readsb
  rm -f /tmp/tar1090-install.sh
  systemctl enable tar1090 lighttpd
fi

# --- fr24feed ---
$APT install fr24feed
cat > /etc/fr24feed.ini <<'EOF'
receiver="beast-tcp"
host="127.0.0.1:30005"
fr24key=""
bs="no"
raw="no"
mlat="no"
mlat-without-gps="no"
logmode="1"
EOF
chmod a+rw /etc/fr24feed.ini
# 共有キー未設定のまま起動するとリスタートループになるので、キー設定時に有効化する
systemctl disable fr24feed 2>/dev/null || true
systemctl disable fr24uat-feed 2>/dev/null || true

# fr24feed.ini を「readsb の Beast 出力を読む」既知の正しい内容で書き直し、サービスを有効化する。
#   sudo fr24-set-key <共有キー>   キーを指定して設定
#   sudo fr24-set-key              今 ini に入っているキーを維持 (fr24feed --signup の直後に使う。
#                                  signup ウィザードが受信機設定を書き換えても元に戻せる)
cat > /usr/local/sbin/fr24-set-key <<'EOF'
#!/bin/bash
set -euo pipefail
f=/etc/fr24feed.ini
key="${1:-$(tr -d '\r' < "$f" 2>/dev/null | sed -n 's/^fr24key="\{0,1\}\([A-Za-z0-9]*\).*/\1/p' | head -1)}"
if [ "${1:-}" = "-h" ] || ! [[ "$key" =~ ^[A-Za-z0-9]+$ ]]; then
  echo "usage: sudo fr24-set-key [FR24 sharing key]" >&2
  echo "  共有キーが未設定です。先に sudo fr24feed --signup で取得するか、キーを引数で渡してください。" >&2
  exit 1
fi
cat > "$f" <<INI
receiver="beast-tcp"
host="127.0.0.1:30005"
fr24key="$key"
bs="no"
raw="no"
mlat="no"
mlat-without-gps="no"
logmode="1"
INI
chmod a+rw "$f"
systemctl enable fr24feed
systemctl restart fr24feed 2>/dev/null || true
echo "fr24feed を設定しました (key: ${key:0:4}...)。状態確認: fr24feed-status / http://localhost:8754"
EOF
chmod 755 /usr/local/sbin/fr24-set-key

# --- ロケールを事前生成 (初回起動を速くする) ---
for l in $GEN_LOCALES; do
  sed -i "s/^# *\(${l//./\\.} \)/\1/" /etc/locale.gen
done
[ -n "$GEN_LOCALES" ] && locale-gen

apt-get clean
rm -rf /var/lib/apt/lists/*
echo "provision: OK"
echo "  readsb   : $(/usr/bin/readsb --version 2>&1 | head -1)"
echo "  fr24feed : $(dpkg-query -W -f='${Version}' fr24feed)"
echo "  services : $(systemctl is-enabled readsb lighttpd tar1090 fr24feed 2>&1 | tr '\n' ' ')"
