# 메이플어스 자동화 툴 — 작업 재개 문서 (AGENT.md)

이 문서는 **새 PC(피시방)에서 처음 시작하는 AI 에이전트/사람**이 바로 이어서 작업할 수 있게 하기 위한 것이다.
PC가 초기화돼도 이 저장소만 있으면 전부 복구된다.

---

## 1. 무엇인가
- 메이플어스(MapleStory Worlds, 프로세스 `msw.exe`, Unity)용 **화면인식 + 키 입력** 자동화 툴
- **메모리 읽기 없음** (ReadProcessMemory 등 사용 금지 — 요구사항)
- C# WinForms 단일 exe, `csc.exe`로 컴파일 (NuGet/Visual Studio 불필요)
- 판매/사용 대상: 판매자 1명 + 고객 1명

## 2. 저장소
- GitHub: `https://github.com/dododo13579123-dot/maple-dist`
- 피드(배포): `release/MapleusTool.exe`, `release/MapleusTool.json`
- 소스/도구: `dev/` (이 폴더)
- 현재 버전: **1.2.8** (소스 상수 `AppVersion`)

## 3. 새 PC에서 복구 (1분)
```powershell
powershell -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/dev/setup-dev.ps1 | iex"
```
- `%USERPROFILE%\Desktop\maple-dist\release\` 에 소스/도구 복원
- `csc`로 빌드 → `%LOCALAPPDATA%\MapleusMacro\` 에 설치/실행
- 옵션: `& setup-dev.ps1 -Target D:\work\maple -NoInstall`

## 4. 빌드 / 배포
```powershell
cd $env:USERPROFILE\Desktop\maple-dist\release
powershell -ExecutionPolicy Bypass -File .\make-patch.ps1
```
- `AppVersion` 자동 +0.0.1 → 빌드 → 바탕화면 `maple-patch-<버전>\` 에 `MapleusTool.exe` + `MapleusTool.json` 생성
- 업로드: https://github.com/dododo13579123-dot/maple-dist/upload/main/release 에 두 파일 드래그 → 커밋
- 고객은 시작 시 + 3시간마다 자동 확인 → 자동 교체/재시작 (SHA-256 검증)

### 업로드 함정 (겪은 것)
- 같은 경로에 덮어쓸 때 **이전 파일이 커밋되는 경우가 있음** → `/delete/main/release/MapleusTool.exe` 로 삭제 커밋 후 업로드하면 확실
- `raw.githubusercontent.com` 은 CDN 캐시가 있어 방금 올린 버전이 몇 분 늦게 보임 → **앱은 `api.github.com` contents API를 1순위로 사용**하도록 되어 있음(코드 참고)

## 5. 설치 위치 / 파일
```
%LOCALAPPDATA%\MapleusMacro\
  MapleusTool.exe     실행 파일
  ocr.ps1             거탐 OCR (Windows.Media.Ocr)
  사용법.txt           사용 설명서
  supabase.txt        학습 수집 설정 (url/key/bucket)
  supabase_setup.txt  Supabase 설정 안내
  learn.cfg           enabled=0|1, id=<익명ID>
  vision.json         HP/대상 영역 등 설정
  macros\<맵>\slot1~5.txt   녹화 매크로
  templates\*.bmp     템플릿 (rune_panel, arrow_*, gather, char, mob ...)
  templates\auto\     자동 캡처본
  mapleus.log         지원용 로그
```

## 6. 기능 / 단축키
| 키 | 동작 |
|---|---|
| F3 / F4 | 채집 시작 / 정지 |
| F5 / F6 | 사냥 시작 / 정지 |
| F7 / F8 | 녹화 시작(빈 슬롯 자동) / 녹화 정지 |
| F9 / F10 | 재생 시작 / 재생 정지 |
| F11 / F12 | 룬·거탐 자동 해제 시작 / 정지 |

탭: 사냥 · 채집 · 맵 슬롯 · 룬/거탐 · 인식 · 업데이트 · 로그

## 7. 핵심 구현 메모
- 캡처: `PrintWindow(hwnd, dc, 2)` → 실패/검정이면 `CopyFromScreen` (게임이 앞일 때)
- 템플릿 매칭: 그레이스케일 SAD, coarse→fine (`MatchTemplate`)
- 키 입력: `SendInput` + 가상키 + **확장키 플래그**(화살표 필수) — `ScanKey`
- 단축키: 상시 `WH_KEYBOARD_LL` 훅(`HotkeyCallback`) + `GetAsyncKeyState` 백업 → 짧은 탭도 인식
- 녹화: LL 훅에서 **주입(injected) 키는 무시**(재생 키 재녹화 방지), F3~F12 제외
- 재생: 게임이 포그라운드일 때만. 재생 시작 시 게임으로 포커스 자동 전환
- 채집: 대상 템플릿 + 캐릭터 인식으로 접근/채집, 없으면 좌우 패트롤
- 룬: 룬 오브젝트로 이동 → 상호작용 키 → 화살표 패널 해제 → 이동 시간만큼 역주행 복귀
- 거탐: 영역 캡처 → `ocr.ps1` → 유니코드 SendInput
- 학습 수집: 해제 성공 시 패널 자동 저장(`templates\auto`) → 동의 시 Supabase Storage 업로드

## 8. Supabase (학습 수집)
- 프로젝트 URL: `https://mtdccmdfgvdsnpcglonb.supabase.co`
- 버킷: `captures` (비공개), 정책: INSERT 허용(public, `bucket_id='captures'`)
- 키: **publishable** 키만 사용 (`supabase.txt`). `service_role`/secret 금지
- 업로드 경로: `captures/<익명ID>/<tag>_<time>.bmp`
- `x-upsert` 헤더를 쓰면 RLS 403 → **쓰지 말 것** (파일명이 매번 달라 충돌 없음)

## 9. 알려진 함정 (중요)
- PowerShell 5.1은 **BOM 없는 UTF-8 .ps1의 한글을 깨뜨린다** → 스크립트는 영문 메시지로, 한글은 .txt/.cs(UTF-8 BOM)로
- `.cs`는 UTF-8 **BOM**으로 저장, 컴파일은 `/codepage:65001`
- 소스를 문자열 치환으로 패치할 때 한글 리터럴이 깨질 수 있음 → `edit` 도구나 UTF-8 파일 경유 권장
- `browse.upload`는 `%TEMP%` 아래 파일만 허용 → 배포 파일은 TEMP로 복사 후 업로드
- GitHub 업로드 후 검증은 `api.github.com/.../contents/...` 로 크기/버전 확인 (raw는 캐시 지연)

## 10. 남은 작업 (TODO)
1. 판매용 설치 파일(`메이플어스 매크로 설치.exe`) payload.zip 에 `supabase.txt`/`supabase_setup.txt` 포함 (현재 미포함)
2. 자동 캡처본을 로컬 매칭에도 활용(자기학습 평균 템플릿)
3. 룬 이동 복귀는 좌표가 아닌 "이동 시간" 기반 → 오차 보정 옵션
4. 채집 오브젝트가 미니맵에만 있는 경우는 인식 불가(화면 기준)

## 11. 이어서 말할 때
새 세션에서 이렇게 말하면 된다:
> "maple-dist 저장소 dev/ 폴더 보고 이어서 작업해줘. AGENT.md 읽어."
