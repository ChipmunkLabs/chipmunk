# Chipmunk 기여 가이드

<p align="center"><a href="README.ko.md">README</a> · <a href="CONTRIBUTING.md">English</a> · <strong>한국어</strong> · <a href="CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="docs/i18n/zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="docs/i18n/es/CONTRIBUTING.md">Español</a> · <a href="docs/i18n/fr/CONTRIBUTING.md">Français</a> · <a href="docs/i18n/de/CONTRIBUTING.md">Deutsch</a> · <a href="docs/i18n/hi/CONTRIBUTING.md">हिन्दी</a> · <a href="docs/i18n/ar/CONTRIBUTING.md">العربية</a> · <a href="docs/i18n/bn/CONTRIBUTING.md">বাংলা</a> · <a href="docs/i18n/pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="docs/i18n/id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="docs/i18n/ur/CONTRIBUTING.md">اردو</a> · <a href="docs/i18n/ru/CONTRIBUTING.md">Русский</a> · <a href="docs/i18n/ja/CONTRIBUTING.md">日本語</a> · <a href="docs/i18n/pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="docs/i18n/ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="docs/i18n/README.md">전체 언어</a></p>

Chipmunk에 관심을 가져 주셔서 감사합니다. Chipmunk는 Mac에서 로컬 실행을 우선하는 AI 작업 공간이며, iPhone 연동 앱도 개발 중입니다. 이 가이드는 로컬 빌드를 설정하는 방법, 프로젝트 검사를 실행하는 방법, 아이디어가 실제 변경 사항을 거쳐 Pull Request(PR) 병합으로 이어지는 과정을 설명합니다.

Chipmunk는 독립적으로 개발하고 있으며 macOS 앱은 신뢰할 수 있는 프로젝트에서 평가할 수 있도록 공개 미리 보기로 제공됩니다. 검증이 끝난 정식 프로덕션 릴리스는 아닙니다. 코드베이스는 활발히 발전하고 있습니다. 대규모 재작성보다는 작고 충분히 검증된 변경을 환영합니다.

## 기여하는 방법

- [버그 신고 템플릿](.github/ISSUE_TEMPLATE/bug_report.md)을 사용해 **재현 가능한 문제를 알려 주세요.**
- 동기, 기대 동작, 검증 방법을 설명하는 이슈로 **기능이나 개선을 제안하세요.**
- `docs/`, [사용자 가이드](docs/User-guide.md) 또는 [README](README.ko.md)에서 **문서를 개선하세요.**
- 네이티브 앱, 공유 코어, iPhone 연동 앱 또는 보존된 Node/web 프로토타입에서 **코드를 수정하거나 구현하세요.**

규모가 큰 작업을 시작하기 전에 기존 이슈를 확인해 중복을 피하고, [현재 지원 범위 및 남은 검증 사항](docs/Mac-roadmap-status.md)과 [진행 및 검증 기록](V1_PROGRESS.md)을 살펴보세요. 이미 개발 방향이 바뀐 영역이 아니라 현재 로드맵에 맞추어 변경하실 수 있습니다.

## 사전 요구 사항

macOS 앱의 테스트된 개발 환경은 다음과 같습니다.

- **전체 Xcode가 선택된 Apple silicon Mac** (Swift 도구 체인, 시뮬레이터, `xcodebuild`는 Command Line Tools 단독이 아니라 Xcode에서 제공됩니다).
- 앱의 최소 배포 대상인 **macOS 13.0**. 개별 기능은 더 높은 OS, 하드웨어 또는 연결 요구 사항이 있을 수 있습니다 — 예를 들어 Apple Intelligence는 macOS 26 이상의 지원 대상 Mac이 필요합니다.
- 원래 Node/web 프로토타입을 실행하거나 테스트하려면 **Node.js 20 이상**.
- 선택 사항인 도구, 예컨대 격리된 Python 런타임 가져오기와 빌드 입력 매니페스트 스크립트에는 **Python 3**만 필요합니다.

Windows와 Linux 앱 빌드는 현재 검증된 환경에 포함되지 않습니다. 공유 코어([아키텍처 개요](#아키텍처-개요) 참고)는 향후 C++ 또는 Rust 기반 공유 코어가 현재 Swift 코어와 함께 사용되거나 이를 대체하더라도 UI를 수정할 필요가 없도록 구성되어 있습니다.

## 로컬 설정

조직 저장소를 클론한 뒤 저장소 루트에서 빌드하세요.

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

그다음 앱을 실행하세요.

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

조건을 충족하는 새 프로필에서는 해당 모델을 사용할 수 있을 때 서버, API 키, 계정이나 클라우드 전환 없이 Apple의 무료 온디바이스 모델을 자동 선택합니다. 실제 라이브러리 대신 임시 라이브러리로 시작하려면 아래 명령을 실행하세요(기존 Chipmunk 프로세스는 먼저 종료해 주세요).

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

임시 모드는 앱 데이터를 분리하는 기능이지 OS 샌드박스가 아닙니다.

## 빌드, 실행 및 테스트 명령

아래 명령은 모두 저장소 루트에서 실행합니다.

### 네이티브 macOS 앱

```bash
# Swift 패키지를 컴파일하고 단위 테스트를 실행합니다. 디자인 비교
# 테스트 자료는 건너뜁니다. 사용자 가이드와 릴리스 가이드에
# 문서화된 명령과 동일한 방식입니다.
swift build
swift test --skip ZZDesignCompareTests

# 릴리스 작업 전에 사용한 로컬 검증 경로입니다.
# 선택 사항인 네이티브 레이아웃 및 도구 체인 테스트는 --help를 참고하세요.
bash Tools/qualify-local.sh

# 임시(ad-hoc) 서명으로 .app 번들을 빌드하고 엽니다.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests`의 일부 스트리밍 케이스는 실행 시간에 민감합니다. 이 가이드 검증을 실행했을 때 기본 병렬 테스트 실행에서 "time out waiting" 실패가 보고되었지만, 같은 스위트를 `swift test --no-parallel --filter ChatViewModelOrchestrationTests`로 실행하면 58개 케이스가 모두 통과했습니다. 해당 스위트에서 타임아웃 실패가 몰려 보인다면 먼저 순차 실행으로 다시 실행한 뒤 회귀로 판단할지 결정하세요.

최적화된 릴리스 후보에는 추가 선택 단계가 따릅니다. 버전이 고정된 Python 런타임 가져오기(`python3 Tools/IsolatedRunner/prepare-runtime.py --fetch`), `make-app.sh release --candidate` 빌드, `Tools/verify-candidate.sh` 검사입니다. 이 단계들은 플랫폼과 도구 체인에 따라 달라집니다. 전체 순서는 [README 빠른 시작](README.ko.md#빠른-시작)과 [Mac 릴리스 가이드](docs/Mac-release.md)에 정리되어 있습니다.

### iPhone 연동 앱 (선택 사항)

연동 앱은 별도의 Xcode 프로젝트입니다. 서명 없이 컴파일하고 시뮬레이터 테스트를 실행하세요.

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# 필요한 경우 설치된 시뮬레이터의 기기 이름과 OS로 바꿔 주세요.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

자세한 내용은 [Phone/README.md](Phone/README.md)를 참고하세요. 실제 기기 설치, 서명, 개인 기기 페어링은 각각 사용자의 별도 승인이 필요한 단계입니다.

### Node/web 프로토타입 (선택 사항)

원래 프로토타입은 `Legacy/prototype/`에 보존 아카이브되어 그곳에서 계속 테스트됩니다.

```bash
cd Legacy/prototype
npm start   # loopback 호스트를 실행합니다 (node src/host.js)
npm test    # node --test tests/를 실행합니다
```

런타임 세션 데이터는 여전히 Git-무시되는 저장소 최상위 `data/sessions` 저장소를
사용하므로 아카이브 이전의 세션도 그대로 사용할 수 있습니다. 중첩된
`Legacy/prototype/data/` 경로도 방어적으로 Git-무시됩니다.

프로토타입 테스트 기록은 [사용자 가이드](docs/User-guide.md#original-nodeweb-prototype)에 있습니다.

### 지속적 통합

이 저장소에는 유료 CI가 없습니다. 검증은 로컬에서 실행하며, 유료 GitHub 호스팅 러너 비용이 발생하는 워크플로는 피합니다. 관련 검사를 직접 실행하고 통과한 검사를 보고하세요.

## 아키텍처 개요

- **`Sources/ChipmunkCore/`** — 플랫폼에 독립적인 로직: 모델, 로컬 모델 카탈로그, 세션 저장소, 추론 계약. 현재는 SwiftUI 라이브러리 타깃이며, 공유 코어(C++ 또는 Rust — 아직 미결정)가 UI를 건드리지 않고 옆에 놓이거나 이를 대체할 수 있도록 설계되었습니다.
- **`Sources/ChipmunkApp/`** — SwiftUI macOS 인터페이스와 앱 리소스만 다룹니다.
- **`tests/ChipmunkCoreTests/`** 및 **`tests/ChipmunkAppTests/`** — 실제 `ChatViewModel`, `SessionStoring`, `OMLXClient`를 통과하는 코어 로직 및 뷰 모델 오케스트레이션 단위 테스트.
- **`Phone/`** — 별도의 계약과 `Phone/Tests/`의 시각적 테스트 자료를 갖춘 iPhone 연동 앱 Xcode 프로젝트.
- **`Legacy/prototype/`**(`src/`, `public/`, `tests/*.test.js`, `package.json`) — 의도적으로 보존 아카이브된 원래 Stage-0 Node/web 프로토타입. 파일과 동작이 마이그레이션의 참고 자료가 되므로 계획을 논의하지 않고 삭제하거나 교체하지 마세요.
- **`Tools/`** — 빌드, 서명, 검증 및 확인 스크립트(셸과 Python). `make-app.sh`, `qualify-local.sh`, `verify-candidate.sh` 포함.
- **`docs/`** — 가이드와 기록: [사용자 가이드](docs/User-guide.md), [릴리스 및 롤백](docs/Mac-release.md), [로드맵 현황](docs/Mac-roadmap-status.md), [격리된 Python](docs/Isolated-Python.md) 등.
- **`.github/ISSUE_TEMPLATE/`** — [버그 신고 템플릿](.github/ISSUE_TEMPLATE/bug_report.md).

패키지는 수작업 `.xcodeproj`가 아니라 Swift Package Manager로 빌드하므로 `swift build`와 `swift test`로 헤더리스(headless) 빌드가 가능합니다.

## 코딩 규칙

- **작고 검토 가능한 변경.** 풀 리퀘스트 하나에 의미 있는 변경 하나. 명확한 입력과 승인 기준을 두세요. 큰 커밋 하나를 만드는 대신 기능 브랜치에서 자주 커밋하세요.
- **플랫폼 UI와 공유 로직을 분리.** SwiftUI에 의존하지 않는 새 로직은 `ChipmunkCore`에 두고 `ChipmunkApp`은 인터페이스에 집중하게 하세요.
- **주변 스타일에 맞추기.** Swift 파일은 해당 영역의 기존 이름 체계를 따르고, Node 프로토타입은 평범한 ECMAScript 모듈 스타일을 유지합니다. 커밋 메시지는 짧은 명령문 요약으로 씁니다. 예: "Fix workspace navigation", "Add the Chip local chat prototype".
- **동작 변경에는 테스트를 추가하거나 갱신.** 코어 및 뷰 모델 테스트는 `tests/`에 있고, 연동 앱 테스트는 `Phone/Tests/`에 있습니다. 가능하면 평소 사용자 흐름으로 테스트하세요.
- **데이터를 저장소에 넣지 않기.** 세션 기록, 개인 채팅 데이터, 비밀, 모델 파일, 라이브러리 백업을 커밋하지 마세요. 런타임 `/data/` 디렉터리, `.build/`, `node_modules/`는 Git이 무시합니다.
- **근거에서 민감한 정보 제거하기.** 이슈와 댓글에서 이름, 경로, 이메일 주소, 계정 정보, 자격 증명, 페어링 코드, 비공개 저장소 세부 정보를 제거하세요. 가능한 한 지어낸 텍스트와 임시 프로젝트를 사용하세요.
- **솔직하게 보고하기.** 실행해서 통과한 것이 아니라면 테스트, 빌드 또는 검증이 통과했다고 말하지 마세요. 실제로 실행한 검사와 미확인 검사를 모두 적으세요.

## 브랜치 및 풀 리퀘스트 워크플로

모든 변경은 풀 리퀘스트를 통해 `main`에 도달합니다. 저장소의 **Protect Main** 규칙 세트가 기본 브랜치의 모든 변경에 PR을 요구하며, 그곳의 브랜치 삭제와 force push를 막습니다.

1. **이슈를 열거나 찾기.** 버그 신고는 [버그 신고 템플릿](.github/ISSUE_TEMPLATE/bug_report.md)을 사용합니다. 기능 제안은 동기, 기대 동작, 검증 방법을 설명하는 일반 이슈로도 가능합니다.
2. **명확한 이름의 브랜치 만들기.** `main`에서 `local-chat`, `session-menu`, `fix-streaming` 같은 브랜치를 따세요. `main`에서 직접 작업하지 마세요.
3. **작고 의미 있는 커밋하기.** 스테이징된 diff를 하나씩 확인하고 관련 검사(`swift test`, `npm test` 또는 만진 도구 스크립트)를 로컬에서 실행하세요.
4. **풀 리퀘스트 열기.** `main`을 겨냥해 변경 내용, 실행한 검증, 남은 제한 사항을 적으세요. PR이 이슈를 완전히 해결한다면 `Fixes #123` 같은 종료 키워드로 이슈를 참조하세요. 이슈는 참조가 기본 브랜치에 반영될 때 닫힙니다.
5. **검토.** 소유자가 PR을 검토해 `main`에 병합합니다. 승인된 브랜치에는 첫 푸시 이후 통상적인 푸시를 할 수 있지만, force push는 명시적 승인이 필요합니다. 검토 피드백에는 해당 스레드에서 계속 답변하세요.

## 보안 및 개인정보 신고

Chipmunk는 개인 데이터를 로컬에 둡니다. 자격 증명, 대화 기록, 페어링 코드는 공개 이슈, 커밋, 테스트 자료에 넣지 마세요. 보안이나 개인정보 관련 문제가 의심되면 세부 내용을 모두 담은 공개 이슈를 열기보다([버그 신고 템플릿](.github/ISSUE_TEMPLATE/bug_report.md)의 안내처럼) 소유자에게 개별적으로 연락하세요.

## AI 기여

AI 도구는 개발을 도울 수 있습니다. AI 어시스턴트로 기여할 때는:

- **어시스턴트가 주장하는 것은 모두 직접 확인하세요.** 빌드, 테스트, 사용자 흐름을 실행하고 실제 결과를 PR 설명에 적으세요.
- **변경을 검토 가능하게 유지하세요.** 한 번에 큰 변경을 생성하기보다 입력과 승인 기준이 명확한 작은 변경 단위로 요청하세요.
- **기여자 표시.** AI 기여는 유지 관리자가 명시적으로 요청할 때에만 공동 작성자 표시로 남깁니다. 기여자가 기본적으로 표시를 추가하지 마세요. 전체 설명은 README의 [개발 기여자 표시](README.ko.md#개발-기여자-표시) 항목을 참고하세요.

## 라이선스

기여하시면 기여한 내용이 프로젝트와 동일한 [MIT 라이선스](LICENSE)로 배포되는 데 동의하는 것입니다.

## 다음에 볼 자료

- [README](README.ko.md) — 기능, 빠른 시작, 모델 선택, 개인정보.
- [사용자 가이드](docs/User-guide.md) — 원래 프로토타입을 포함한 일상 사용법.
- [Mac 로드맵 현황](docs/Mac-roadmap-status.md) — 현재 지원 범위와 남은 검증 사항.
- [V1_PROGRESS.md](V1_PROGRESS.md) — 개발 및 검증 기록.
- [릴리스 노트](docs/Release-notes-1.0.0.md) — 1.0.0 미리 보기 범위.

<sub>영문 원본 커밋 <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>에서 번역하였으며, 불일치 시 영문 문서가 기준입니다.</sub>
