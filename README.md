# Raspberry Pi Zero 2 W — デスクトップ + Flightradar24 フィーダー

Raspberry Pi OS(64-bit デスクトップ、Debian 13 "Trixie")に ADS-B 受信とFlightradar24(FR24)へのフィードを焼き込んだ microSD イメージを作るためのスクリプト一式と、起動後のセットアップ手順です。

## 構成

| 役割 | ソフト | 設定ファイル | 確認用 URL |
|---|---|---|---|
| RTL-SDR で 1090MHz を受信・デコード | readsb | `/etc/default/readsb` | — |
| FR24 へ送信 | fr24feed | `/etc/fr24feed.ini` | `http://adsb-pi.local:8754` |
| ローカル地図 | tar1090 | `/etc/default/tar1090` | `http://adsb-pi.local/tar1090/` |

データの流れは「RTL-SDR ドングル → readsb → (127.0.0.1:30005) → fr24feed → FR24」です。
`adsb-pi` の部分は `config.env` の `PI_HOSTNAME` に合わせて読み替えてください。Pi 本体のデスクトップからは `localhost` でも開けます。

**緯度経度は 2 か所にあります。** 混同しやすいので先に書いておきます。

- **FR24 側の受信地点**: FR24 のサーバーに登録される値。サインアップ時に入力します。
- **readsb 側の受信地点**: Pi の中だけで使う値。ローカル地図の中心・距離表示・受信範囲の描画に使います。FR24 へのフィードには影響しません。

---

## 1. microSD を作る(Mac)

```sh
./build.sh                         # イメージを作る → out/raspios-fr24.img
cp config.env.example config.env   # 設定を書く(下の表)
./flash.sh                         # 書き込み先の候補を表示
./flash.sh disk4                   # 書き込み(disk4 は例。必ず一覧で確認)
```

`config.env` の主な項目:

| 項目 | 内容 |
|---|---|
| `PI_USER` / `PI_PASSWORD` | ログインユーザーとパスワード(必須) |
| `WIFI_SSID` / `WIFI_PASSWORD` | Wi-Fi。Zero 2 W は **2.4GHz のみ** |
| `FR24_KEY` | FR24 の共有キー。持っていれば書く。無ければ空のまま(→ 3-B) |
| `RECEIVER_LAT` / `RECEIVER_LON` | readsb 側の受信地点(10 進)。空でも動く |
| `AUTOLOGIN` | 1 なら電源投入でデスクトップまで自動ログイン |

書き込み済みのカードの設定だけ直したいときは、**一度も起動していないカードに限り** `./flash.sh --config-only disk4` で上書きできます(設定は初回起動時に一度だけ適用されます)。

設定は boot 領域(Mac からも読める FAT 領域)の `user-data` と `network-config` に書かれます。パスワードのハッシュ、Wi-Fi パスワード、FR24 共有キーを含むので、**初回起動の最後に Pi が自動で中身を消します。**

## 2. 初回起動

1. microSD を挿し、RTL-SDR ドングルを USB(OTG アダプタ経由)に接続して電源を入れます。
2. 初回は領域拡張と初期設定で再起動を挟み、デスクトップが出るまで数分かかります。
3. 以降の操作は、Pi のデスクトップでターミナルを開くか、Mac から SSH で行います。

```sh
ssh pi@adsb-pi.local        # pi は PI_USER
```

## 3. Flightradar24 のセットアップ

### 3-A. 共有キーを `config.env` に書いておいた場合

何もしなくても初回起動時にフィードが始まります。「4. 動作確認」へ進んでください。

### 3-B. 共有キーが無い場合(新規登録)

事前に、アンテナ位置の **緯度・経度(10 進、小数 4 桁)** と **海抜高度(フィート)** を調べておきます。

- 緯度経度: Google マップで地点を右クリックすると表示されます(例: `35.6812, 139.7671`)。
- 高度: 地面の標高 + アンテナの設置高さ。フィート = メートル × 3.281(例: 40m → 131ft)。国土地理院の地理院地図で標高を調べられます。

Pi 上で登録用のコマンドを実行します。

```sh
sudo fr24-signup
```

| 質問 | 答え |
|---|---|
| Step 1.1 メールアドレス | FR24 アカウントのメールアドレス(同じアドレスだとフィーダー特典がそのアカウントに付きます) |
| Step 1.2 共有キー | 新規なら空のまま Enter |
| Step 1.3 MLAT に参加するか | `no`(この構成では MLAT を使いません) |
| Step 3.A / 3.B / 3.C | 緯度 / 経度 / 高度(フィート) |
| autoconfig を使うか | `no` |
| Step 4.1 受信機の種類 | ModeS Beast を選ぶ |
| Step 4.2 接続方法 | Network を選ぶ |
| Step 4.3A / 4.3B | `127.0.0.1` / `30005` |
| Step 5.x RAW / Basestation フィード | すべて `no` |

- **「Saving settings」のあと画面が止まったままになったら、Ctrl-C を 1 回押します。** 発行されたキーが `/etc/fr24feed.ini` に書き込まれ、fr24feed が起動します。
- Step 4 以降は答えを間違えても構いません。受信機まわりの設定は、ウィザードの答えではなく、あらかじめ入っている正しい内容が使われます。
- 途中でやり直したいときは Ctrl-C で抜けて、もう一度 `sudo fr24-signup` を実行します。

> **`sudo fr24feed --signup` を直接実行しないでください。** 標高を入力したあとで「SSL connect error」になります。`/etc/fr24feed.ini` に `host="127.0.0.1:30005"`(readsb の出力先)の行があると、ウィザードが FR24 のサーバーではなくそこへ接続しようとするためです。`fr24-signup` は `host=` の無い一時ファイルで登録し、発行されたキーだけを本来の設定に書き写します。

共有キーは `/etc/fr24feed.ini` の `fr24key` に入り、登録メールアドレスにも届きます。**作り直すときに必要なので控えておき、`config.env` の `FR24_KEY` にも書いておいてください。**

## 4. 動作確認

まとめて見るには次のコマンドを使います(sudo は不要)。FR24 との接続、受信メッセージ数と最大受信距離、各サービスの状態、温度、電圧低下の有無、メモリとスワップを一度に表示します。

```sh
adsb-status
```

個別に見る場合:

```sh
fr24feed-status                 # FR24 との接続状況
systemctl status readsb         # デコーダー
viewadsb                        # 受信中の機体一覧をターミナルに表示 (q で終了)
```

`fr24feed-status` で次のように出れば成功です。

```
FR24 Link: connected [UDP]
FR24 Radar: T-XXXX123           ← あなたのレーダーコード
Receiver: connected (… MSGS/… SYNC)
```

- ブラウザで `http://adsb-pi.local:8754` を開くと fr24feed の状態ページが見られます。
- `http://adsb-pi.local/tar1090/` で受信中の機体が地図に出ます。
- FR24 のサイトでは、ログインして「My data sharing」から自分の受信機の統計が見られます(反映まで少し時間がかかります)。

うまくいかないときのログ:

```sh
journalctl -u fr24feed -n 50 --no-pager
journalctl -u readsb -n 50 --no-pager
```

| 症状 | 見るところ |
|---|---|
| `Receiver: down` / 地図に機体が出ない | ドングルが認識されているか `lsusb`。`journalctl -u readsb` に `no supported devices found` が出ていないか。挿し直して `sudo systemctl restart readsb` |
| `FR24 Link: unknown` や `fr24feed` が inactive | キー未設定。`sudo fr24-set-key <キー>` |
| ネットにつながらない | `nmcli device status`。Wi-Fi が 2.4GHz か確認 |

---

## 5. あとから変更する

### 受信地点(別の場所に移すとき)

変えるのは 2 か所です。標高を持っているのは FR24 側だけです。

**1. Pi 側(ローカル地図の中心と距離表示)** — 緯度と経度だけです。実行するとその場で反映され、何度でも変えられます。

```sh
sudo readsb-set-location 35.6812 139.7671     # 緯度 経度
```

**2. FR24 側(緯度・経度・標高)** — サインアップ時の値が FR24 のサーバーに登録されています。Pi の中の設定ファイルを変えても変わりません。方法は 3 つあり、上から順に試します。

1. **FR24 のサイトで編集する**: <https://www.flightradar24.com/account/data-sharing> にログインし、自分の受信機の位置を編集します。
2. **登録をやり直す**: Pi で次を実行し、Step 1.2 で今の共有キーを入力します。Step 3 で新しい緯度・経度・標高(フィート = m × 3.281)を入れます。

   ```sh
   sudo fr24-signup
   ```

3. **サポートに依頼する**: support@fr24.com に、レーダーコード(`fr24feed-status` の `FR24 Radar:` に出る `T-XXXX123` の形式)と新しい緯度・経度・標高を伝えます。

1 と 2 は未確認です。サイトに編集欄があるかどうか、既存のキーを入れたときにウィザードが位置を聞き直すかどうかは、実際には試していません。位置の質問が出なかった場合は 3 が確実です。

**あわせて必要なこと**

- **Wi-Fi**: 移動先の回線に接続し直します。デスクトップ右上のネットワークアイコンか、`sudo nmtui` で設定します(2.4GHz のみ対応)。
- **確認**: `fr24feed-status` で `FR24 Link: connected` が出ていれば、フィードは再開しています。
- **`config.env`**: Mac 側の `RECEIVER_LAT` と `RECEIVER_LON` も新しい値にしておくと、次にカードを作り直したときに合います。

### FR24 共有キー

```sh
sudo fr24-set-key 0123456789abcdef      # 別のキーに差し替え
grep fr24key /etc/fr24feed.ini          # 今のキーを見る
```

### 受信ゲイン

初期値は自動(`auto`)です。近くに空港があって強すぎる場合などに下げます。

```sh
sudo readsb-gain auto
sudo readsb-gain 38.6
```

### fr24feed のその他の設定

`/etc/fr24feed.ini` を編集して再起動します。`http://adsb-pi.local:8754` の Settings からも変更できます。

```sh
sudo nano /etc/fr24feed.ini
sudo systemctl restart fr24feed
```

`receiver="beast-tcp"` と `host="127.0.0.1:30005"` は変えないでください。壊してしまったら `sudo fr24-set-key` で元に戻ります。

### Wi-Fi・ホスト名・パスワードなど

| 変えたいもの | 方法 |
|---|---|
| Wi-Fi | デスクトップ右上のネットワークアイコン、または `sudo nmtui` |
| ホスト名・自動ログイン・言語・キーボード | メニュー →「設定」→「Raspberry Pi の設定」、または `sudo raspi-config` |
| パスワード | `passwd` |

### 状態ページのボタンで Pi をシャットダウン・再起動する

`http://adsb-pi.local:8754` のボタンを、Pi 本体の電源操作として使えます。Zero 2 W には電源ボタンが無いので、電源を抜く前にブラウザから安全に止められます。

| ボタン | 有効のとき | 無効のとき |
|---|---|---|
| Terminate software | Pi をシャットダウン | fr24feed だけ再起動 |
| Restart software | Pi を再起動 | fr24feed だけ再起動 |

初期値は `config.env` の `FR24_POWER_BUTTONS`(1 で有効)で決まります。あとから Pi 上で切り替えられます。

```sh
sudo fr24-power-buttons on        # 有効にする
sudo fr24-power-buttons off       # 無効にする
sudo fr24-power-buttons status    # 今の設定を見る
```

- シャットダウンしたあとは、緑の LED の点滅が止まって消えてから電源を抜きます。再開するには電源を入れ直します。
- 状態ページにはパスワードがありません。有効にすると、同じネットワークにいる人は誰でも Pi を止められます。
- `sudo systemctl restart fr24feed`、`sudo fr24-set-key`、fr24feed の自動更新、fr24feed の異常終了では、Pi は止まりません。
- 有効のときに、状態ページの Settings で設定を保存して fr24feed が再起動する場合も、Restart software と同じ扱いになって Pi が再起動します。
- 有効のときに fr24feed を `kill` や `pkill` で終了させると、Terminate と同じ扱いになって Pi がシャットダウンします。fr24feed だけを再起動したいときは `sudo systemctl restart fr24feed` を使ってください。

### フィードを止める・再開する

```sh
sudo systemctl disable --now fr24feed     # 止める
sudo systemctl enable --now fr24feed      # 再開
```

## 6. 見張りと自動更新

無人で動かし続けるための仕組みが 3 つあります。どれも設定なしで動きます。

| 仕組み | 動作 | 止め方 |
|---|---|---|
| 受信の見張り | readsb が動いているのに新しいメッセージが 30 分間 1 通も来なければ、readsb を再起動する(5 分おきに確認) | `sudo systemctl disable --now adsb-watchdog.timer` |
| 本体の見張り | Pi 本体が固まって 1 分応答しなければ、ハードウェアが自動で再起動する。Raspberry Pi OS に標準で入っている仕組みで、このイメージで足したものではない | `/etc/systemd/system.conf.d/` に `RuntimeWatchdogSec=off` を書いたファイル(名前は `50-` 以降で始める)を置いて再起動 |
| 自動更新 | Debian のセキュリティ更新と安定版の更新を毎日自動で適用する。自動では再起動しない | `/etc/apt/apt.conf.d/20auto-upgrades` の 2 行を `"0"` にする |

- 受信の見張りの分数は `/etc/default/adsb-watchdog` の `STALL_MINUTES` で変えられます。深夜に機体がまったく飛ばない地域では、何も問題がなくても再起動がかかることがあります(再起動しても数秒で受信に戻るので害はありません)。再起動の記録は `journalctl -t adsb-watchdog` か `adsb-status` で見られます。
- 自動更新の対象は Debian 本体のパッケージだけです。Raspberry Pi 独自のもの(カーネル、ファームウェア、デスクトップ)は対象外なので、ときどき下の手動更新を行ってください。fr24feed は自前の仕組みで毎日更新を確認します。

## 7. 更新

```sh
sudo apt update && sudo apt full-upgrade      # OS と fr24feed
```

readsb と tar1090 は apt ではなくソースから入れているので、更新したいときは配布元のスクリプトを Pi 上で実行します(Zero 2 W ではビルドに 10 分以上かかります)。設定(`/etc/default/readsb`)は保持されます。

```sh
sudo bash -c "$(wget -O - https://github.com/wiedehopf/adsb-scripts/raw/master/readsb-install.sh)"
```

## 補足

- **readsb のポート**: 30001〜30005 と 30104 は Pi の中(127.0.0.1)だけで待ち受けます。LAN に開けると、入力ポートに偽の機体データを流し込まれて FR24 に送られてしまうためです。別の PC から Beast 出力(30005)を読みたい場合は、`/etc/default/readsb` の `--net-bind-address 127.0.0.1` を消して `sudo systemctl restart readsb` を実行します。
- **状態ページ(`:8754`)**: 認証がなく、共有キーの表示、設定変更、電源操作ができます。fr24feed の仕様なので、信頼できる LAN の中だけで使ってください。

- **メモリ**: Zero 2 W は 512MB です。フィード自体は軽いですが、デスクトップでブラウザを開くと重くなります。地図は Mac など別の端末のブラウザから見るほうが快適です。
- **MLAT**: FR24 の MLAT は無効にしています(readsb 経由の構成では使えないため)。
- **apt の署名ポリシー**: FR24 のリポジトリ署名鍵が SHA1 を使っているため、`/etc/crypto-policies/back-ends/apt-sequoia.config` で SHA1 の許容期限を 2030 年まで延ばしています。FR24 が鍵を更新したらこのファイルは削除して構いません。
- **電源**: ドングルは電力を食うので、2.5A クラスの電源を使ってください。不安定なら電源付き USB ハブを挟みます。
