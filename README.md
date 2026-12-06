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

```sh
fr24feed-status                 # FR24 との接続状況
systemctl status readsb         # デコーダー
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

### 受信地点(緯度経度)

**readsb 側(ローカル地図)** — 何度でも変えられます。

```sh
sudo readsb-set-location 35.6812 139.7671     # 緯度 経度
```

**FR24 側** — サインアップ時の値が FR24 のサーバーに登録されています。Pi の中の設定ファイルを変えても変わりません。

- 少しの修正: FR24 のサイトにログインし「My data sharing」で自分の受信機の位置を編集します。編集できない場合は FR24 サポート(support@fr24.com)にレーダーコードと新しい座標を伝えて変更してもらいます。
- 引っ越しなどで別の場所に置く: 同じメールアドレスでサインアップをやり直します。

  ```sh
  sudo fr24-signup        # Step 1.2 で今の共有キーを入力すると既存の登録を引き継ぎます
  ```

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

### フィードを止める・再開する

```sh
sudo systemctl disable --now fr24feed     # 止める
sudo systemctl enable --now fr24feed      # 再開
```

## 6. 更新

```sh
sudo apt update && sudo apt full-upgrade      # OS と fr24feed
```

readsb と tar1090 は apt ではなくソースから入れているので、更新したいときは配布元のスクリプトを Pi 上で実行します(Zero 2 W ではビルドに 10 分以上かかります)。設定(`/etc/default/readsb`)は保持されます。

```sh
sudo bash -c "$(wget -O - https://github.com/wiedehopf/adsb-scripts/raw/master/readsb-install.sh)"
```

## 補足

- **メモリ**: Zero 2 W は 512MB です。フィード自体は軽いですが、デスクトップでブラウザを開くと重くなります。地図は Mac など別の端末のブラウザから見るほうが快適です。
- **MLAT**: FR24 の MLAT は無効にしています(readsb 経由の構成では使えないため)。
- **apt の署名ポリシー**: FR24 のリポジトリ署名鍵が SHA1 を使っているため、`/etc/crypto-policies/back-ends/apt-sequoia.config` で SHA1 の許容期限を 2030 年まで延ばしています。FR24 が鍵を更新したらこのファイルは削除して構いません。
- **電源**: ドングルは電力を食うので、2.5A クラスの電源を使ってください。不安定なら電源付き USB ハブを挟みます。
