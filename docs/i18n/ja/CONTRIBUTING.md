<p align="center"><a href="README.md">README</a> · <a href="../../../README.md">English</a> · <a href="../README.md">索引</a></p>

# Chipmunkへのコントリビュート

Chipmunkへの関心ありがとうございます — macOS向けのローカルファーストAIワークスペースで、iPhoneコンパニオンも開発中です。このガイドは、ローカルビルドのセットアップ、プロジェクトのチェックの実行、変更をアイデアからマージ済みプルリクエストまで進める方法を説明します。

Chipmunkは個人開発で、macOSアプリは信頼できるプロジェクト評価のための公開プレビューとして提供されており、認定済みプロダクションリリースではありません。新しいコントリビューターは、活発に進化するコードベースを想定し、大きな書き換えより小さく十分に検証された変更を歓迎します。

## 貢献の方法

- [バグレポートテンプレート](../../../.github/ISSUE_TEMPLATE/bug_report.md)を使って**再現可能な問題を報告**。
- 動機、期待される挙動、検証方法を記したissueで**機能や改善を提案**。
- `docs/`、[ユーザーガイド](../../../docs/User-guide.md)、[README](../../../README.md)の**ドキュメント改善**。
- ネイティブアプリ、共有コア、iPhoneコンパニオン、保存済みNode/webプロトタイプでの**コードの修正や実装**。

大きな作業を始める前に、既存issueを確認して重複を避け、[現在のスコープと残る検証](../../../docs/Mac-roadmap-status.md)と[進捗と検証記録](../../../V1_PROGRESS.md)を見て、変更が移動済みの領域ではなく現在のロードマップに向けられるようにしてください。

## 前提条件

macOSアプリの検証済み開発セットアップは次のとおりです。

- **完全なXcodeを選択したApple silicon Mac**(Swiftツールチェーン、シミュレーター、`xcodebuild` はXcodeから提供され、Command Line Toolsだけでは不十分)。
- **macOS 13.0** がアプリの最小デプロイターゲット。個々の機能にはより高いOS、ハードウェア、接続要件があります — 例:Apple IntelligenceにはmacOS 26以降の対応Macが必要。
- 元のNode/webプロトタイプの実行やテストには **Node.js 20以降**。
- 隔離Pythonランタイムの取得やビルド入力マニフェストスクリプトなど、オプションのツール用には **Python 3** のみ。

WindowsとLinuxのアプリビルドは現在の検証済みセットアップには含まれません。共有コア([アーキテクチャの概要](#アーキテクチャの概要)を参照)は、将来の共有C++またはRustコアがUIに触れることなく現在のSwiftコアの隣に置かれたり置換されたりするよう組織されています。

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

対応する新しいプロファイルでは、利用できればAppleの無料オンデバイスモデルが自動的に選ばれ、サーバー、APIキー、アカウント、クラウドへのフォールバックは不要です。実際のライブラリの代わりに使い捨てライブラリで始めるには(既存のChipmunkプロセスは先に終了してください)。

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

# リリース作業前に使うローカル適合性検証パス。
# --help を追加すると、オプトインのネイティブレイアウトと
# ツールチェーンフィクスチャが使えます。
bash Tools/qualify-local.sh

# ad-hoc署名で.appバンドルをビルドして開く。
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests` のいくつかのストリーミングケースはタイミングに敏感で、このガイドの検証実行では既定の並行テスト実行下で "time out waiting" 失敗を報告しましたが、同じスイートは `swift test --no-parallel --filter ChatViewModelOrchestrationTests` で全58ケースに合格しました。そのスイートでタイムアウト失敗の塊を見たら、リグレッションと判断する前に逐次で再実行してください。

最適化されたリリース候補には追加のオプションステップが伴います。固定バージョンのPythonランタイムの取得(`python3 Tools/IsolatedRunner/prepare-runtime.py --fetch`)、`make-app.sh release --candidate` によるビルド、`Tools/verify-candidate.sh` チェックです。これらはプラットフォームとツールチェーンに依存します。完全な手順は[READMEクイックスタート](../../../README.md#quick-start)と[Macリリースガイド](../../../docs/Mac-release.md)に文書化されています。

### iPhoneコンパニオン(オプション)

コンパニオンは別のXcodeプロジェクトです。未署名でコンパイルし、シミュレーターテストを実行します。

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

詳細は[Phone/README.md](../../../Phone/README.md)を参照してください。実機へのインストール、署名、実デバイスペアリングは、オーナー承認別のステップのままです。

### Node/webプロトタイプ(オプション)

元のプロトタイプは保存されており、テストも継続されています。

```bash
npm start   # loopbackホストを実行 (node src/host.js)
npm test    # node --test tests/ を実行
```

プロトタイプのテストノートは[ユーザーガイド](../../../docs/User-guide.md#original-nodeweb-prototype)にあります。

### 継続的インテグレーション

このリポジトリに有料CIはありません。検証はローカルで実行され、有料のGitHubホストrunnerの費用が発生するワークフローは回避されます。関連するチェックを自分のマシンで実行し、どれが合格したか報告してください。

## アーキテクチャの概要

- **`Sources/ChipmunkCore/`** — プラットフォーム非依存ロジック:モデル、ローカルモデルカタログ、セッションストア、推論コントラクト。現在はSwiftUIライブラリターゲット。共有コア(C++またはRust、まだ未決の判断)がUIに触れることなく隣に置かれたり置換されたりするよう設計されています。
- **`Sources/ChipmunkApp/`** — SwiftUI macOSインターフェースのみとアプリリソース。
- **`tests/ChipmunkCoreTests/`** と **`tests/ChipmunkAppTests/`** — 実際の `ChatViewModel`、`SessionStoring`、`OMLXClient` によるコアロジックとビューモデルオーケストレーションのユニットテスト。
- **`Phone/`** — 独自コントラクトと `Phone/Tests/` 配下のビジュアルフィクスチャテストを備えたiPhoneコンパニオンXcodeプロジェクト。
- **`src/`、`public/`、`tests/*.test.js`** — 元のStage-0 Node/webプロトタイプ。意図的に保存されています。ファイルと挙動は移行の参考になります。計画を相談せずに削除・置換しないでください。
- **`Tools/`** — ビルド、署名、適合性検証、検証スクリプト(shellとPython)。`make-app.sh`、`qualify-local.sh`、`verify-candidate.sh` を含む。
- **`docs/`** — ガイドと記録:[ユーザーガイド](../../../docs/User-guide.md)、[リリースとロールバック](../../../docs/Mac-release.md)、[ロードマップ状況](../../../docs/Mac-roadmap-status.md)、[隔離Python](../../../docs/Isolated-Python.md)、ほか。
- **`.github/ISSUE_TEMPLATE/`** — [バグレポートテンプレート](../../../.github/ISSUE_TEMPLATE/bug_report.md)。

パッケージはSwift Package Managerでビルドされます(手作業の`.xcodeproj`ではありません)。これにより `swift build` と `swift test` でヘッドレスにビルドできます。

## コーディング規約

- **小さくレビュー可能な変更。** プルリクエストごとに意味のある変更を1つ、明確な入力と受け入れ基準を添えて。大きな1コミットにするのではなく、feature branchで小刻みにコミットしましょう。
- **プラットフォームUIと共有ロジックを分離。** SwiftUIに依存しない新しいロジックは `ChipmunkCore` に。`ChipmunkApp` はインターフェースに集中させます。
- **周囲のスタイルに合わせる。** Swiftファイルはその領域の既存の命名と構成使い、NodeプロトタイプはプレーンなECMAScriptモジュールスタイルを維持します。コミットメッセージは短く命令形の要約にします(例:"Fix workspace navigation"、"Add the Chip local chat prototype")。
- **挙動変更に合わせてテストを追加・更新。** コアとビューモデルのテストは `tests/` 配下。コンパニオンのテストは `Phone/Tests/` 配下にあります。可能な場合は通常のユーザーワークフローでテストしてください。
- **データをリポジトリに入れない。** セッショントランスクリプト、個人チャットデータ、シークレット、モデルファイル、ライブラリバックアップをコミットしない。ランタイムの `/data/` ディレクトリ、`.build/`、`node_modules/` はGit ignore済みです。
- **エビデンスをサニタイズ。** issueとコメントでは名前、パス、メールアドレス、アカウント情報、認証情報、ペアリングコード、プライベートリポジトリの詳細を除去。可能な限り架空のテキストと使い捨てプロジェクトを使用してください。
- **正直に報告。** 実行して合格したものだけがテスト、ビルド、検証の合格を主張できる状態にしましょう。実際に実行したチェックと、未検証のまま残るものを名指ししてください。

## ブランチとプルリクエストのワークフロー

すべての変更はプルリクエスト経由で `main` に届きます。リポジトリの **Protect Main** ルールセットが、デフォルトブランチのすべての変更に対してPRを必須にし、そこでのブランチ削除とforce pushをブロックしています。

1. **issueを開くか探す。** バグ報告は[バグレポートテンプレート](../../../.github/ISSUE_TEMPLATE/bug_report.md)を使用。機能提案は、動機、期待される挙動、検証を記したプレーンなissueでも構いません。
2. **明確な名前のブランチを作成。** `main` から `local-chat`、`session-menu`、`fix-streaming` のように。`main` で直接作業しません。
3. **小さく意味のあるコミット。** 各staged diffを確認し、関連チェックをローカルで実行(`swift test`、`npm test`、触れたツールスクリプト)。
4. **プルリクエストを開く。** `main` に対し、変更、実行した検証、残る制限を記述。PRが完全に解決する場合は `Fixes #123` のようなクロージングキーワードでissueを参照。issueを閉じるのは、その参照がデフォルトブランチに着いたときだけです。
5. **レビュー。** オーナーがPRをレビューし `main` へマージします。初回以降の承認済みブランチへのpushは通常作業。force pushには明示的な承認が必要。関連スレッドでレビューフィードバックへの対応を続けましょう。

## セキュリティとプライバシーの報告

Chipmunkは個人データをローカルに保ちます。認証情報、トランスクリプト、ペアリングコードは公開issue、コミット、テストフィクスチャに置かないでください。考えられるセキュリティやプライバシーの問題は、[バグレポートテンプレート](../../../.github/ISSUE_TEMPLATE/bug_report.md)が提案するように、詳細を載せた全面公開issueを開くのではなく、オーナーへプライベートに連絡してください。

## AI貢献

AIツールは開発を助けきます。AIアシスタントと貢献するときは:

- **アシスタントの主張はすべて検証。** ビルド、テスト、ユーザーワークフローを実行し、実際の結果をPR記述に報告。
- **変更をレビュー可能に保つ。** 大きな1回の生成ではなく、明確な入力と受け入れ基準を備えた小さい断片を求めましょう。
- **クレジット。** AI貢献はメンテイナーが明示的に求めた場合にのみ共著者クレジットで認められます。コントリビューターは既定で共著者クレジットを追加しないこと。完全な記述はREADMEの[開発クレジット](../../../README.md#development-attribution)セクションを参照してください。

## ライセンス

貢献することで、あなたの貢献がプロジェクトと同じ[MITライセンス](../../../LICENSE)でライセンスされることに同意したものとします。

## 次に進む場所

- [README](../../../README.md) — 機能、クイックスタート、モデルの選択肢、プライバシー。
- [ユーザーガイド](../../../docs/User-guide.md) — 元のプロトタイプを含む毎日の使い方。
- [Macロードマップ状況](../../../docs/Mac-roadmap-status.md) — 現在のスコープと残る検証。
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — 開発と検証のログ。
- [リリースノート](../../../docs/Release-notes-1.0.0.md) — 1.0.0プレビューのスコープ。

<sub>英語版ソースのコミット <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> から翻訳。英語版のドキュメントが原本です。</sub>