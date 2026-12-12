# ピコ MarkⅠ：Macにつないで話す卓上ロボの最小構成
手をかざすと聞き取りを始め、手を離すと返事を作ります。画面のピコが目線と口の動きで反応します。初回配布用のソースです。配布版では作者固有の呼び名とUSBデバイス名を固定せず、音源・モデル・バイナリも同梱していません。

noteでは、コードを読まなくてもピコの表情や動きがどう変わっていったかを楽しめます。同じものを作ってみたい方は、このリポジトリのコード・配線・セットアップ手順を参考にしてください。

## 動かすための部品と機材
- Seeed Studio XIAO ESP32S3 通常版（113991114）と、Grove Shield for XIAO
- SSD1306 I²C OLED（128×64）、Grove超音波距離センサー（SIG 1本方式。使用した現物の販売型番は未確認）
- XIAOとMacをつなぐデータ通信対応USBケーブル
- Apple Silicon搭載のMac。録音と音声の再生にはMacの内蔵マイク・スピーカーを使います。

### 組み立てに使った道具・消耗品（部品とは別）
試作時は、接続部の加工にはんだごて、はんだ、フラックスを使いました。これらはロボの動作に必要な部品ではありません。はんだ付け済みの部品を使い、コネクターだけで接続できる場合は不要です。

### 今回の構成に含めない部品
ピコ本体にマイク、アンプ、スピーカーを載せる案は次の試作向けです。この配布版では3点とも使用せず、購入も不要です。

### 配線
| 接続先 | XIAO／シールド側 |
|---|---|
| OLED SDA / SCL | D4 / D5（Grove I²Cの口） |
| 距離センサー SIG | D2（シールドの3 / 2と印字された口。SIGがD2になる配線） |
| GND / VCC | シールドのGND / VCC。部品ごとの電源・ロジック仕様を確認 |
| Mac | XIAOのUSB-C |

OLEDとセンサーは実際の部品仕様に従い、電源を外してから結線してください。使用したXIAO通常版に内蔵マイクはありません。[XIAO公式ピン配置](https://wiki.seeedstudio.com/ja/xiao_esp32s3_getting_started/)。

## ESP32側：Arduino C++ と U8g2
Arduino CLI に Espressif ESP32 ボードマネージャー索引 `https://espressif.github.io/arduino-esp32/package_esp32_index.json` を追加し、`esp32:esp32@3.3.8` と `U8g2@2.36.19` をインストールします。

```sh
arduino-cli compile --fqbn 'esp32:esp32:XIAO_ESP32S3:USBMode=hwcdc,CDCOnBoot=default' firmware/xiao_face_distance
arduino-cli board list
# 表示されたピコのポートに置き換える。対象の基板を確認してから書き込む。
arduino-cli upload --fqbn 'esp32:esp32:XIAO_ESP32S3:USBMode=hwcdc,CDCOnBoot=default' -p /dev/cu.usbmodemXXXX firmware/xiao_face_distance
```

## Mac側：Swift
1. Xcode Command Line Tools と Ollama を入れます。Ollamaで `ollama pull qwen3.5:4b` を実行してモデルを用意します。会話時はアプリがローカルの別ポート 11439 で Ollama を起動します。必要なら `PICO_OLLAMA_BIN` で実行ファイルを指定できます。
2. [VOICEVOX CORE v0.17.1](https://github.com/VOICEVOX/voicevox_core/releases/tag/0.17.1) の Apple Silicon 対応版を公式手順で別途取得します。下記のランタイムを用意します。キャラクター音声の利用条件は[あいえるたん公式](https://voicevox.hiroshiba.jp/product/aierutan/)を確認してください。
3. `./scripts/build-mac.sh` でビルドし、`dist/ピコとお話し.app` を起動。複数のUSB機器がある場合は `PICO_USB_PORT` を指定して、アプリ内の Reconnect USB で確認します。
4. マイクと音声認識を許可し、「USB接続時に手かざしで聞く」をオンにします。手をかざして一言話し、手を離します。

### 音声ランタイムの配置
既定は `~/Library/Application Support/Pico/Voice`（`PICO_VOICE_RUNTIME` で変更可能）。
- `venv/bin/python`：公式の macOS arm64 向け `voicevox_core` 0.17.1 を導入した仮想環境
- `voicevox-official/onnxruntime/lib/libvoicevox_onnxruntime.1.17.3.dylib`：公式ONNX Runtime
- `voicevox_core/` 以下：公式の Open JTalk 辞書（`sys.dic` を含む）
- `models/14.vvm`：公式音声モデル。スタイル ID 68 を使用

音声クレジット：VOICEVOX:あいえるたん。音声・モデル・ライブラリは本リポジトリには含めません。各配布元の条件に従って取得してください。

## 試験

配布ソースからのESP32ビルドとMacアプリのビルドをApple SiliconのMacで確認しました。基板への書き込み・撮り直しはこの公開用の整形後には実施していません。

```sh
dist/ピコとお話し.app/Contents/MacOS/DeskRobot --gesture-self-test
dist/ピコとお話し.app/Contents/MacOS/DeskRobot --voice-self-test
```

## できること・できないこと
- 既定では自動でマイクを開かず、利用者がUSB手かざしをオンにする必要があります。
- 反応も会話もない状態で眠るまで、通常は3分、デモモードでは20秒です。
- センサーは距離しか測らず、右上の目線は演出です。本体単独で会話する版ではありません。
- 日常機能の再現対象はUSB接続。Bluetooth／同一Wi-Fiの入力は試作で、再現手順の対象外です。
- コードに個人用の設定を同梱せず、書き込み済みバイナリ・署名済み配布アプリも提供していません。
