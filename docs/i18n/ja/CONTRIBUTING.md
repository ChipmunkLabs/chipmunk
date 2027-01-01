# Chipmunkへのコントリビュート

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="../es/CONTRIBUTING.md">Español</a> · <a href="../fr/CONTRIBUTING.md">Français</a> · <a href="../de/CONTRIBUTING.md">Deutsch</a> · <a href="../hi/CONTRIBUTING.md">हिन्दी</a> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <a href="../bn/CONTRIBUTING.md">বাংলা</a> · <a href="../pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="../id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="../ur/CONTRIBUTING.md">اردو</a> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <strong>日本語</strong> · <a href="../pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">すべての言語</a></p>

Chipmunkに関心をお寄せいただき、ありがとうございます！ChipmunkはmacOS向けのローカルファーストAIワークスペースです。iPhone向けコンパニオンアプリも開発中です。このガイドでは、ローカルでのビルド環境構築、プロジェクトのチェック、アイデアを変更として実装しプルリクエストをマージするまでの流れを紹介します。

Chipmunkは個人開発で、macOSアプリは信頼できるプロジェクト評価のための公開プレビューとして提供されており、認定済みプロダクションリリースではありません。コードベースは積極的に開発中です。大規模な書き換えより、小さく、十分に検証された変更を歓迎します。

## 貢献の方法

- [バグレポートテンプレート](../../../.github/ISSUE_TEMPLATE/bug_report.md)を使って**再現可能な問題を報告**。
- 動機、期待される挙動、検証方法を記したissueで**機能や改善を提案**。
- `docs/`、[ユーザーガイド](../../../docs/User-guide.md)、[README](README.md)の**ドキュメント改善**。
- ネイティブアプリ、共有コア、iPhone向けコンパニオンアプリ、保存済みNode/webプロトタイプでの**コードの修正や実装**。

大きな作業を始める前に、既存issueを確認して重複を避け、[現在のスコープと残る検証](../../../docs/Mac-roadmap-status.md)と[進捗と検証記録](../../../V1_PROGRESS.md)を見て、開発方針が変更された領域ではなく、現在のロードマップに沿った変更を行ってください。

## 前提条件

macOSアプリの検証済み開発セットアップは次のとおりです。

- **Xcode本体を選択したApple silicon Mac**(Swiftツールチェーン、シミュレーター、`xcodebuild` はXcodeから提供され、Command Line Toolsだけでは不十分)。
- **macOS 13.0** がアプリの最小デプロイターゲット。個々の機能にはより高いOS、ハードウェア、接続要件があります — 例:Apple IntelligenceにはmacOS 26以降の対応Macが必要。
- 元のNode/webプロトタイプの実行やテストには **Node.js 20以降**。
- 隔離Pythonランタイムの取得やビルド入力マニフェストスクリプトなど、オプションのツール用には **Python 3** が必要です。

WindowsとLinuxのアプリビルドは現在の検証済みセットアップには含まれません。共有コア([アーキテクチャの概要](#アーキテクチャの概要)を参照)は、将来の共有C++またはRustコアがUIに触れることなく現在のSwiftコアと併用、またはそれを置き換えられるよう構成されています。

## ローカルセットアップ

組織リポジトリをクローンし、リポジトリのルートからビルドします。

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

次にアプリを実行します。

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

対応環境の新規プロファイルでは、利用可能な場合にAppleの無料オンデバイスモデルが自動選択されます。サーバー、APIキー、アカウントは不要で、クラウドに自動で切り替わることもありません。実際のライブラリの代わりに一時ライブラリで始めるには(既存のChipmunkプロセスは先に終了してください)。

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

一時モードはアプリデータを分離するもので、OSサンドボックスではありません。

## ビルド、実行、テストコマンド

以下のコマンドはすべてリポジトリのルートから実行します。

### ネイティブmacOSアプリ

```bash
# Swiftパッケージをコンパイルし、ユニットテストを実行。デザイン比較
# フィクスチャのスキップは、ユーザーガイドとリリースガイドの文書化
# 済みコマンドと一致します。
swift build
swift test --skip ZZDesignCompareTests

# リリース作業前に使うローカル検証手順。
# --help を追加すると、オプトインのネイティブレイアウトと
# ツールチェーン用テストフィクスチャが使えます。
bash Tools/qualify-local.sh

# ad-hoc署名で.appバンドルをビルドして開く。
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests` の一部のストリーミングテストは実行タイミングの影響を受けやすく、このガイドの検証中には、デフォルトの並列テスト実行時に "time out waiting" 失敗を報告しましたが、同じスイートは `swift test --no-parallel --filter ChatViewModelOrchestrationTests` で全58ケースに合格しました。同じテストスイートで複数のタイムアウトが発生した場合、回帰不具合と判断する前に直列で再実行してください。

最適化されたリリース候補には追加のオプションステップが伴います。固定バージョンのPythonランタイムの取得(`python3 Tools/IsolatedRunner/prepare-runtime.py --fetch`)、`make-app.sh release --candidate` によるビルド、`Tools/verify-candidate.sh` チェックです。これらはプラットフォームとツールチェーンに依存します。完全な手順は[READMEクイックスタート](README.md#クイックスタート)と[Macリリースガイド](../../../docs/Mac-release.md)に文書化されています。

### iPhone向けコンパニオンアプリ(オプション)

コンパニオンアプリは別のXcodeプロジェクトです。未署名でコンパイルし、シミュレーターテストを実行します。

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# 必要なら、インストール済みシミュレーターのデバイス名とOSに
# 置き換えてください。
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

詳細は[Phone/README.md](../../../Phone/README.md)を参照してください。実機へのインストール、署名、実デバイスペアリングは、それぞれユーザーの承認が必要な別の手順です。

### Node/webプロトタイプ(オプション)

元のプロトタイプは `Legacy/prototype/` にアーカイブされており、テストも継続されています。

```bash
cd Legacy/prototype
npm start   # loopbackホストを実行 (node src/host.js)
npm test    # node --test tests/ を実行
```

プロトタイプのテストノートは[ユーザーガイド](../../../docs/User-guide.md#original-nodeweb-prototype)にあります。

### 継続的インテグレーション

このリポジトリに有料CIはありません。検証はローカルで実行され、有料のGitHubホストランナーを利用するワークフローは回避されます。関連するチェックを自分のマシンで実行し、どれが合格したか報告してください。

## アーキテクチャの概要

- **`Sources/ChipmunkCore/`** — プラットフォーム非依存ロジック：モデル、ローカルモデルカタログ、セッションストア、推論コントラクト。現在はSwiftUIライブラリターゲットです。将来の共有コア（C++またはRust。現在は未決定）をUIを変更せずに併用したり、既存のコアと置き換えたりできるよう設計されています。
- **`Sources/ChipmunkApp/`** — SwiftUI macOSインターフェースのみとアプリリソース。
- **`tests/ChipmunkCoreTests/`** と **`tests/ChipmunkAppTests/`** — 実際の `ChatViewModel`、`SessionStoring`、`OMLXClient` によるコアロジックとビューモデルの連携処理のユニットテスト。
- **`Phone/`** — 独自のコントラクトと `Phone/Tests/` 配下のビジュアルフィクスチャテストを備えたiPhone向けコンパニオンアプリXcodeプロジェクト。
- **`Legacy/prototype/`**（`src/`、`public/`、`tests/*.test.js`、`package.json`） — 元のStage-0 Node/webプロトタイプ。意図的にアーカイブされています。ファイルと挙動は移行の参考になります。計画を相談せずに削除・置換しないでください。
- **`Tools/`** — ビルド、署名、動作確認、検証スクリプト(shellとPython)。`make-app.sh`、`qualify-local.sh`、`verify-candidate.sh` を含む。
- **`docs/`** — ガイドと記録:[ユーザーガイド](../../../docs/User-guide.md)、[リリースとロールバック](../../../docs/Mac-release.md)、[ロードマップ状況](../../../docs/Mac-roadmap-status.md)、[隔離Python](../../../docs/Isolated-Python.md)、ほか。
- **`.github/ISSUE_TEMPLATE/`** — [バグレポートテンプレート](../../../.github/ISSUE_TEMPLATE/bug_report.md)。

パッケージはSwift Package Managerでビルドされます(手作業で構築した`.xcodeproj`ではありません)。これにより `swift build` と `swift test` でヘッドレスにビルドできます。

## コーディング規約

- **小さくレビュー可能な変更。** プルリクエストごとに意味のある変更を1つに絞り、明確な入力と受け入れ基準を添えてください。大きな1コミットではなく、機能ブランチで小刻みにコミットしましょう。
- **プラットフォームUIと共有ロジックを分離。** SwiftUIに依存しない新しいロジックは `ChipmunkCore` に。`ChipmunkApp` はインターフェースに集中させます。
- **周囲のスタイルに合わせる。** Swiftファイルはその領域の既存の命名と構成を使い、NodeプロトタイプはプレーンなECMAScriptモジュールスタイルを維持します。コミットメッセージは短く命令形の要約にします(例：「Fix workspace navigation」「Add the Chip local chat prototype」)。
- **挙動変更に合わせてテストを追加・更新。** コアとビューモデルのテストは `tests/` 配下。コンパニオンのテストは `Phone/Tests/` 配下にあります。可能な場合は通常のユーザーワークフローでテストしてください。
- **データをリポジトリに入れない。** セッショントランスクリプト、個人チャットデータ、シークレット、モデルファイル、ライブラリバックアップをコミットしない。ランタイムの `/data/` ディレクトリ、`.build/`、`node_modules/` はGitの除外対象に設定済みです。
- **報告のための証拠から機密情報を除去。** issueとコメントでは名前、パス、メールアドレス、アカウント情報、認証情報、ペアリングコード、プライベートリポジトリの詳細を除去。可能な限り架空のテキストと一時プロジェクトを使用してください。
- **正直に報告。** テスト、ビルド、検証を実際に実行して成功した場合に限り、合格したと報告してください。実施したチェックと未検証の項目を明示してください。

## ブランチとプルリクエストのワークフロー

すべての変更はプルリクエストを通して `main` に反映されます。リポジトリの **Protect Main** ルールセットが、デフォルトブランチのすべての変更に対してPRを必須にし、デフォルトブランチの削除と強制プッシュ（force push）をブロックしています。

1. **issueを作成するか、既存のissueを探す。** バグ報告は[バグレポートテンプレート](../../../.github/ISSUE_TEMPLATE/bug_report.md)を使用。機能提案は、動機、期待される挙動、検証を記したプレーンなissueでも構いません。
2. **明確な名前のブランチを作成。** `main` から `local-chat`、`session-menu`、`fix-streaming` のように。`main` で直接作業しません。
3. **小さく意味のあるコミット。** 各staged diffを確認し、関連チェックをローカルで実行(`swift test`、`npm test`、触れたツールスクリプト)。
4. **プルリクエストを開く。** `main` をベースに、変更内容、実行した検証、残る制約を説明してください。PRが完全に解決する場合は `Fixes #123` のようなクロージングキーワードでissueを参照。issueを閉じるのは、その参照がデフォルトブランチに着いたときだけです。
5. **レビュー。** オーナーがPRをレビューし `main` へマージします。承認済みブランチへの初回以降の通常のpushは日常的な作業ですが、force pushには明示的な承認が必要です。レビューへの対応は関連スレッドで続けてください。

## セキュリティとプライバシーの報告

Chipmunkは個人データをローカルに保存します。認証情報、トランスクリプト、ペアリングコードは公開issue、コミット、テストフィクスチャに置かないでください。考えられるセキュリティやプライバシーの問題は、[バグレポートテンプレート](../../../.github/ISSUE_TEMPLATE/bug_report.md)が提案するように、機密の詳細を含む公開issueを作成するのではなく、オーナーへプライベートに連絡してください。

## AI貢献

AIツールは開発を支援できます。AIアシスタントを使用して貢献する場合は、次の点を確認してください。

- **アシスタントの主張はすべて検証。** ビルド、テスト、ユーザーワークフローを実行し、実際の結果をPR記述に報告。
- **変更をレビュー可能に保つ。** 大きな1回の生成ではなく、明確な入力と受け入れ基準を備えた小さな変更単位で作業を依頼しましょう。
- **クレジット。** AI貢献はメンテイナーが明示的に求めた場合にのみ共同著者のクレジットで記載します。コントリビューターは既定で共同著者のクレジットを追加しないこと。詳細はREADMEの[開発クレジット](README.md#開発クレジット)セクションを参照してください。

## ライセンス

貢献することで、あなたの貢献がプロジェクトと同じ[MITライセンス](../../../LICENSE)でライセンスされることに同意したものとします。

## 次のステップ

- [README](README.md) — 機能、クイックスタート、モデルの選択肢、プライバシー。
- [ユーザーガイド](../../../docs/User-guide.md) — 元のプロトタイプを含む毎日の使い方。
- [Macロードマップ状況](../../../docs/Mac-roadmap-status.md) — 現在のスコープと残る検証。
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — 開発と検証のログ。
- [リリースノート](../../../docs/Release-notes-1.0.0.md) — 1.0.0プレビューのスコープ。

<sub>英語版ソースのコミット <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> から翻訳。英語版のドキュメントが原本です。</sub>
