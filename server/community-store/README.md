# SessionPet 커뮤니티 스킨 상점 서버

사용자가 만든 스킨을 올리고 서로 받아 쓰는 커뮤니티 목록 서버입니다. 앱의 "문제 신고"도 이 서버가 받습니다. Cloudflare Workers, Workers KV, D1 무료 플랜만 씁니다.

기준일 2026-11-19

공식 상점(GitHub Release, 공식 서명 키)과 따로 동작합니다. 목록은 이 서버가 커뮤니티 서명 키로 서명하고, 앱은 커뮤니티 공개키로 검증합니다.

## 1. 엔드포인트

모든 응답에 `X-Content-Type-Options: nosniff`가 붙습니다. CORS는 열지 않습니다.

| 메서드 | 경로 | 인증 | 동작 |
|---|---|---|---|
| GET | `/index.json` | 없음 | 서명한 목록 본문. 공식 상점과 같은 형식에 스킨별 올린 시각 `createdAt`과 운영자 추천 `featured`(1.10절)를 더합니다. 같은 본문의 서명을 `X-SessionPet-Signature` 헤더(base64)로 함께 줍니다 |
| GET | `/index.json.sig` | 없음 | `index.json` 바이트의 Ed25519 서명(base64, 끝에 줄바꿈). 헤더를 읽지 못하는 이전 앱용 |
| GET | `/stats` | 없음 | 내려받기 통계(`application/json`, `Cache-Control: public, max-age=600`). 1.4절 |
| GET | `/skins/<id>.sessionpet-skin`, `/<id>.sessionpet-skin` | 없음 | 스킨 파일(`application/zip`) |
| GET | `/previews/<id>.png`, `/<id>.png` | 없음 | 미리보기(`image/png`) |
| POST | `/upload` | 없음 | 스킨 올리기. 성공하면 201 `{id, deleteToken, listed}` |
| POST | `/delete/<id>` | `Bearer <deleteToken 또는 ADMIN_TOKEN>` | 목록에서 빼고 파일 삭제 |
| POST | `/report/<id>` | 없음 | 신고 1건. 같은 IP는 스킨마다 1번만 셉니다. 3건이면 목록에서 숨김 |
| POST | `/event` | 없음 | 사용 통계 이벤트 접수. 성공하면 204(본문 없음). 1.6절 |
| GET | `/admin/usage?days=28` | `Bearer <ADMIN_TOKEN>` | 기능별 도달률 표. `days` 1~365, 기본 28. 1.6절 |
| POST | `/admin/rebuild` | `Bearer <ADMIN_TOKEN>` | `meta:<id>` 전체로 목록을 다시 만들고 재서명 |
| POST | `/problem-report` | 없음 | 문제 신고 1건 접수. 성공하면 201 `{id}` |
| GET | `/admin/problems?limit=50` | `Bearer <ADMIN_TOKEN>` | 최근 신고부터 `limit`건(1~200, 기본 50). `{total, open, problems}` |
| GET | `/admin/problems/<id>` | `Bearer <ADMIN_TOKEN>` | 신고 한 건 전체(진단 정보 포함) |
| POST | `/admin/problems/<id>/resolve` | `Bearer <ADMIN_TOKEN>` | 해결로 표시. 이미 해결이면 그대로 200 |
| GET·POST | `/board/...`, `/admin/board/...` | 1.7절 | 커뮤니티 |
| GET | `/skins/likes` | 없음 | 하트가 있는 공개 스킨의 id별 하트 수 `{generatedAt, likes}`(`Cache-Control: public, max-age=60`). 1.8절 |
| POST·DELETE | `/skins/<id>/like` | `X-Board-Key` | 하트 누름·취소. `{id, liked, likeCount}`. 1.8절 |
| GET | `/me/likes?limit=50&before=` | `X-Board-Key` | 이 설치가 하트를 누른 공개 스킨, 최근 순. `{likes:[{id, likedAt}], next}`. 1.8절 |
| GET | `/me/creator` | `X-Board-Key` | 이 설치가 올린 공개 스킨의 받은 하트·내려받기·받은 설치 수와 최근 7일 새 반응. 1.8절 |
| GET | `/admin/recommend/candidates` | `Bearer <ADMIN_TOKEN>` | 추천 후보(하트 3개 이상, 숨김 제외). 1.10절 |
| POST | `/admin/recommend` | `Bearer <ADMIN_TOKEN>` | `{"skinId"}` 추천 확정. 목록을 다시 서명. 1.10절 |
| DELETE | `/admin/recommend/<id>` | `Bearer <ADMIN_TOKEN>` | 추천 해제. 목록을 다시 서명. 1.10절 |
| GET·HEAD | `/s/<id>`, `/p/<id>` | 없음 | 스킨·묶음 공유 페이지(HTML). 1.9절 |
| GET | `/s/<id>/open`, `/p/<id>/open` | 없음 | 302로 `sessionpet://skin/<id>`, `sessionpet://pack/<id>`에 보냄. 1.9절 |
| GET | `/admin/shares?days=28` | `Bearer <ADMIN_TOKEN>` | 공유 페이지 조회·미리보기 봇·열기 수. 1.9절 |

루트 경로(`/<id>.sessionpet-skin`, `/<id>.png`)는 앱이 목록 주소의 기준 폴더에 `file`·`preview` 이름을 붙여 받기 때문에 둡니다.

숨김 스킨의 파일은 KV에 남지만 GET은 404를 돌려줍니다. 관리자가 `/admin/rebuild` 응답의 `hidden` 목록을 보고 `/delete/<id>`로 지웁니다.

### 1.1 업로드 양식

`multipart/form-data`이고 `Content-Length` 헤더가 있어야 합니다.

| 필드 | 형식 | 규칙 |
|---|---|---|
| `skin` | 파일 | `.sessionpet-skin`(zip), 16MB 이하 |
| `preview` | 파일 | PNG, 512KB 이하, 가로·세로 512픽셀 이하 |
| `name` | 문자열 | 1~20자 |
| `author` | 문자열 | 1~20자(닉네임) |
| `description` | 문자열 | 0~120자 |
| `tags` | 문자열 | 쉼표 구분, 최대 3개, 각 10자 |
| `character` | 문자열, 선택 | 공식 캐릭터 id. 서명을 확인한 공식 `index.json`의 `characters`(`[{id, name}]`)에 있는 id만 받습니다. 목록은 읽었는데 id가 없으면(`characters` 키가 없는 경우 포함) 400 `unknown_character`, 목록을 읽지 못하면 503 `catalog_unavailable`입니다 |
| `version` | 문자열, 선택 | 버전 이름, 1~20자. 공백 연속은 한 칸으로 줄입니다 |

문자열은 NFC로 맞춘 뒤 제어 문자와 글자 방향 제어 문자를 지우고 앞뒤 공백을 자릅니다. 글자 수는 유니코드 코드 포인트로 셉니다. HTML 특수문자는 그대로 저장하므로 앱은 이 값을 텍스트로만 표시해야 합니다.

`character`와 `version`은 올릴 때 보낸 경우에만 `index.json`의 스킨 항목에 같은 이름의 키로 실립니다. 보내지 않았거나 비어 있으면 키를 생략하므로 필드 없는 업로드와 이전 앱은 그대로 동작합니다. `character` 확인은 1.8절의 공식 목록 캐시(10분, 3초 제한)를 씁니다. GitHub 받기나 서명 확인이 실패해 목록을 읽지 못하면 503 `catalog_unavailable`로 거부하고 아무것도 저장하지 않습니다.

### 1.2 스킨 파일 검사

zip 중앙 디렉터리를 직접 읽어 검사하고, 하나라도 걸리면 전체를 거부합니다.

- 항목 64개 이하
- 최상위 폴더 하나 아래의 `skin.json`과 이미지(png, jpg, jpeg, gif, heic, webp), 선택적으로 그 아래 `sources/` 폴더의 이미지만 허용
- `skin.json` 필수, 최상위 폴더 바로 아래 이미지 1개 이상 필수
- 경로 이탈(`..`, `.`, 빈 경로 조각), 절대 경로, 드라이브 문자, 역슬래시, `__MACOSX`, 점으로 시작하는 이름 거부
- 심볼릭 링크와 일반 파일·폴더가 아닌 항목(유닉스 외부 속성) 거부
- 암호화 플래그, 실행 권한 비트, zip64, 분할 zip, zip 뒤에 붙은 데이터 거부
- 로컬 헤더 이름이 중앙 디렉터리와 다르거나 항목 데이터가 서로 겹치면 거부
- 압축 해제 크기 합계 30MB 초과, 압축률 100배 초과 항목 거부
- `skin.json`은 압축을 풀어 64KB 이하 JSON 객체인지 확인

### 1.3 문제 신고 양식

`application/json`이고 `Content-Length` 헤더가 있어야 합니다. 본문은 160KB까지입니다.

| 필드 | 형식 | 규칙 |
|---|---|---|
| `appVersion` | 문자열, 필수 | `2.2.0` 같은 숫자와 점, 20자 이하 |
| `macOS` | 문자열, 필수 | `15.1.0` 같은 숫자와 점, 20자 이하 |
| `arch` | 문자열, 필수 | 영문 소문자·숫자·밑줄 1~16자(`arm64`, `x86_64`) |
| `diagnostics` | 문자열, 필수 | 진단 정보 원문. UTF-8로 64KB 이하, 비어 있으면 거부 |
| `note` | 문자열, 선택 | 사용자가 적은 설명. 2,000자 이하 |
| `contact` | 문자열, 선택 | 회신 연락처. 한 줄, 100자 이하 |

- `diagnostics`와 `note`는 CRLF와 CR을 LF로 바꾸고, 탭과 줄바꿈을 뺀 제어 문자와 글자 방향 제어 문자를 지웁니다. `contact`와 나머지 필드는 1.1과 같은 방식으로 정리합니다
- 표에 없는 필드는 저장하지 않습니다
- IP 원문은 저장하지 않습니다. 하루 계수에만 IP 해시 조각을 씁니다(2절)
- 경로의 사용자 이름, 이메일, 토큰 형태 문자열은 앱이 보내기 전에 가립니다. 서버는 내용을 다시 가리지 않습니다

`SLACK_WEBHOOK_URL` 시크릿이 있으면 접수할 때마다 Slack Incoming Webhook으로 한 줄을 보냅니다.

- 담는 것: 앱 버전, macOS, arch, `note` 앞 100자(줄바꿈은 공백), id
- 담지 않는 것: `contact`, 진단 정보
- `&`, `<`, `>`는 바꿔 써서 멘션이나 링크로 읽히지 않게 합니다
- 응답과 별도로 보내고 5초 안에 끝나지 않으면 끊습니다. 실패하면 로그만 남기고 접수는 그대로 성공입니다
- 시크릿이 없으면 보내지 않습니다

### 1.4 통계 응답

`GET /stats`는 Cron이 하루 한 번 만든 KV `stats:latest` 값을 그대로 돌려줍니다. 요청 중에는 KV에 쓰지 않습니다.

```json
{"generatedAt":"2026-11-19T03:17:00Z","official":{"kurimanju":{"total":120,"week":18}},"community":{"k3x9a0b2cd":{"total":7,"week":5}}}
```

| 필드 | 내용 |
|---|---|
| `generatedAt` | Cron이 계산한 UTC 시각. `stats:latest`가 아직 없으면 요청 시각 |
| `official.<id>` | 공식 스킨 id별 `total`(누적)과 `week`(최근 7일) |
| `community.<id>` | 커뮤니티 스킨 id별 `total`(전체 합)과 `week`(최근 7일 합) |

- 공식 숫자는 GitHub Release `week-ends/session-pet-skins` 태그 `skins`의 `<id>.sessionpet-skin` 자산 `download_count`입니다. 인증 없이 `User-Agent: session-pet-stats`로 읽습니다
- 공식 `week`는 오늘 누적에서 7일 전 스냅샷 누적을 뺀 값입니다. 7일 전 스냅샷이 없으면 가장 오래된 스냅샷을 기준으로 하고, 스냅샷이 오늘 것 하나뿐이면 0입니다
- 자산을 같은 이름으로 다시 올리면 `download_count`가 0부터 다시 시작합니다. 이전 스냅샷보다 줄어들면 줄어든 만큼을 KV `gh:base:<id>`에 더해 누적이 줄지 않게 합니다
- 커뮤니티 숫자는 스킨 파일(`/skins/<id>.sessionpet-skin`, `/<id>.sessionpet-skin`)을 200으로 내려준 횟수입니다. 미리보기, 목록, 404와 숨김 스킨 요청은 세지 않습니다. 같은 IP의 반복 요청도 막지 않고 그대로 셉니다
- 커뮤니티 `week`는 오늘을 포함한 7개 날짜(UTC)의 합입니다
- D1 바인딩 `DB`가 없으면 `community`는 `{}`입니다. 계수와 통계 계산 모두 오류 없이 건너뜁니다
- GitHub 호출이 실패하면 직전 `stats:latest`의 `official`을 그대로 쓰고 로그만 남깁니다

### 1.5 오류 응답

본문은 `{"error": "<errorCode>", "message": "<문구>"}`입니다.

| HTTP status | errorCode | 노출 문구 예 |
|---|---|---|
| 400 | `invalid_form` | multipart 본문을 읽지 못했습니다 / skin과 preview 파일이 필요합니다 |
| 400 | `invalid_field` | 이름(name)은 1~20자여야 합니다 / 태그는 3개까지입니다 / appVersion 형식이 올바르지 않습니다 / note는 2000자까지입니다 / limit은 1~200이어야 합니다 |
| 400 | `invalid_preview` | 미리보기가 PNG 파일이 아닙니다 / 미리보기는 가로·세로 512픽셀 이하여야 합니다 |
| 400 | `unknown_character` | 공식 캐릭터 목록에 없는 character입니다 |
| 503 | `catalog_unavailable` | 공식 목록을 잠시 확인할 수 없어요. 잠시 뒤 다시 올려 주세요 |
| 400 | `invalid_skin` | 스킨 파일을 받을 수 없습니다: <사유> |
| 400 | `invalid_json` | JSON 본문을 읽지 못했습니다 / JSON 객체를 보내 주세요 |
| 401 | `unauthorized` | Authorization: Bearer <삭제 토큰>이 필요합니다 |
| 403 | `forbidden` | 삭제 토큰이 맞지 않습니다 / 관리자 토큰이 필요합니다 |
| 404 | `not_found` | 스킨이 없습니다 / 신고가 없습니다 |
| 405 | `method_not_allowed` | POST만 받습니다 / GET만 받습니다 |
| 411 | `length_required` | Content-Length가 필요합니다 |
| 413 | `too_large` | 스킨 파일은 16MB까지입니다 / 진단 정보는 64KB까지입니다 |
| 415 | `unsupported_media_type` | multipart/form-data로 보내 주세요 / application/json으로 보내 주세요 |
| 429 | `ip_daily_limit` | 한 곳에서 하루 5건까지 올릴 수 있습니다 / 한 곳에서 하루 5건까지 신고할 수 있습니다 |
| 429 | `daily_limit` | 오늘 업로드가 전체 150건에 도달했습니다 / 오늘 문제 신고가 전체 100건에 도달했습니다 / 오늘 받을 수 있는 신고 용량 512KB를 넘었습니다 |
| 500 | `signing_key`, `config`, `internal` | 서명 키 설정이 올바르지 않습니다 / 서버 오류가 났습니다 |
| 503 | `busy` | 목록을 고치지 못했습니다. 잠시 뒤 다시 시도해 주세요 / 잠시 뒤 다시 시도해 주세요 |
| 507 | `store_full` | 상점에 스킨이 500개로 가득 찼습니다 / 상점 저장 공간이 가득 찼습니다 |

업로드 응답의 `listed`가 `false`면 파일과 메타는 저장됐지만 목록 쓰기가 두 번 실패한 것입니다. `/admin/rebuild`를 실행하면 목록에 들어갑니다.

### 1.6 사용 통계

앱이 사용자가 켠 경우에만 익명 이벤트를 보냅니다. 서버는 KV에 쓰지 않고 Workers Analytics Engine(데이터셋 `sessionpet_events`)에만 씁니다. IP와 User-Agent는 읽지도 저장하지도 않습니다.

요청 본문은 64KB 이하 JSON입니다. 위반은 모두 400 `invalid_event`입니다.

```json
{"installId":"<uuid>","appVersion":"2.3.0","osVersion":"27.2","events":[{"name":"feature_used","feature":"skin.apply","ts":1732000000}]}
```

| 필드 | 조건 |
|---|---|
| `installId` | UUID |
| `appVersion`, `osVersion` | 숫자와 점(`2.3.0`, `27.2`) |
| `events` | 1~50건 |
| `events[].name` | `app_launch`, `session`, `feature_used`, `setting_changed`, `screen_shown` 중 하나 |
| `events[].feature` | `[a-z0-9._-]{1,48}`. `feature_used`, `setting_changed`, `screen_shown`은 필수, 나머지는 생략 가능 |
| `events[].value` | 선택. 0 이상 1e9 이하 숫자(세션이면 초) |
| `events[].ts` | 유닉스 초 정수 |

저장 형태는 `writeDataPoint({indexes:[installId], blobs:[name, feature, appVersion, osVersion], doubles:[value, ts]})`입니다. `EVENTS` 바인딩이 없으면 검사만 하고 204로 버립니다.

일 집계는 기존 Cron(UTC 03:17)이 전날(UTC) 이벤트를 Analytics Engine SQL API로 읽어 D1 `usage_daily(day, feature, installs, events)`에 씁니다. 같은 날을 다시 돌리면 같은 행을 덮어씁니다.

| `usage_daily.feature` | 뜻 |
|---|---|
| `active` | 그날 이벤트를 보낸 설치 수와 전체 이벤트 수 |
| `app_launch`, `session` | feature가 없는 이벤트 |
| `feature_used:<feature>`, `setting_changed:<feature>`, `screen_shown:<feature>` | 기능별 도달 설치 수와 이벤트 수 |

`CF_ACCOUNT_ID`, `ANALYTICS_API_TOKEN`, `DB` 중 하나라도 없으면 집계를 건너뛰고 로그만 남깁니다. 하루 행은 설치 수 큰 순서 500개까지 씁니다.

`GET /admin/usage`는 어제까지 `days`일을 합칩니다. `reach`는 기능별 설치·일 합계를 `active` 설치·일 합계로 나눈 하루 평균 도달률입니다.

```json
{"from":"2026-10-22","to":"2026-11-18","days":28,"daysWithData":20,"activeInstallDays":210,"events":3100,"features":[{"feature":"feature_used:skin.apply","events":400,"installDays":120,"reach":0.5714}]}
```

### 1.7 커뮤니티 글

앱 오른쪽 클릭 메뉴 "커뮤니티"의 글·답글이 쓰는 API입니다. 글·답글·태그·좋아요·신고는 D1, 첨부 이미지는 KV(바인딩 `STORE`)에 `board-media/<난수>.<확장자>` 키로 두고 메타데이터에 `contentType`·`size`를 넣습니다. 이미지 주소(`/board/images/<난수>.<확장자>`)는 그대로입니다. 스키마는 `migrations/0003_board.sql`입니다.

쓰기 요청은 `X-Board-Key` 헤더가 필요합니다. 앱이 설치마다 만든 임의 32바이트의 base64url(43자)입니다. 서버는 이 값의 SHA-256만 저장하고, 앞 6자를 작성자 표시(`author.tag`)로 씁니다. 키가 없으면 401 `board_key_required`, 형식이 틀리면 400 `invalid_board_key`입니다. 글과 답글의 `authorName`이 운영 이름(운영자, 관리자, 운영진, SessionPet 운영 등)과 같거나, 공백·기호·대소문자·전각 차이만 있으면 400 `reserved_name`입니다. 운영자 답글은 이 검사를 거치지 않습니다.

| 메서드 | 경로 | 동작 |
|---|---|---|
| GET | `/board/posts?tags=a,b&cursor=<id>&limit=20` | 최신 글부터. `tags`는 하나라도 붙은 글(최대 10개). `{posts, nextCursor}` |
| GET | `/board/posts/count?tags=a,b&after=<id>` | `after`보다 새 글 수(최대 99)와 가장 새 글 id. `{count, latestId}`. `Cache-Control: public, max-age=15` |
| GET | `/board/tags` | `{defaults, popular:[{tag, count}]}`. 최근 30일 많이 쓴 태그 20개. `Cache-Control: public, max-age=60` |
| GET | `/board/posts/<id>?after=<답글 id>&limit=50` | 글과 답글(오래된 순). `{post, replies, nextCursor}` |
| POST | `/board/posts` | multipart. `authorName`, `body`, `tags`(쉼표 구분), `image` 0~4개. 201 `{post}` |
| POST | `/board/posts/<id>/replies` | JSON `{authorName, body}`. 201 `{reply}` |
| POST | `/board/posts/<id>/like` | JSON `{liked: true\|false}`. `{liked, likeCount}`. 설치마다 글 하나에 한 번만 셉니다 |
| POST | `/board/posts/<id>/report`, `/board/replies/<id>/report` | 설치마다, IP마다 1번만 셉니다. 서로 다른 IP 3곳이면 숨김. `{counted, hidden}` |
| GET | `/board/images/<key>` | 보이는 글의 이미지. `Cache-Control: public, max-age=86400` |
| GET | `/admin/board/reported?limit=50` | `Bearer <ADMIN_TOKEN>`. 신고가 있거나 숨긴 글·답글 |
| POST | `/admin/board/(posts\|replies)/<id>/(hide\|show\|delete)` | `Bearer <ADMIN_TOKEN>`. `show`는 다시 보이게 하고 이후 신고로 숨기지 않습니다. `delete`는 글이면 답글·태그·좋아요·저장·이미지까지 지웁니다 |
| POST | `/admin/board/posts/<id>/status` | `Bearer <ADMIN_TOKEN>`. JSON `{status: "done"\|null}`. `done`이면 앱 글 머리에 "반영됨"이 붙습니다. `{id, status}` |
| POST | `/admin/board/posts/<id>/replies` | `Bearer <ADMIN_TOKEN>`. JSON `{body}`(500자). 작성자 이름 "운영자", `official: true`로 저장하고 신고로 숨기지 않습니다(`kept`). 설치·IP 한도를 세지 않습니다. 201 `{reply}` |
| GET | `/board/posts?tags=<태그>&sort=popular&cursor=<0~200>` | 최근 30일 글을 좋아요 수 + 2 × 다른 사람 답글 수 순으로. `cursor`는 건너뛸 개수이고 `nextCursor`도 그 값입니다. `sort`는 `latest`(기본)·`popular`만 받고 그 밖은 400 |
| GET | `/board/communities` | 운영자가 지정한 커뮤니티. `{communities:[{tag, name, emoji, description, posts30, subscribers?}]}`. 구독자 수는 3명 이상일 때만. `Cache-Control: public, max-age=300` |
| GET | `/board/communities/<tag>` | 커뮤니티 머리. `{tag, official, name, emoji?, description?, posts, posts30, subscribers?, subscribed}`. 지정되지 않은 태그도 `official: false`로 줍니다 |
| POST | `/admin/board/communities/<tag>` | `Bearer <ADMIN_TOKEN>`. JSON `{name, emoji, description, sort, state: visible\|hidden}`로 지정·수정합니다(이름 20자, 이모지 8자, 설명 80자) |
| GET | `/board/me/likes?before=<커서>&limit=20` | 내가 좋아요한 글(좋아요한 순). `{posts, next}` |
| GET | `/board/me/posts?cursor=<id>&limit=20` | 내가 쓴 글. `{posts, nextCursor}` |
| GET, POST | `/me/saves` | GET `?kind=post\|skin&before=<커서>`는 저장한 글 `{posts, next}` 또는 스킨 `{skins:[{id, savedAt}], next}`. POST JSON `{kind, id, saved}`. 종류마다 1,000개, IP마다 하루 300번. 넘으면 409 `save_limit`, 429 `ip_daily_limit` |
| GET | `/me/activity?before=<ISO>&limit=50` | 최근 30일 내 글의 답글(하나씩)과 좋아요, 내 스킨의 하트·받기(대상과 UTC 날짜별 묶음). `{items:[{kind, at, target:{type, id}, count, actor?, preview?}], next}` |
| GET | `/me/pulse?tags=a,b&after=<id>[,<id>…]&activitySince=<ISO>` | 태그별 기준 id 이후 새 글 수와 `activitySince` 이후 활동 수(각 최대 99). `{newPosts:{count, latestId, byTag}, activity}` |
| GET, POST | `/me/subscriptions` | 커뮤니티(`tag`)·캐릭터(`character`) 구독. POST JSON `{kind, target, subscribed}`. 50개까지, IP마다 하루 100번. 넘으면 409 `subscription_limit` |

| 항목 | 한도 |
|---|---|
| 본문 | 글 1,000자, 답글 500자 |
| 별칭, 태그 | 20자. 태그는 글자·숫자·`_`·`-`, 영문은 소문자로 바꿈, 글마다 1~5개 |
| 이미지 | PNG·JPEG·GIF·WebP, 장당 5MB, 글마다 4장, 가로세로 8,192px, 4천만 화소 이하 |
| 글 | 설치마다 1분 3개·하루 20개, IP마다 하루 60개, 전체 하루 500개. 검증에 실패한 요청까지 IP마다 하루 120번 |
| 답글 | 설치마다 1분 10개·하루 200개, IP마다 하루 400개, 전체 하루 3,000개. 검증에 실패한 요청까지 IP마다 하루 800번 |
| 좋아요 | IP마다 하루 300번(취소도 1번으로 셈) |
| 신고 | 설치마다 하루 30건, IP마다 하루 60건 |
| 이미지 용량 | 전체 하루 1GB, 누적 8GB |

한도를 넘으면 429이고 `error`로 `minute_limit`, `install_daily_limit`, `ip_daily_limit`, `ip_attempt_limit`, `daily_limit`, `image_daily_limit`, `image_upload_daily_limit`, `report_daily_limit` 중 하나를 줍니다. `ip_attempt_limit`은 검증에 실패한 글·답글 요청까지 센 IP별 하루 시도 횟수 한도입니다. 답글 id가 겹치는 드문 경우와 D1 쓰기 실패는 503 `busy`입니다. 누적 이미지 용량이 차면 507 `storage_full`, D1 바인딩이 없으면 503 `board_unavailable`입니다. 하루 이미지 업로드가 전체 600장을 넘으면 429 `image_upload_daily_limit`입니다.

이미지는 파일 앞 바이트로 형식을 판정하고 확장자와 `Content-Type`은 보지 않습니다. 저장 전에 JPEG의 APP1(EXIF·XMP)·APP13(IPTC), PNG의 `eXIf`·`tEXt`·`zTXt`·`iTXt`, WebP(VP8X)의 `EXIF`·`XMP` 청크를 지웁니다. JPEG 회전 값이 1이 아니면 회전 값만 담은 EXIF를 다시 넣습니다. GIF는 바꾸지 않습니다.

글에는 `status`(`"done"` 또는 null), 답글에는 `official`(운영자 답글이면 true)이 항상 붙습니다. 둘은 관리자 API로만 바뀌고, 일반 요청에 같은 이름의 필드를 넣어도 무시합니다. 저장 열은 `migrations/0008_board_status.sql`(0003 뒤)입니다. 태그 `의견`은 `기능제안`으로 바꿔 저장·검색합니다. 기본 태그(`defaults`)는 스킨, 기능제안, 질문, 버그 순입니다.

`/me/*`와 `/board/me/*`는 `X-Board-Key`가 필요하고(없으면 401) 설치마다 따로 셉니다. 응답의 글에는 `saved`, `mine`, 첫 태그가 지정 커뮤니티면 `community:{name, emoji}`가 붙습니다. 저장·커뮤니티·구독은 `migrations/0007_board_threads.sql`(0004·0005 뒤)에 있으며 배포 전에 `npx wrangler d1 execute sessionpet-community-stats --remote --file=migrations/0007_board_threads.sql`로 적용합니다. 모두 D1만 쓰고 KV 쓰기는 늘지 않습니다.

IP는 그날(UTC) 날짜와 `ADMIN_TOKEN`을 섞은 SHA-256으로만 저장합니다. IPv6는 앞 64비트(/64)만 남겨 해시하므로 같은 대역은 한 곳으로 셉니다. 글의 좋아요 수와 답글 수는 `board_posts.like_count`·`reply_count`에 두고 좋아요·답글·숨김·삭제 때 같은 batch에서 갱신합니다. IP별 시도 횟수(`board_attempts`)는 Cron이 하루 한 번 어제까지의 행을 지웁니다.

### 1.8 제작자 식별과 스킨 하트

스킨 하트와 작성자 기록은 D1(`migrations/0004_creator.sql`)에 둡니다. KV 쓰기는 늘지 않습니다.

- 앱이 `/upload`에 `X-Board-Key`(게시판과 같은 설치 키)를 보내면 그 SHA-256을 `skins.author_id`에 기록합니다. 헤더가 없는 예전 앱의 업로드와 이 기능 전에 올린 스킨은 `author_id`가 null입니다. 형식이 틀린 헤더는 400 `invalid_board_key`입니다
- 하트는 설치 키마다 스킨 하나에 1번입니다. KV `meta:<id>`가 없거나 숨긴 스킨이면 404입니다. 예전 스킨은 첫 하트 때 `skins` 행을 `author_id` 없이 만듭니다
- 공식 스킨도 하트를 받습니다. id가 `^[a-z0-9][a-z0-9-]{1,39}$` 형식이고 공식 목록에 있으면 되며, 첫 하트 때 `skins` 행을 `author_id` NULL, `created_at`은 그 시각으로 만듭니다. 공식 목록은 GitHub 릴리스의 `index.json`과 `index.json.sig`를 앱 업데이트 공개키로 확인한 id 집합과 `characters` 목록이고, Cache API에 10분 둡니다(KV 쓰기 없음). 받기는 3초 제한이며 받기나 서명 확인이 실패하면 KV `stats:latest`의 `official` 키로 대체합니다. 두 출처 모두에 없으면 404입니다
- 올린 사람이 자기 스킨에 누른 하트는 `skin_likes.own = 1`로 저장합니다. 표시하는 `likeCount`에는 들어가고 `/me/creator`의 하트 합계에서는 빠집니다
- `/me/creator` 응답은 `{skins:[{id, likes, downloads, installs, newLikes, newInstalls}], likes, downloads, installs, newLikes, newInstalls, recentSince}`입니다. `installs`는 `skin_installs`의 서로 다른 설치 수(앱 화면의 "N개 설치에서 함께하는 중"), `newLikes`·`newInstalls`는 `recentSince`(오늘 포함 7개 날짜의 첫날, UTC) 이후의 새 하트(자기 하트 제외)와 새 설치입니다. D1 읽기만 하고 KV에는 쓰지 않습니다. 설치당 받기를 보내는 앱(2.4.2) 전의 받기는 `installs`에 잡히지 않습니다
- 한 IP(IPv6는 /64)는 UTC 하루 하트 요청 300번까지입니다. 넘으면 429 `ip_daily_limit`입니다(`board_attempts`의 `skin_like` 행)
- 신고로 숨겨지면 `skins.state`를 `hidden`으로, 삭제하면 `skins`·`skin_likes` 행을 지웁니다. 이 D1 쓰기가 실패하면 로그만 남깁니다
- D1 바인딩이 없으면 이 절의 주소는 503 `likes_unavailable`이고 업로드는 작성자 기록 없이 그대로 됩니다
- 적용: `npx wrangler d1 execute sessionpet-community-stats --remote --file=migrations/0004_creator.sql` 뒤에 배포합니다

### 1.9 공유 페이지와 받기 집계

앱의 "공유" 버튼이 복사하는 주소입니다. 공유 페이지는 KV에 쓰지 않고, 조회 수는 D1(`migrations/0005_share.sql`)에 둡니다.

- `/s/<id>`는 커뮤니티 스킨(`^[a-z0-9]{10}$`, `meta:<id>` 읽기 1회, 숨김 제외)을 먼저 찾고, 없으면 서명을 확인한 공식 목록(10분 캐시)에서 찾습니다. `/p/<id>`는 공식 묶음만 찾습니다
- 페이지는 이름, 미리보기, 설명, 캐릭터·버전, 하트 수(공개 커뮤니티 스킨만 `skins.like_count`), 커뮤니티 스킨이면 "만든 사람 <닉네임>"을 보입니다. 닉네임은 업로드 창에서 "상점에 그대로 보여요"로 받아 목록에 이미 공개된 `author`이고, 비어 있으면 "커뮤니티 제작자"입니다. 운영자 추천 스킨은 앞에 "운영자 추천"을 붙입니다(`skin_featured` 읽기 1회). 올린 사람 페이지나 `author_id`는 보이지 않습니다
- 설명은 글자 그대로 보이고 URL을 링크로 만들지 않습니다. 앱 상세도 같은 글을 링크 없이 보입니다. 업로드는 설명의 URL을 거절하지 않습니다
- 사람이 넣은 값은 모두 HTML로 바꿔 씁니다. 응답에는 스크립트를 막는 CSP(`default-src 'none'`, 스타일은 sha256 해시 하나, 이미지는 자기 주소와 GitHub), `Referrer-Policy: no-referrer`, `Cache-Control: public, max-age=300`을 붙입니다. 없거나 숨긴 대상은 404 HTML이고 세지 않습니다
- "SessionPet에서 열기"는 `/open`으로 가서 302로 앱 링크에 보냅니다(`Cache-Control: no-store`). 앱이 없으면 열리지 않으므로 페이지에 설치 안내(`https://github.com/week-ends/session-pet-releases/releases/latest`)를 함께 둡니다
- `share_views(kind, target, day, step, n)`에 UTC 날짜별로 1을 더합니다. `step`은 사람이 본 페이지 `view`, 메신저 미리보기 봇(User-Agent 판정) `bot`, 열기 `open`입니다. HEAD와 봇의 `/open`은 세지 않습니다. 있는 대상만 세므로 행 수는 대상 수 × 날짜 수 × 3이 상한입니다
- `GET /admin/shares?days=28`은 오늘을 포함한 최근 `days`일(1~365, 기본 28)을 합쳐 `{from, days, items:[{kind, id, view, bot, open}]}`로 줍니다

커뮤니티 스킨 파일 받기는 아래처럼 셉니다. 공식 스킨은 종전대로 GitHub `download_count`입니다.

| 요청 헤더 | 세는 방법 |
|---|---|
| `X-SessionPet-Purpose` 없음(이전 앱) | 종전처럼 요청마다 `downloads.n`에 1 |
| `X-SessionPet-Purpose: detail` | 세지 않음(자세히 화면 미리보기) |
| `X-SessionPet-Purpose: install` + `X-SessionPet-Install` | 같은 설치·같은 스킨의 첫 받기만 `downloads.n`에 1 |
| `install`인데 토큰이 없거나 형식이 틀림 | 세지 않음 |

- `X-SessionPet-Install`은 앱이 `SHA-256("skin-install\n" + 설치 키 + "\n" + 스킨 id)`로 만든 소문자 hex 64자입니다. 스킨마다 값이 달라 서버가 한 설치의 여러 스킨 받기나 게시판·하트 작성자 해시와 잇지 못합니다
- 서버는 토큰을 한 번 더 해시해 `skin_installs(skin_id, installer, day)`에 넣습니다. 스킨을 지우면 이 행도 지웁니다
- 이전 앱이 남아 있는 동안 `downloads`에는 요청당 계수와 설치당 계수가 섞입니다
- 적용: `npx wrangler d1 execute sessionpet-community-stats --remote --file=migrations/0005_share.sql` 뒤에 배포합니다. 적용 전에 배포하면 페이지는 뜨지만 조회 수와 설치당 받기 계수 쓰기가 오류 로그만 남깁니다

### 1.10 운영자 추천

운영자가 고른 커뮤니티 스킨을 커뮤니티 `index.json`의 `featured`(스킨 id 배열, 최근 추천 순, 최대 50개)로 싣습니다. 앱은 이 배열로 상점에 "추천" 묶음을 만듭니다. 공식 목록(GitHub 릴리스)과 그 `collections`는 바꾸지 않고, 추천 스킨은 올린 사람 소유와 삭제 토큰을 그대로 유지합니다. 추천 기록은 D1 `skin_featured(skin_id, featured_at)`(`migrations/0006_featured.sql`)에 둡니다.

- `GET /admin/recommend/candidates`는 `{minLikes: 3, candidates:[{id, name, author, likes, installs, createdAt, featuredAt}]}`입니다. 공개 상태이고 하트(자기 하트 제외)가 3개 이상이며 KV `meta:<id>`가 숨김이 아닌 커뮤니티 스킨만, 하트 많은 순으로 200개까지입니다. 이미 추천한 스킨은 `featuredAt`이 있습니다
- `POST /admin/recommend` 본문 `{"skinId": "<10자 id>"}`는 추천을 기록하고 목록을 다시 서명합니다. 하트 수는 따지지 않습니다(운영자 판단). id 형식이 틀리면 400 `invalid_field`, 없거나 숨긴 스킨이면 404입니다. 다시 확정해도 처음 추천 시각을 그대로 둡니다. 응답은 `{id, featured}`입니다
- `DELETE /admin/recommend/<id>`는 추천을 풀고 목록을 다시 서명합니다. 응답은 `{id, removed, featured}`이고 추천하지 않은 스킨이면 `removed`가 false입니다
- 신고로 숨기거나 지운 스킨은 `skin_featured` 행도 지웁니다. 업로드·삭제·신고로 목록을 다시 쓸 때는 직전 목록의 `featured`를 이어 쓰고(D1 읽기 없음), `/admin/rebuild`는 `skin_featured`로 다시 만듭니다
- KV 쓰기는 확정·해제 1번마다 `index` 1건입니다
- 운영자 확정 예시(토큰은 셸 변수로만 다룹니다)

```sh
STORE=https://sessionpet-community-store.<계정 하위 도메인>.workers.dev
curl -s -H "Authorization: Bearer $SESSIONPET_ADMIN_TOKEN" "$STORE/admin/recommend/candidates"
curl -s -X POST -H "Authorization: Bearer $SESSIONPET_ADMIN_TOKEN" -H "Content-Type: application/json" --data '{"skinId":"cadnzhnxp4"}' "$STORE/admin/recommend"
curl -s -X DELETE -H "Authorization: Bearer $SESSIONPET_ADMIN_TOKEN" "$STORE/admin/recommend/cadnzhnxp4"
```

- 적용 순서: `npx wrangler d1 execute sessionpet-community-stats --remote --file=migrations/0006_featured.sql` 뒤에 배포하고, 배포 뒤 `POST /admin/rebuild`를 한 번 불러 이 기능 전에 올린 스킨의 `createdAt`을 채웁니다. 테이블 없이 배포하면 추천 주소는 500, 공유 페이지의 추천 표시는 빠지고, 숨김·삭제의 추천 정리는 오류 로그만 남깁니다

## 2. KV 키 구조

| 키 | 값 | 메타데이터 |
|---|---|---|
| `index` | `index.json` 본문 그대로 | `{sig, day, ips, count, bytes}` |
| `skin:<id>` | 스킨 파일 바이트 | 없음 |
| `preview:<id>` | 미리보기 바이트 | 없음 |
| `meta:<id>` | `{entry, previewSize, createdAt, deleteTokenHash, reports, reporters, hidden}` | 없음 |
| `problem:<id>` | `{id, receivedAt, expiresAt, appVersion, macOS, arch, note, contact, diagnostics, resolved, resolvedAt}` | `{appVersion, macOS, arch, note(앞 100자), hasContact, resolved}` |
| `problem-count:<YYYY-MM-DD>` | `{ips, bytes}` 그날(UTC) 신고 계수 | 없음 |
| `gh:<YYYY-MM-DD>` | `{<id>: 보정 포함 누적}` 공식 내려받기 일별 스냅샷 | 없음 |
| `gh:base:<id>` | 자산 재업로드로 줄어든 누적을 메우는 보정값(문자열) | `{base}` |
| `stats:latest` | `GET /stats` 본문 그대로 | 없음 |

- `index` 메타데이터의 `sig`는 본문 서명입니다. 본문과 서명을 키 하나에 함께 써서 둘이 어긋나지 않게 합니다
- `day`와 `ips`는 그날(UTC) 업로드 계수입니다. 업로드 한 건마다 IP 해시 앞 3바이트의 base64url 4자를 `ips`에 붙입니다. 길이/4가 그날 전체 건수이고, 같은 조각의 개수가 IP별 건수입니다. 하루 150건이면 600자라 메타데이터 상한 1024바이트 안에 듭니다
- `count`와 `bytes`는 숨김 스킨을 포함한 저장 스킨 수와 바이트 합계입니다
- IP 원문은 저장하지 않습니다. 업로드 계수는 `upload:<날짜>`, 신고 중복 판정은 `report:<id>`를 솔트로 `ADMIN_TOKEN`과 함께 섞은 SHA-256 해시만 씁니다. `ADMIN_TOKEN`을 바꾸면 그날 IP별 계수와 신고 중복 기록이 초기화됩니다
- `deleteToken`은 서버에 SHA-256 해시만 남습니다. 응답으로 한 번만 돌려주므로 잃어버리면 관리자만 지울 수 있습니다
- 신고 id는 `20261119T051233Z-<영문 소문자·숫자 10자>`입니다. 앞부분이 UTC 접수 시각이라 키 사전순이 접수순입니다
- `problem:<id>`는 접수 90일 뒤 KV가 지웁니다. 해결 처리로 다시 쓸 때도 처음 만료 시각(`expiresAt`)을 그대로 씁니다
- `problem-count:<날짜>`는 이틀 뒤 KV가 지웁니다. `ips`는 업로드 계수와 같은 4자 IP 조각이고 솔트는 `problem:<날짜>`입니다. `bytes`는 그날 저장한 신고 값 크기 합계입니다
- 신고 목록 조회(`/admin/problems`)는 값을 읽지 않고 키 메타데이터만 씁니다
- `gh:<날짜>`는 8일 뒤 KV가 지웁니다. 공식 누적은 `download_count + gh:base:<id>`입니다
- `gh:base:<id>`는 보정이 필요해질 때만 쓰고 만료가 없습니다. 값은 메타데이터 `{base}`에도 있어 목록 조회 한 번으로 전부 읽습니다

D1 테이블 `downloads(id TEXT, day TEXT, n INTEGER, PRIMARY KEY(id, day))`는 `migrations/0001_downloads.sql`로 만듭니다. `day`는 UTC 날짜이고 스킨 파일을 내려줄 때마다 `INSERT ... ON CONFLICT(id, day) DO UPDATE SET n = n + 1`로 1을 더합니다. 행 수는 스킨 수 × 날짜 수이며 지우지 않습니다. `X-SessionPet-Purpose`를 보내는 앱의 받기는 1.9절대로 셉니다.

## 3. 무료 한도

Workers 무료 플랜 기준(2026-11-19 Cloudflare 문서): 요청 10만/일, CPU 10ms/요청. KV 무료 플랜: 읽기 10만/일, 쓰기 1,000/일, 삭제 1,000/일, 목록 1,000/일, 저장 1GB, 값 25MiB, 같은 키 쓰기 초당 1회, 메타데이터 1024바이트.

### 3.1 동작별 KV 사용량

| 동작 | 쓰기 | 삭제 | 읽기 | 목록 |
|---|---|---|---|---|
| 업로드 1건 | 4 (`skin`, `preview`, `meta`, `index`) | 0 | 2 (`index`, id 중복 확인) | 0 |
| 삭제 1건 | 1 (`index`) | 3 | 2 | 0 |
| 신고 1건 | 1 (`meta`), 3번째 신고면 +1 (`index`) | 0 | 1~2 | 0 |
| 목록 재생성 | 1 | 0 | 1 + 저장 스킨 수 | 1 |
| 목록·서명 받기 | 0 | 0 | 1씩 | 0 |
| 스킨·미리보기 받기 | 0 | 0 | 2씩 (`meta`, 파일) | 0 |
| 문제 신고 1건 | 2 (`problem-count`, `problem`) | 0 | 1 (`problem-count`) | 0 |
| 통계 받기(`/stats`) | 0 | 0 | 1 (`stats:latest`) | 0 |
| 통계 Cron 1회(하루 1번) | 2 (`gh:<날짜>`, `stats:latest`), 보정이 바뀐 스킨마다 +1 | 0 | 2~3 (`stats:latest`, 이전·기준 스냅샷), 보정 메타데이터가 없는 키마다 +1 | 2 (`gh:20`, `gh:base:`) |
| 한도에 걸린 신고 | 0 | 0 | 1 | 0 |
| 신고 목록 조회 | 0 | 0 | 0 | 저장 신고 1,000건마다 1 |
| 신고 상세 조회 | 0 | 0 | 1 | 0 |
| 해결 처리 | 1 (이미 해결이면 0) | 0 | 1 | 0 |

스킨 파일 받기는 KV 쓰기 없이 D1에 1건을 씁니다(3.3절).

목록 쓰기와 신고 계수 쓰기가 실패하면 1.1초 뒤 한 번 더 쓰므로 그때만 쓰기가 1 늘어납니다.

### 3.2 상한 설정

| 상한 | 값 | 근거 |
|---|---|---|
| 하루 전체 업로드 | 150건 | 150건 × 쓰기 4 = 600 |
| 하루 전체 문제 신고 | 100건 | 100건 × 쓰기 2 = 200 |
| IP별 하루 업로드 | 5건 | 한 곳이 하루 한도를 독차지하지 못하게 합니다 |
| IP별 하루 문제 신고 | 5건 | 같은 이유입니다 |
| 저장 스킨 수 | 500개 | 숨김 스킨도 셉니다 |
| 저장 바이트 | 900MiB | KV 저장 1GB 안에서 메타와 목록 몫을 남깁니다 |
| 스킨 파일 | 16MB(16MiB) | KV 값 상한 25MiB 안 |
| 미리보기 | 512KB | |
| 진단 정보 | 64KB | 신고 1건 기준 |
| 하루 신고 저장량 | 512KB | 90일 보관이면 최대 45MiB입니다 |

KV 쓰기 1,000/일은 업로드, 문제 신고, 통계 Cron이 함께 씁니다. 업로드와 문제 신고 한도를 다 채우면 600 + 200 = 800이고, 통계 Cron이 하루 2건(보정이 생기면 +스킨 수)을 쓰며, 남는 약 198건을 삭제·신고·재생성·해결 처리에 씁니다. 업로드 상한을 200건에서 150건으로 낮춘 이유입니다.

저장량 상한은 스킨 900MiB와 신고 45MiB를 더해 945MiB(약 991MB)입니다. KV 저장 1GB를 10억 바이트로 보아도 그 안에 듭니다. 진단 정보는 보통 수 KB라 건수 상한 100건이 먼저 걸립니다. 64KB에 가까운 신고만 이어지면 하루 8건째에서 용량 상한이 먼저 걸립니다.

### 3.3 D1 사용량

D1 무료 플랜 기준(Cloudflare 문서, 확인 필요: 배포 전 대시보드의 한도 표시): 쓰기 행 10만/일, 읽기 행 500만/일, 저장 5GB.

| 동작 | 쓰기 행 | 읽기 행 |
|---|---|---|
| 스킨 파일 1회 받기 | 1~2 (그날 첫 건은 행 추가, 이후는 `n` 갱신) | 0~1 |
| 통계 Cron 1회 | 0 | `downloads` 전체 행 수 |

- 스킨 파일 받기마다 D1에 쓰므로 하루 쓰기 행은 하루 받기 수 이하입니다. Workers 무료 플랜 요청 상한이 10만/일이라 D1 쓰기 한도 10만/일을 넘지 못합니다
- `downloads`는 `WITHOUT ROWID`로 만들어 기본키 인덱스가 따로 쓰이지 않게 했습니다
- 행 수는 하루에 스킨 수까지 늘어납니다. 500개 스킨이 매일 받혀도 연 18만 행이고 저장량은 수 MB입니다

## 4. 배포 절차

배포하는 사람이 Cloudflare 계정(무료, 카드 등록 불필요)으로 한 번 합니다. 이 폴더에서 실행합니다.

1. 의존성을 설치합니다: `npm ci`
2. 로그인합니다: `npx wrangler login`
3. KV 이름 공간을 만듭니다: `npx wrangler kv namespace create STORE`
4. 출력된 `id`를 `wrangler.toml`의 `REPLACE_WITH_KV_NAMESPACE_ID` 자리에 넣습니다
5. `wrangler.toml`의 `MIN_APP_VERSION`을 커뮤니티 상점을 지원하는 첫 앱 버전으로 맞춥니다
6. 커뮤니티 서명 비밀키를 넣습니다: `npx wrangler secret put COMMUNITY_SIGNING_KEY < ~/.config/sessionpet/community-signing.key`
7. 관리자 토큰을 넣습니다(16자 이상 임의 문자열): `openssl rand -base64 32 | npx wrangler secret put ADMIN_TOKEN`
8. 문제 신고를 Slack으로 받으려면 Incoming Webhook 주소를 넣습니다(선택): `npx wrangler secret put SLACK_WEBHOOK_URL`. 넣지 않으면 알림 없이 접수만 합니다
9. 배포합니다: `npx wrangler deploy`
10. 출력된 `https://sessionpet-community-store.<계정 하위 도메인>.workers.dev/`를 앱의 커뮤니티 목록 주소로 씁니다

통계(`/stats`)를 쓰려면 9번 배포 전에 D1을 만들고 마이그레이션을 실행합니다.

1. D1 데이터베이스를 만듭니다: `npx wrangler d1 create sessionpet-community-stats`
2. 출력된 `database_id`를 `wrangler.toml`의 `REPLACE_WITH_D1_DATABASE_ID` 자리에 넣습니다
3. 원격 D1에 테이블을 만듭니다: `npx wrangler d1 execute sessionpet-community-stats --remote --file=migrations/0001_downloads.sql`
4. 테이블을 확인합니다: `npx wrangler d1 execute sessionpet-community-stats --remote --command "SELECT name FROM sqlite_master WHERE type='table'"`
5. 로컬 시험용 D1에도 만듭니다: `npx wrangler d1 execute sessionpet-community-stats --local --file=migrations/0001_downloads.sql`

사용 통계(`/event`, `/admin/usage`)는 아래를 추가로 합니다. Analytics Engine 바인딩(`EVENTS`, 데이터셋 `sessionpet_events`)은 `wrangler.toml`에 이미 있고 `npx wrangler deploy`가 만듭니다.

1. 원격 D1에 `usage_daily`를 만듭니다: `npx wrangler d1 execute sessionpet-community-stats --remote --file=migrations/0002_usage_daily.sql`
2. 로컬 시험용 D1에도 만듭니다: `npx wrangler d1 execute sessionpet-community-stats --local --file=migrations/0002_usage_daily.sql`
3. Cloudflare 계정 ID를 넣습니다: `npx wrangler secret put CF_ACCOUNT_ID`
4. 일 집계용 API 토큰을 넣습니다: `npx wrangler secret put ANALYTICS_API_TOKEN`. 대시보드 My Profile > API Tokens에서 권한 Account > Account Analytics > Read 하나만 준 토큰을 만듭니다
5. 배포합니다: `npx wrangler deploy`
6. 확인합니다: 앱 시험 진입점이나 `curl -X POST -d '{...}' https://<주소>/event`가 204를 주고, 다음 Cron 뒤 `curl -H "Authorization: Bearer $ADMIN_TOKEN" "https://<주소>/admin/usage?days=28"`에 행이 나옵니다

3~4번 비밀값이 없으면 이벤트는 받아 저장하지만 일 집계는 건너뜁니다. 4번 토큰 권한 이름과 Analytics Engine 요청당 쓰기 건수 한도는 배포 전 Cloudflare 문서로 확인이 필요합니다(확인 필요).

`wrangler.toml`의 `[triggers] crons`는 `npx wrangler deploy`가 함께 등록합니다(하루 1회, UTC 03:17). 등록 확인은 두 가지입니다.

- 대시보드 Workers & Pages > `sessionpet-community-store` > Settings > Trigger Events의 Cron Triggers에 `17 3 * * *`가 있는지 봅니다
- 배포 출력 끝에 `schedule: 17 3 * * *`가 나오는지 봅니다. 다시 등록하려면 `npx wrangler triggers deploy`입니다

배포 직후에는 `stats:latest`가 없어 `/stats`가 빈 `official`·`community`를 돌려줍니다. 첫 Cron 실행(다음 UTC 03:17) 뒤부터 값이 채워집니다. 계산만 미리 보려면 로컬에서 `npx wrangler dev --local --test-scheduled`로 띄우고 `curl "http://127.0.0.1:8787/__scheduled?cron=17+3+*+*+*"`를 부릅니다. 이때 쓰기는 로컬 KV에만 갑니다.

D1 바인딩이 없으면 커뮤니티 내려받기를 세지 않고 `/stats`의 `community`가 `{}`입니다. 바인딩만 넣고 3번을 빠뜨리면 계수는 로그만 남기고 실패하며 통계는 직전 `community` 값을 유지합니다.

`COMMUNITY_SIGNING_KEY`는 Ed25519 32바이트 시드의 base64입니다(CryptoKit `Curve25519.Signing.PrivateKey.rawRepresentation`). 공개키는 `community-signing.pub`이고 앱에 넣습니다. 비밀키는 저장소·로그·채팅에 남기지 않습니다.

배포 직후에는 저장된 목록이 없습니다. 이때 `/index.json`은 `skins`가 빈 목록(`publishedAt`은 `1970-01-01T00:00:00Z` 고정)을 200으로 주고, `/index.json.sig`는 그 본문의 서명을 줍니다. 빈 목록은 KV에 쓰지 않고 요청 때 만들어 서명합니다. 첫 업로드 또는 `/admin/rebuild` 뒤부터 저장된 목록을 줍니다.

```bash
curl -X POST -H "Authorization: Bearer $ADMIN_TOKEN" https://<주소>/admin/rebuild
```

커뮤니티 글·답글은 아래를 추가로 합니다.

1. 원격 D1에 게시판 테이블을 만듭니다: `npx wrangler d1 execute sessionpet-community-stats --remote --file=migrations/0003_board.sql`
2. 테이블을 확인합니다: `npx wrangler d1 execute sessionpet-community-stats --remote --command "SELECT name FROM sqlite_master WHERE name LIKE 'board_%'"`
3. 배포합니다: `npx wrangler deploy`
4. 확인합니다: `curl https://<주소>/board/tags`가 `defaults`를 주고, `curl https://<주소>/board/posts`가 `{"posts":[],"nextCursor":null}`을 줍니다
5. Cloudflare 대시보드의 Rate Limiting 규칙에 `/board/*` 읽기(GET) 요청을 IP당 분당 120건으로 제한하는 규칙을 추가하길 권장합니다(대시보드에서 직접 설정하며, 값은 배포 뒤 사용량을 보고 조정합니다)

이미지는 R2 없이 KV에 둡니다. KV 무료 등급은 하루 쓰기 1,000건이므로 하루 이미지 업로드를 전체 600장으로 제한하고, 넘으면 429 "오늘 이미지 업로드 한도"를 줍니다(`BOARD_LIMITS.imageUploadsDaily`).

신고가 쌓인 글은 `tools/board.sh`로 봅니다. 토큰은 `ADMIN_TOKEN` 환경변수, 없으면 `~/.config/sessionpet/community-admin-token` 파일에서 읽습니다.

```bash
export SESSIONPET_ADMIN_URL=https://<주소>/
tools/board.sh reported 20
tools/board.sh hide post <id>
tools/board.sh show reply <id>
tools/board.sh delete post <id>
tools/board.sh status <글 id> done
tools/board.sh status <글 id> clear
tools/board.sh reply <글 id> '다음 버전에 반영했습니다'
```

"반영됨" 표시와 운영자 답글(`status`·`official` 열)은 배포 전에 `npx wrangler d1 execute sessionpet-community-stats --remote --file=migrations/0008_board_status.sql`을 한 번 실행합니다. `ALTER TABLE ADD COLUMN`이라 두 번 실행하면 실패합니다. 실행 뒤 `npx wrangler d1 execute sessionpet-community-stats --remote --command "SELECT name FROM pragma_table_info('board_posts') WHERE name = 'status' UNION ALL SELECT name FROM pragma_table_info('board_replies') WHERE name = 'official'"`가 두 행을 주는지 확인합니다. 열 없이 배포하면 글 목록·상세가 500입니다.

### 4.1 문제 신고 확인

저장소의 `tools/problems.sh`로 목록, 상세, 해결 처리를 합니다. 토큰은 환경변수로만 넘기고 파일이나 셸 기록에 남기지 않습니다.

```bash
export SESSIONPET_ADMIN_URL=https://<주소>/
read -rs ADMIN_TOKEN && export ADMIN_TOKEN
tools/problems.sh list 20
tools/problems.sh show <id>
tools/problems.sh resolve <id>
```

## 5. 로컬 시험

`.dev.vars`에 시험 전용 키를 넣고 띄웁니다. 실제 커뮤니티 키를 넣지 않습니다. `.dev.vars`는 커밋하지 않습니다.

```bash
cat > .dev.vars <<EOF
COMMUNITY_SIGNING_KEY=<시험용 32바이트 시드 base64>
ADMIN_TOKEN=<시험용 16자 이상 문자열>
SLACK_WEBHOOK_URL=http://127.0.0.1:<가짜 수신기 포트>/
EOF
npx wrangler dev --local
npm run typecheck
npm test
```

게시판 시험(`test/board.test.ts`)은 Node 24의 `node:sqlite`로 `migrations/0003_board.sql`~`0008_board_status.sql`(0006 제외)을 메모리 DB에 만들고 KV는 Map으로 대신합니다. 로컬 `wrangler dev --local`로 볼 때는 먼저 `npx wrangler d1 execute sessionpet-community-stats --local --file=migrations/0003_board.sql`을 실행합니다.

Slack 알림은 실제 웹훅 대신 로컬 가짜 수신기로 확인합니다. 받은 본문을 출력하는 한 줄 서버 예입니다.

```bash
node -e 'require("http").createServer((q,s)=>{let b="";q.on("data",d=>b+=d);q.on("end",()=>{console.log(b);s.end("ok")})}).listen(8799,"127.0.0.1")'
```

## 6. 한계

- 게시판 작성 키는 앱이 만든 임의 값이라 키를 새로 만들면 설치 한도를 새로 받습니다. IP 하루 한도와 전체 하루 한도가 마지막 방어선입니다
- 게시판 이미지 하루·누적 용량 검사는 확인 뒤 쓰는 순서라 거의 같은 때 들어온 업로드가 겹치면 이미지 1~2건만큼 넘을 수 있습니다. 글·답글·신고 개수 한도는 한 SQL 문 안에서 세고 넣어 겹쳐도 넘지 않습니다
- 게시판 글을 쓴 사람이 직접 지우는 기능은 없습니다. 지우기는 관리자 `delete`뿐입니다

- 사용 통계의 `installId`는 앱이 만든 임의 UUID라 서버가 진짜 설치인지 가릴 수 없습니다. 임의 UUID를 보내면 설치 수가 부풀 수 있고, 하루 집계 행은 500개까지만 씁니다
- Analytics Engine은 표본 추출이 있어 이벤트 수는 `_sample_interval` 합계로 보정하지만 설치 수(`COUNT(DISTINCT)`)는 보정하지 못합니다. 설치 규모가 작으면 표본 추출은 일어나지 않습니다

- 공식 통계는 GitHub 인증 없는 호출이라 IP당 시간당 60회 한도를 Workers 공용 출구 IP와 나눠 씁니다. 하루 1회 호출이 한도에 걸리면 그날은 직전 공식 숫자가 유지되고 `week` 기준 스냅샷도 하루 비게 됩니다
- 자산 재업로드 보정은 다음 Cron 시점에 이전 스냅샷보다 줄어 있을 때만 작동합니다. 재업로드한 자산이 하루 안에 이전 누적 이상으로 올라가면 감소를 알아채지 못합니다
- 삭제한 커뮤니티 스킨의 `downloads` 행은 남아 `/stats`의 `community`에 id가 계속 나옵니다. 앱은 목록에 없는 id를 무시해야 합니다

- KV는 원자적 갱신이 없습니다. 업로드·삭제·숨김은 `index` 키 하나를 읽고 고쳐 씁니다. 거의 같은 때 두 요청이 겹치거나, 60초 안에 다른 지역에서 갱신이 일어나면 한쪽 변경이 목록에서 빠질 수 있습니다. 파일과 `meta:<id>`는 남으므로 `/admin/rebuild`로 복구합니다
- 같은 이유로 하루 업로드 계수와 `count`·`bytes`도 겹친 요청에서 덜 셀 수 있습니다. `/admin/rebuild`가 `count`·`bytes`를 다시 계산합니다
- 이전 앱은 `index.json`과 `index.json.sig`를 따로 받습니다. KV 엣지 캐시가 두 요청에 다른 버전을 주면(올리기·내리기 직후 약 60초) 서명 검증이 실패할 수 있고, 다시 받으면 맞습니다. 새 앱은 `index.json`의 `X-SessionPet-Signature` 헤더로 검증하므로 이 불일치가 없습니다
- 이미지 항목은 압축을 풀지 않습니다. 압축률과 합계 검사는 zip 헤더 값을 씁니다. 실제 크기와 이미지 디코딩은 앱이 설치할 때 다시 검사합니다
- CPU 10ms 상한 안에서 16MB 업로드(본문 파싱과 SHA-256 두 번)가 끝나는지는 로컬에서 확인할 수 없습니다. 배포 뒤 큰 파일로 실측이 필요합니다. 넘으면 Cloudflare가 1102 오류를 돌려줍니다
- IP 기준 상한은 IP를 바꾸면 피할 수 있습니다. 전체 하루 업로드 150건, 신고 100건 상한이 마지막 방어선입니다
- 신고 계수도 KV라 다른 지역에서 거의 같은 때 들어온 신고는 덜 셀 수 있습니다. 같은 지역에서 1초 안에 이어진 신고는 계수 키 쓰기가 초당 1회로 막혀 1.1초 뒤 다시 쓰고, 그래도 막히면 503 `busy`입니다
- 신고 목록 조회는 저장된 신고 키를 전부 읽어 최신순으로 자릅니다. 90일 최대 9,000건이면 조회 한 번에 KV 목록 9회를 씁니다
- 서버는 받은 내용을 다시 가리지 않습니다. 사용자가 `note`나 `contact`에 직접 적은 개인정보는 그대로 저장됩니다
- 신고는 IP 3곳이면 누구나 스킨을 숨길 수 있습니다. 숨김은 관리자가 `meta:<id>`를 고치거나 다시 올려야 풀립니다
- 공식 상점과 달리 올린 사람의 신원을 확인하지 않습니다. `author`는 스스로 적은 닉네임입니다
