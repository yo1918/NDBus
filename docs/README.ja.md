# NDBus

[English](../README.md) | [한국어](README.ko.md) | **日本語** | [简体中文](README.zh-Hans.md)

**Thunderboltブリッジ (`bridge0`)** で直接接続した2台のMac間で、超低遅延・ビット完全パススルーのHi-Fi音声を共有するオープンソースmacOSアプリです。

外部ライブラリへの依存ゼロ（純正Apple SDK + C11のみ）、非圧縮 **32-bit Float Linear PCM**、最大192 kHzのサンプルレート自動同期、**CRC32ビット完全性検証**、C11仮想マイクドライバ、**10言語のUI**を備えています。

<p align="center">
  <img src="screenshots/preview-en.png" alt="NDBus メニューバー UI" width="460" />
</p>

---

## 主な機能

- **リモートMacの音声をメインMacで再生（リモートMac → メインMac）**
  - macOS CoreAudio Process Tap（macOS 14.2以降）でシステム音声を取得し、非圧縮32-bit Float PCMで送信します。
  - 音量 **100%** のときは乗算をバイパスする**ビット完全パススルー**で再生します。
  - **44.1 / 48 / 88.2 / 96 / 192 kHz** に対応し、メインMacのDACのサンプルレートに自動で合わせます。
- **Hi-Fi ビット完全性証明・シグナルパス可視化**
  - **メニューバーのリアルタイムサンプルレート表示**: アクティブなサンプルレート（例: `96 kHz`）をメニューバーに直接表示します（**詳細設定 → メニューバーにサンプルレートを表示**で切り替え可能）。
  - **シグナルパス（`Signal Path`）計測カード**: オブシディアン・ガラス調の計測カードにステータスバッジ（**`Bit-Exact`** / **`Hi-Res`**）を表示し、展開すると4段階のファイバータイムライン（`リモートキャプチャ → Thunderbolt リンク → 信号処理 → メイン出力 DAC`）を確認できます。
  - **非リアルタイム CRC32 ビット完全性検証**: リアルタイム音声スレッド外で周期的にPCMフレームのIEEE 802.3 CRC32チェックサムを計算し、UDP v1音声プロトコルとの互換性を保ったままTCP制御チャネル経由で送受信の一致を検証します。
  - **リキッドクリスタル・ガラス L/R ピークメーター**: ピークホールドフィラメントとdBFS数値読み取りを備えた `-48 〜 0 dBFS` ステレオメーターを搭載しています。
  - **フローティング DAC ミニ HUD**: キーボードフォーカスを奪わずフルスクリーン操作も妨げない非アクティブ型ダークガラスHUD（`オフ` / `自動トースト` / `常時表示`）を備えています。
  - **統一されたオブシディアン・ベルベットブラック・ガラスUI**: 新しい `NDBus` アイコンと調和するダークガラスデザインを採用しています。
- **双方向マイク共有（メインMacのマイク → リモートMacの仮想マイク）**
  - メインMacのマイクを共有モードでキャプチャし、リモートMacの仮想マイク（`NDBus Mic` または自動フォールバック先の `BlackHole 2ch`）へ送信します。
  - CoreAudio AUHAL（`kAudioUnitSubType_HALOutput`）により、DSP処理を一切介さない純粋・無加工の **32-bit Float Linear PCM** で伝送します。
- **設定不要のThunderboltブリッジ自動検出**
  - 2台のMacをThunderboltケーブルでつなぐだけで、macOS標準のリンクローカルアドレス（`169.254.x.x`）やカスタムIPを自動検出し、スリープ復帰後も自動で再接続します。
  - 両方が同じ役割で起動した場合は競合を検知し、ワンクリックで切り替えられます。
- **10言語対応**
  - 英語、韓国語、日本語、中国語（簡体字・繁体字）、スペイン語、ドイツ語、フランス語、ポルトガル語（ブラジル）、ロシア語に対応し、**詳細設定 → 言語**からいつでも切り替えられます。

<p align="center">
  <img src="screenshots/signal-path-en.png" alt="NDBus 4段階シグナルパスとCRC32検証" width="430" />
</p>
<p align="center">
  <img src="screenshots/hud-en.png" alt="NDBus フローティング DAC ミニ HUD" width="380" />
</p>

---

## クイックスタート

1. 2台のMac（macOS 14.2以降）を **Thunderbolt 3 / 4 / 5 ケーブル**で直結します（IP設定は不要です）。
2. **`NDBus-*.dmg`**（`NDBus.app → Applications` の2アイコン・ドラッグインストーラ）を開き、**`NDBus.app`** を **`Applications`** フォルダへドラッグしてコピーします。
3. 両方のMacでアプリを起動すると、**10言語対応のセットアップガイド**が自動で開きます。役割選択、ブリッジ検出、権限設定、仮想マイクドライバ（アプリ内蔵）のワンクリックインストールをターミナルなしで完了できます。
4. メインMacのメニューバーからスイッチを **ON** にします（`BlackHole 2ch` が既にインストールされている場合はフォールバックとして自動検出されます）。

> **CLIスクリプト・単体ドライバ（`.zip`）:** `.dmg` はシンプルな2アイコン・ドラッグインストーラです（`NDBusMic.driver` はアプリ内部にも同梱されており、セットアップガイドからワンクリックでインストールできます）。CLIスクリプト（`Install.command`、`Uninstall.command`、`install-driver.sh`）および単体の `NDBusMic.driver` は **`NDBus-*.zip`** パッケージに含まれています。アンインストールには `.zip` 内の `Uninstall.command`（またはソース内の `Scripts/Uninstall.command`）を実行してください。

---

## サポート・ライセンス

[MIT License](../LICENSE) のもとで無料公開されています（サブスクリプションやテレメトリはありません）。開発の継続は任意の寄付・スポンサーで支えられています。

- **GitHub Sponsors**: *(公開前に `.github/FUNDING.yml` とリンクを更新してください)*
- **Buy Me a Coffee / Ko-fi**: *(任意 — 公開前にリンクを追加してください)*

*注記: BlackHole は Existential Audio Inc. の商標です。NDBus は BlackHole を同梱・リンク・再配布しておらず、ユーザーが別途インストールした `BlackHole 2ch`（[existential.audio/blackhole](https://existential.audio/blackhole/)）がある場合のみ自動検出します。*
