# 기여 방법

SessionPet에 기여해 주셔서 감사합니다. 이 문서는 브랜치와 Pull Request 절차, 빌드와 시험 명령, 스킨 저작권 주의, 서명 키 취급을 설명합니다.

## 라이선스

기여한 코드는 이 저장소와 같은 GPL-3.0으로 공개됩니다. 전문은 `LICENSE`에 있습니다.

## 브랜치와 Pull Request

1. 저장소를 fork하고 `main`에서 작업 브랜치를 만듭니다. 이름은 `fix/설명`, `feat/설명`처럼 짓습니다.
2. 변경은 한 Pull Request에 한 주제만 담습니다.
3. 아래 빌드와 시험을 통과한 것을 확인하고 Pull Request를 만듭니다.
4. Pull Request 설명에 바꾼 동작, 이유, 시험한 방법을 적습니다. 화면이 바뀌면 스크린샷을 붙입니다.
5. 커밋 메시지와 Pull Request 제목은 한국어 또는 영어로 씁니다.

## 빌드

필요한 것은 macOS 14 이상과 Swift 5.9 이상(Xcode 또는 Command Line Tools)입니다.

```
./build.sh
```

`build/SessionPet.app`이 만들어집니다. `build/`는 저장소에 올리지 않습니다.

## 시험

기능마다 `--check-*` 옵션이 있습니다. 시험용 진입점이라 `SESSIONPET_TEST_HOOKS=1`이 필요합니다.

```
SESSIONPET_TEST_HOOKS=1 build/SessionPet.app/Contents/MacOS/SessionPet --check-bundled-skins
```

사용할 수 있는 옵션 목록은 `Sources/SessionPet/`에서 `"--check-`를 검색하면 나옵니다. 바꾼 기능과 관련된 옵션을 실행하고 결과를 Pull Request에 적습니다.

주의할 점
- 시험은 설치한 앱이 아니라 `build/`의 앱으로 실행합니다.
- 시험은 사용자 설정(UserDefaults)이나 실행 중인 펫에 영향을 주지 않도록 만들어져 있습니다. 새 시험을 만들 때도 같은 원칙을 지킵니다.
- 일부 시험은 파일 이름 확장자나 `bundled-skins/` 같은 번들 폴더에 쓰지 않도록 가드가 걸려 있습니다. 가드를 우회하지 않습니다.

커뮤니티 상점 서버(`server/community-store/`)는 Node.js 환경에서 시험합니다.

```
cd server/community-store
npm ci
npm run typecheck
npm test
```

## 스킨과 저작권

저장소에는 직접 만든 이미지와 글꼴만 올립니다.

올리지 않는 것
- 연예인과 실존 인물의 사진
- 다른 사람이 만든 캐릭터(만화, 게임, 방송, 상품 마스코트 등)와 그 이미지
- 출처와 사용 허락을 확인하지 못한 이미지

기본으로 넣는 스킨(`bundled-skins/`)과 견본(`samples/skins/`)은 직접 만든 것만 받습니다. skin.json에 작성자와 출처를 적어 주세요. 공식 상점 스킨은 이 저장소가 아니라 별도 릴리스로 배포합니다. 새 글꼴은 SIL OFL 같은 재배포 가능한 라이선스일 때만 추가하고, 라이선스 전문을 글꼴 폴더에 함께 둡니다.

## 서명 키

업데이트 서명 키, 커뮤니티 서명 키, 관리자 토큰, 코드 서명 인증서는 저장소에 없습니다. `~/.config/sessionpet/` 같은 개인 폴더에 두고 올리지 않습니다.

- 키가 없어도 `./build.sh`는 ad-hoc 서명으로 빌드됩니다. 이 빌드는 업데이트 파일과 커뮤니티 상점 목록을 확인하지 않습니다.
- 앱에 들어가는 공개키는 빌드할 때 `~/.config/sessionpet/update-signing.pub`, `community-signing.pub`에서 읽습니다.
- 서버 설정(`server/community-store/wrangler.toml`)의 `REPLACE_WITH_*` 값은 배포하는 사람이 자기 Cloudflare 계정 값으로 바꿉니다. 바꾼 값은 커밋하지 않습니다.
- 키, 토큰, 계정 식별자를 커밋이나 Pull Request 본문에 넣지 않습니다. 실수로 올렸으면 바로 알려 주세요.

## 문제 보고

버그와 제안은 GitHub Issues에 올려 주세요. 보안 문제는 공개 이슈로 올리지 말고 저장소 소유자에게 비공개로 알려 주세요.
