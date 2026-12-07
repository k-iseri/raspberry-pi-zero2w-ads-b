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
# readsb のポート (30001-30005, 30104) は Pi の中だけで待ち受ける。LAN に開けたままだと、
# 入力ポートに偽の機体データを流し込まれ、それが FR24 に送られてしまう。
# fr24feed は 127.0.0.1:30005、tar1090 は /run/readsb のファイルを読むので影響しない。
sed -i 's/^NET_OPTIONS="--net /NET_OPTIONS="--net --net-bind-address 127.0.0.1 /' /etc/default/readsb
grep -q -- '--net-bind-address 127.0.0.1' /etc/default/readsb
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
#   sudo fr24-set-key              今 ini に入っているキーを維持し、受信機まわりの設定だけ正しい内容に戻す
#   新規登録は fr24-signup を使う (fr24feed --signup を直接実行すると SSL connect error になる)
cat > /usr/local/sbin/fr24-set-key <<'EOF'
#!/bin/bash
set -euo pipefail
f=/etc/fr24feed.ini
key="${1:-$(tr -d '\r' < "$f" 2>/dev/null | sed -n 's/^fr24key="\{0,1\}\([A-Za-z0-9]*\).*/\1/p' | head -1)}"
if [ "${1:-}" = "-h" ] || ! [[ "$key" =~ ^[A-Za-z0-9]+$ ]]; then
  echo "usage: sudo fr24-set-key [FR24 sharing key]" >&2
  echo "  共有キーが未設定です。先に sudo fr24-signup で取得するか、キーを引数で渡してください。" >&2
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

# FR24 への新規登録: sudo fr24-signup
# /etc/fr24feed.ini に host= の行があると、登録ウィザードが FR24 のサーバーではなく
# そこ (readsb の 127.0.0.1:30005) へ HTTPS 接続しようとして "SSL connect error" になる。
# そのため host= の無い一時ファイルで登録し、発行されたキーだけを fr24-set-key で反映する。
cat > /usr/local/sbin/fr24-signup <<'EOF'
#!/bin/bash
set -uo pipefail
[ "$(id -u)" = 0 ] || { echo "sudo fr24-signup で実行してください" >&2; exit 1; }
FR24FEED="${FR24FEED:-fr24feed}"
NEW="$(mktemp /tmp/fr24-signup.XXXXXX)"
rm -f "$NEW"
trap 'rm -f "$NEW"' EXIT

cat <<'MSG'

Flightradar24 に登録します。質問には次のように答えてください (詳細は README)。

  Step 1.1  メールアドレス      FR24 アカウントのアドレス
  Step 1.2  共有キー            新規なら何も入れず Enter
  Step 1.3  MLAT                no
  Step 3.A/B/C  アンテナ位置    緯度、経度、海抜高度 (フィート = m × 3.281)
  autoconfig                    no
  Step 4.1  受信機              ModeS Beast
  Step 4.2  接続方法            Network connection
  Step 4.3A/B  ホストとポート   127.0.0.1 と 30005
  Step 5.x  追加のデータ出力    no

"Saving settings" のあと画面が止まったままになったら、Ctrl-C を 1 回押してください。

MSG

systemctl stop fr24feed 2>/dev/null || true
trap ':' INT          # Ctrl-C はウィザードだけを止め、このスクリプトは続ける
"$FR24FEED" --signup --adsb --config-file="$NEW"
trap - INT
echo

key=""
[ -f "$NEW" ] && key="$(tr -d '\r' < "$NEW" | sed -n 's/^fr24key="\([0-9A-Za-z]\{1,\}\)".*/\1/p' | head -n 1)"
if [ -z "$key" ]; then
  echo "共有キーは発行されませんでした。何も変更していません。もう一度 sudo fr24-signup を実行してください。" >&2
  exit 1
fi
echo "共有キーが発行されました: $key"
echo "(作り直すときのために、Mac 側の config.env の FR24_KEY にも控えておいてください)"
rm -f "$NEW"
exec /usr/local/sbin/fr24-set-key "$key"
EOF
chmod 755 /usr/local/sbin/fr24-signup

# --- 状態ページのボタンで Pi の電源を操作する ---
# http://<host>:8754 の Terminate software -> シャットダウン、Restart software -> 再起動。
# 初期状態は無効。有効・無効は sudo fr24-power-buttons on|off (flash.sh が config.env の
# FR24_POWER_BUTTONS に従って初回起動時に設定する)。
cat > /usr/local/sbin/fr24-power-hook <<'EOF'
#!/bin/bash
# fr24feed.service の ExecStopPost から呼ばれる。状態ページ (http://<host>:8754) のボタンで
# fr24feed が自分から終了したときだけ、Pi 本体の電源操作に変換する。
#   Terminate software -> シャットダウン      Restart software -> 再起動
# 有効・無効: sudo fr24-power-buttons on|off   (設定は /etc/default/fr24-power-buttons)
FR24_POWER_BUTTONS=0
[ -r /etc/default/fr24-power-buttons ] && . /etc/default/fr24-power-buttons
[ "$FR24_POWER_BUTTONS" = 1 ] || exit 0

# systemctl stop / restart (fr24-set-key、fr24feed の自動更新、OS のシャットダウンなど) では
# 何もしない。そのときは systemd に fr24feed.service のジョブがあり、ボタンで自分から
# 終了したときは無い。
systemctl list-jobs --no-legend 2>/dev/null | grep -q 'fr24feed\.service' && exit 0
case "$(systemctl is-system-running 2>/dev/null)" in stopping) exit 0 ;; esac
# 異常終了 (クラッシュ、シグナル) は対象外。これまでどおり systemd が起動し直す
[ "${SERVICE_RESULT:-}" = success ] && [ "${EXIT_CODE:-}" = exited ] || exit 0

# fr24feed は終了時の最終行に、Terminate なら "Terminated successfully"、
# Restart なら "Terminated successfully, restarting" を出す
journalctl --sync 2>/dev/null
last="$(journalctl -o cat --no-pager -n 20 _SYSTEMD_INVOCATION_ID="${INVOCATION_ID:-none}" 2>/dev/null | tr -d '\r' | grep 'Terminated successfully' | tail -n 1)"
run="${FR24_POWER_TEST_CMD:-systemctl --no-block}"   # FR24_POWER_TEST_CMD は試験用
case "$last" in
  *"Terminated successfully, restarting"*)
    logger -t fr24-power-hook "Restart software が押されました -> 再起動します"
    $run reboot ;;
  *"Terminated successfully")
    logger -t fr24-power-hook "Terminate software が押されました -> シャットダウンします"
    $run poweroff ;;
esac
exit 0
EOF
chmod 755 /usr/local/sbin/fr24-power-hook

install -d /etc/systemd/system/fr24feed.service.d
cat > /etc/systemd/system/fr24feed.service.d/power-buttons.conf <<'EOF'
[Service]
ExecStopPost=+/usr/local/sbin/fr24-power-hook
EOF
echo 'FR24_POWER_BUTTONS=0' > /etc/default/fr24-power-buttons

cat > /usr/local/sbin/fr24-power-buttons <<'EOF'
#!/bin/bash
# 状態ページ (:8754) のボタンで Pi の電源を操作する機能の切り替え
f=/etc/default/fr24-power-buttons
case "${1:-status}" in
  on)  echo 'FR24_POWER_BUTTONS=1' > "$f" || exit 1 ;;
  off) echo 'FR24_POWER_BUTTONS=0' > "$f" || exit 1 ;;
  status) ;;
  *) echo "usage: sudo fr24-power-buttons on|off|status" >&2; exit 1 ;;
esac
if grep -qs '^FR24_POWER_BUTTONS=1' "$f"; then
  echo "有効: Terminate software -> シャットダウン / Restart software -> 再起動"
else
  echo "無効: どちらのボタンも fr24feed だけを再起動します"
fi
EOF
chmod 755 /usr/local/sbin/fr24-power-buttons

# Restart software 用の見張り (ファイル本体は scripts/rootfs/ からコピー済み)。
# Restart では fr24feed のプロセスが終了せず、上の ExecStopPost では検知できないため、
# ログの "Terminated successfully, restarting" を見張って再起動する。
systemctl enable fr24-restart-watch.service

# --- 見張りとセキュリティ更新 (ファイル本体は scripts/rootfs/ からコピー済み) ---
# 受信の見張り: readsb が動いているのに受信が止まったら再起動する (adsb-watchdog)
# (本体が固まったときの自動再起動は Raspberry Pi OS 標準の
#  /usr/lib/systemd/system.conf.d/40-rpi-enable-watchdog.conf が 1 分で有効にしているので、足さない)
systemctl enable adsb-watchdog.timer
# Debian のセキュリティ更新を毎日自動で適用する。設定は /etc/apt/apt.conf.d/20auto-upgrades
$APT install unattended-upgrades
rm -f /etc/apt/apt.conf.d/20auto-upgrades.ucf-dist   # パッケージ既定の設定の写し (不要)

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
echo "  watchdog : $(systemctl is-enabled adsb-watchdog.timer 2>&1), unattended-upgrades $(dpkg-query -W -f='${Version}' unattended-upgrades)"
