#!/bin/bash
# VMShare 모의 시험 — 실제 VM·실제 홈 폴더를 건드리지 않습니다 (가짜 vmrun + 임시 HOME 사용)
# 실행:  bash tests/run_tests.sh > 결과.txt 2>&1   (파이프 대신 파일로 받기 — 남은 시험 프로세스가 파이프를 붙잡으면 명령이 끝나지 않음)
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S="$ROOT/src/vmshare.sh"
MOCK="$ROOT/tests/mock_vmrun.sh"
T="${TMPDIR:-/tmp}/vmshare-test.$$"
rm -rf "$T"; mkdir -p "$T/mock/locks" "$T/vm" "$T/home"
trap 'pkill -f "sleep 6061" 2>/dev/null; rm -rf "$T"' EXIT

export HOME="$T/home" ZDOTDIR="$T/home" MOCK_ROOT="$T/mock" LANG= LC_ALL=
export MOCK_VMX="$T/vm/Test VM.vmwarevm/Test VM.vmx"
export MOCK_VP='fake-vm!$pw' MOCK_GU='testuser' MOCK_GP='fake-win!@$pw'
export VMSHARE_GUEST_PW="$MOCK_GP" VMSHARE_VM_PW="$MOCK_VP" VMSHARE_CONFIG="$T/config"
export VMSHARE_TEST=1      # 키체인 대신 위 환경변수 암호 사용, 알림 끔
mkdir -p "$MOCK_ROOT/C/Users/testuser"
cat > "$T/config" <<CFG
VMRUN='$MOCK'
VMX='$MOCK_VMX'
GUEST_USER='testuser'
GUEST_ROOT='C:\\Users\\testuser\\VMShare'
INTERVAL=1
STABLE_SECS=1
CFG
cp "$T/config" "$T/config.bak"
G="$MOCK_ROOT/C/Users/testuser/VMShare"; MAC="$HOME/VMShare"
OUTM="$MAC/윈도우로 보내기"; INM="$MAC/윈도우에서 온 파일"; SENTM="$MAC/보낸 파일 보관함"; ST="$MAC/.vmshare"
OUTG="$G/맥으로 보내기"; ING="$G/맥에서 온 파일"; SENTG="$G/보낸 파일 보관함"
GWI="$G/.vmshare-work/in"; GWO="$G/.vmshare-work/out"
LOGF="$HOME/Library/Logs/VMShare.log"
pass=0 fail=0
perm()  { stat -f %Lp "$1"; }
check() { if eval "$2"; then echo "  ✔ $1"; pass=$((pass+1)); else echo "  ✖ $1"; fail=$((fail+1)); fi; }
run()   { VMSHARE_LOOPS=$1 zsh -f "$S"; }
empty() { [[ -z "$(ls -A "$1" 2>/dev/null)" ]]; }               # 폴더가 비었거나 없으면 참
in_box() { ls "$1"/*/"$2" >/dev/null 2>&1; }                    # 보관함(시각 폴더) 안에 그 이름이 있으면 참
hung()  { pgrep -f "sleep 6061" >/dev/null; }                   # 가짜 vmrun이 멈춘 채 남아 있으면 참
within() {   # 초 명령... → 0: 제때 끝남 / 1: 너무 오래 걸려 시험이 강제로 끝냄
  local s=$1 p i; shift
  "$@" & p=$!
  for (( i = 0; i < s * 10; i++ )); do kill -0 $p 2>/dev/null || { wait $p; return 0; }; sleep 0.1; done
  kill $p 2>/dev/null; sleep 1; kill -9 $p 2>/dev/null   # TERM도 무시하고 멈춰 있으면 강제로
  wait $p 2>/dev/null; return 1
}

echo "[1] 첫 실행 — 폴더 생성·권한"
run 1
check "Windows 폴더 생성 (보내기·받기·보관함·작업 폴더)" '[[ -d "$OUTG" && -d "$ING" && -d "$SENTG" && -d "$GWI" && -d "$GWO" ]]'
check "맥 VMShare 권한 700" '[[ $(perm "$MAC") == 700 && $(perm "$ST") == 700 ]]'
check "로그 권한 600" '[[ $(perm "$LOGF") == 600 ]]'
run 1 2>"$T/err1"
check "다시 실행해도 오류 출력 없음" '[[ ! -s "$T/err1" ]]'

echo "[2] 맥 → Windows: 파일·폴더·이름 정리·충돌·보관함"
mkdir -p "$OUTM/자료모음/sub"
echo hello > "$OUTM/보고서.hwp"; echo old > "$ING/보고서.hwp"
echo n1 > "$OUTM/자료모음/sub/x.txt"; echo dot > "$OUTM/자료모음/.env"; echo ds > "$OUTM/자료모음/.DS_Store"
echo c1 > "$OUTM/자료모음/a:b.txt"; echo c2 > "$OUTM/자료모음/a?b.txt"
echo con > "$OUTM/con.txt"; echo lk > "$OUTM/~\$lock.docx"
mkdir -p "$OUTM/링크폴더"; echo r > "$OUTM/링크폴더/real.txt"; ln -s /etc/passwd "$OUTM/링크폴더/link"
sleep 2; run 1
check "한 번 본 상태로는 보내지 않음 (H2: 두 번 연속 같아야 보냄)" '[[ -f "$OUTM/보고서.hwp" && ! -e "$ING/보고서 (2).hwp" ]]'
run 2
check "보고서 (2).hwp 로 도착, 기존 파일 보존" '[[ $(cat "$ING/보고서 (2).hwp") == hello && $(cat "$ING/보고서.hwp") == old ]]'
check "폴더 통째로 도착 (.env 포함, .DS_Store 제외)" '[[ -f "$ING/자료모음/sub/x.txt" && -f "$ING/자료모음/.env" && ! -e "$ING/자료모음/.DS_Store" ]]'
check "정리 후 같은 이름 충돌 → 둘 다 보존" '[[ -f "$ING/자료모음/a_b.txt" && -f "$ING/자료모음/a_b (2).txt" ]]'
check "예약어 con → _con.txt" '[[ -f "$ING/_con.txt" ]]'
check "보낸 원본은 지우지 않고 맥 보관함으로" '[[ ! -e "$OUTM/보고서.hwp" && ! -e "$OUTM/자료모음" ]] && in_box "$SENTM" 보고서.hwp && in_box "$SENTM" 자료모음'
check "임시 파일(~\$)은 그대로" '[[ -e "$OUTM/~\$lock.docx" ]]'
check "링크가 든 폴더는 보내지 않고 그대로" '[[ -L "$OUTM/링크폴더/link" && ! -e "$ING/링크폴더" ]]'
check "Windows 작업 폴더는 비어 있음" 'empty "$GWI"'

echo "[3] 맥 → Windows: 전송 중 내용 손상 시 원본 보존"
echo important > "$OUTM/중요.txt"; sleep 2
MOCK_CORRUPT_PUSH=1 run 2
check "손상 감지 → 맥 원본 유지" '[[ $(cat "$OUTM/중요.txt") == important ]]'
check "받는 폴더에 손상된 사본 없음, 작업 폴더도 정리" '[[ ! -e "$ING/중요.txt" ]] && empty "$GWI"'
check "로그에 검증 실패 기록" 'grep -q "검증 실패" "$LOGF"'
rm -f "$OUTM/중요.txt"

echo "[4] Windows → 맥: 파일·평평한 폴더·하위 폴더 거부·열린 파일(H3)"
echo s1 > "$OUTG/가계부.xlsx"
mkdir -p "$OUTG/공유자료"; echo a > "$OUTG/공유자료/a.txt"; echo b > "$OUTG/공유자료/b.txt"; echo t > "$OUTG/공유자료/Thumbs.db"
mkdir -p "$OUTG/깊은폴더/하위"; echo z > "$OUTG/깊은폴더/하위/z.txt"
echo L > "$OUTG/열린파일.pdf"; touch "$MOCK_ROOT/locks/열린파일.pdf"
mkdir -p "$OUTG/작업중폴더"; echo q > "$OUTG/작업중폴더/q.docx"; touch "$MOCK_ROOT/locks/q.docx"
echo dl > "$OUTG/받는중.crdownload"
echo w > "$OUTG/weird [1] (x) \$HOME *.txt"
run 3
check "파일 도착, Windows 원본은 지우지 않고 보관함으로" '[[ $(cat "$INM/가계부.xlsx") == s1 && ! -e "$OUTG/가계부.xlsx" ]] && in_box "$SENTG" 가계부.xlsx'
check "평평한 폴더 도착 (Thumbs.db 제외), 원본 폴더는 보관함으로" '[[ -f "$INM/공유자료/a.txt" && -f "$INM/공유자료/b.txt" && ! -e "$INM/공유자료/Thumbs.db" && ! -e "$OUTG/공유자료" ]] && in_box "$SENTG" 공유자료'
check "하위 폴더 있는 폴더는 받지 않고 Windows에 그대로" '[[ -f "$OUTG/깊은폴더/하위/z.txt" && ! -e "$INM/깊은폴더" ]]'
# 실제 VM에서 확인: 엑셀로 연 파일도 '옮기기'는 됨 → 작업 폴더로 잠기지만, 닫힐 때까지 받지 않아야 함
check "열린 파일은 맥으로 받지 않고 작업 폴더에서 기다림 (덜 된 판을 받지 않음)" '[[ ! -e "$INM/열린파일.pdf" ]] && ls "$GWO"/*/열린파일.pdf >/dev/null 2>&1 && grep -q "Windows에서 아직 열려 있어 기다림" "$LOGF"'
check "열린 파일이 든 폴더도 그대로 (H3)" '[[ -f "$OUTG/작업중폴더/q.docx" && ! -e "$INM/작업중폴더" ]]'
check "특수문자 이름 정상 처리" '[[ -f "$INM/weird [1] (x) \$HOME *.txt" ]]'
check "받는 중(.crdownload)은 건드리지 않음" '[[ -f "$OUTG/받는중.crdownload" ]]'
check "받은 파일 권한 600" '[[ $(perm "$INM/가계부.xlsx") == 600 ]]'
check "작업 폴더에는 기다리는 열린 파일만, 완료 표시는 남지 않음" '[[ $(ls "$GWO" | wc -l | tr -d " ") == 1 ]] && empty "$ST/incoming" && empty "$ST/delivered"'
# 엑셀·워드가 문서를 열면 같은 폴더에 '~$이름' 소유 파일이 생김 → 그 문서는 잠그지도 않음
echo dx > "$OUTG/회의록.docx"; echo owner > "$OUTG/~\$회의록.docx"
run 3
check "엑셀·워드 소유 파일(~\$)이 있으면 그 문서는 잠그지 않고 그대로" '[[ -f "$OUTG/회의록.docx" && ! -e "$INM/회의록.docx" ]] && ! ls "$GWO"/*/회의록.docx >/dev/null 2>&1'
rm "$MOCK_ROOT/locks/열린파일.pdf" "$MOCK_ROOT/locks/q.docx" "$OUTG/~\$회의록.docx"; sleep 3; run 3
check "닫힌 뒤 다시 시도해 도착 (파일·폴더·문서), 원본은 보관함" '[[ -f "$INM/열린파일.pdf" && -f "$INM/작업중폴더/q.docx" && -f "$INM/회의록.docx" && ! -e "$OUTG/작업중폴더" && ! -e "$OUTG/회의록.docx" ]] && empty "$GWO" && in_box "$SENTG" 열린파일.pdf'

echo "[5] 악성 이름(경로 탈출) 공격"
export MOCK_EXTRA_NAMES=$'../../../../home/evil.txt\n..\nsub/../../x\n..\\..\\y'
echo ok > "$OUTG/정상.txt"
run 3
unset MOCK_EXTRA_NAMES
check "맥 바깥에 아무것도 안 생김" '[[ ! -e "$HOME/evil.txt" && ! -e "$T/home/evil.txt" && ! -e "/home/evil.txt" ]]'
check "정상 파일은 그대로 처리" '[[ -f "$INM/정상.txt" ]]'
check "로그에 위험 이름 건너뜀 기록" 'grep -q "안전하지 않은 이름" "$LOGF"'

echo "[6] 맥 쪽 복구: 중간에 멈췄던 받기"
mkdir -p "$ST/incoming/100-1-1" "$ST/incoming/100-1-2" "$ST/incoming/내폴더"
echo done > "$ST/incoming/100-1-1/복구될파일.txt"; : > "$ST/incoming/100-1-1/.complete"
echo half > "$ST/incoming/100-1-2/반쪽파일.txt"
echo mine > "$ST/incoming/내폴더/x"
run 1
check "완료 표시 있는 것은 받는 폴더로 복구" '[[ $(cat "$INM/복구될파일.txt") == done ]]'
check "완료 표시 없는 반쪽 사본은 삭제" '[[ ! -e "$INM/반쪽파일.txt" && ! -e "$ST/incoming/100-1-2" ]]'
check "id 형식이 아닌 것은 건드리지 않음" '[[ -f "$ST/incoming/내폴더/x" ]]'
check "짝 없는 완료 표시는 정리" 'empty "$ST/delivered"'
rm -rf "$ST/incoming/내폴더"

echo "[7] 저장 공간 부족 시 받기 멈춤"
echo big > "$OUTG/큰파일.bin"
echo 'MIN_FREE_MB=9999999' >> "$T/config"; run 3; cp "$T/config.bak" "$T/config"
check "공간 부족 → 잠그지 않고 Windows에 유지" '[[ -f "$OUTG/큰파일.bin" && ! -e "$INM/큰파일.bin" ]] && empty "$GWO"'
rm -f "$OUTG/큰파일.bin"

echo "[8] 암호 틀림 → 한 번만 시도하고 멈춤"
rm -f "$MOCK_ROOT/authfail.log"; echo x > "$OUTM/t1.txt"; sleep 2
VMSHARE_GUEST_PW='wrong' VMSHARE_LOOPS=6 zsh -f "$S"
check "인증 실패 시도 1회" '[[ $(wc -l < "$MOCK_ROOT/authfail.log" | tr -d " ") == 1 ]]'
check "파일은 맥에 그대로" '[[ -f "$OUTM/t1.txt" ]]'
rm -f "$OUTM/t1.txt"

echo "[9] 설정이 위험하면 시작 거부"
echo "MAC_ROOT='/'" >> "$T/config"; VMSHARE_LOOPS=1 zsh -f "$S" 2>/dev/null; cp "$T/config.bak" "$T/config"
check "MAC_ROOT를 루트(/)로 하면 거부" 'grep -q "설정 오류로 중지: MAC_ROOT는 홈 폴더 바로 아래" "$LOGF"'
echo "MAC_ROOT='$HOME/Documents'" >> "$T/config"; VMSHARE_LOOPS=1 zsh -f "$S" 2>/dev/null; cp "$T/config.bak" "$T/config"
check "MAC_ROOT를 문서 폴더로 하면 거부" 'grep -q "설정 오류로 중지: MAC_ROOT로 Documents" "$LOGF"'
echo "GUEST_ROOT='C:\\VMShare'" >> "$T/config"; VMSHARE_LOOPS=1 zsh -f "$S" 2>/dev/null; cp "$T/config.bak" "$T/config"
check "Windows 폴더가 사용자 폴더 밖(C:\\VMShare)이면 거부 (M4)" 'grep -q "설정 오류로 중지: GUEST_ROOT는" "$LOGF"'
echo "GUEST_ROOT='C:\\Users\\Public\\VMShare'" >> "$T/config"; VMSHARE_LOOPS=1 zsh -f "$S" 2>/dev/null; cp "$T/config.bak" "$T/config"
check "모든 계정이 쓰는 C:\\Users\\Public 안이면 거부 (M4)" 'grep -q "설정 오류로 중지: GUEST_ROOT로 공용" "$LOGF"'
echo "MAC_OUT='$T/엉뚱한곳'" >> "$T/config"; run 1; cp "$T/config.bak" "$T/config"
check "하위 폴더 설정(MAC_OUT)은 무시하고 고정 이름 사용" '[[ ! -e "$T/엉뚱한곳" && -d "$OUTM" ]]'

echo "[10] 맥(BSD) 도구 형식"
# BSD 도구는 첫 인자 아닌 것 뒤의 --를 파일 이름으로 읽음 → 'chmod -- 600 파일'처럼 써야 함 (install.sh도 검사)
check "chmod 모드 뒤에 -- 없음" '! grep -nE "chmod [0-7]{3,4} --" "$ROOT"/src/*.sh'
grep_dashdash() { grep -nE "grep( -[a-zA-Z]+)* '[^']*' --" "$ROOT"/src/*.sh; }
check "grep 패턴 뒤에 -- 없음" '! grep_dashdash'

echo "[11] 동시에 두 개 실행하면 두 번째는 바로 끝남 (H4)"
n0=$(grep -c "VMShare 시작" "$LOGF")
VMSHARE_LOOPS=1000 zsh -f "$S" 2>/dev/null & first=$!
for i in $(seq 50); do [[ $(grep -c "VMShare 시작" "$LOGF") -gt $n0 ]] && break; sleep 0.1; done
VMSHARE_LOOPS=1 zsh -f "$S" 2>"$T/err11"
check "두 번째 실행은 '이미 실행 중'으로 끝남" 'grep -q "이미 실행 중" "$T/err11"'
check "두 번째 실행은 아무 작업도 시작하지 않음" '[[ $(grep -c "VMShare 시작" "$LOGF") == $((n0 + 1)) ]]'
kill $first 2>/dev/null; wait $first 2>/dev/null
VMSHARE_LOOPS=1 zsh -f "$S" 2>"$T/err11b"
check "첫 번째가 끝나면 다시 실행할 수 있음" '! grep -q "이미 실행 중" "$T/err11b" && [[ $(grep -c "VMShare 시작" "$LOGF") == $((n0 + 2)) ]]'

echo "[12] ~/.zshenv에 alias·함수가 있어도 안전하게 동작 (실행 환경)"
# -f 없이 실행되면 ~/.zshenv가 읽힘 → 가짜 cmp(검증 늘 성공)와 mv alias(복구 실패)를 심어 봄
cat > "$HOME/.zshenv" <<'ZENV'
alias mv='false'
cmp() { return 0 }
ZENV
echo important2 > "$OUTM/중요2.txt"
mkdir -p "$ST/incoming/998-1-1"; echo r2 > "$ST/incoming/998-1-1/복구2.txt"; : > "$ST/incoming/998-1-1/.complete"
sleep 2
MOCK_CORRUPT_PUSH=1 VMSHARE_LOOPS=2 zsh "$S" 2>/dev/null
rm -f "$HOME/.zshenv"
check "가짜 cmp에 속지 않음 → 손상 감지, 맥 원본 유지" '[[ $(cat "$OUTM/중요2.txt") == important2 && ! -e "$ING/중요2.txt" ]]'
check "mv alias에 속지 않음 → 지난번 받기 복구됨" '[[ $(cat "$INM/복구2.txt" 2>/dev/null) == r2 ]]'
check "LaunchAgent가 zsh -f로 실행 (install.sh)" 'grep -q "<string>-f</string>" "$ROOT/src/install.sh"'
rm -f "$OUTM/중요2.txt"

echo "[13] vmrun이 멈춰도 영원히 기다리지 않음 (시간 제한)"
within 20 env MOCK_HANG_CMDS=list VMSHARE_TEST_TIMEOUT=2 VMSHARE_LOOPS=1 zsh -f "$S"; r13a=$?
check "vmrun list가 멈춰도 제때 끝남" '[[ $r13a == 0 ]]'
check "멈춘 vmrun list가 남지 않음" '! hung'
check "로그에 응답 없음 기록" 'grep -q "응답하지 않습니다" "$LOGF"'
pkill -f "sleep 6061" 2>/dev/null
echo keep13 > "$OUTM/시간초과.txt"; sleep 2
within 25 env MOCK_HANG_CMDS=copyFileFromHostToGuest VMSHARE_TEST_TIMEOUT=2 VMSHARE_LOOPS=2 zsh -f "$S"; r13b=$?
check "보내기가 멈춰도 제때 끝나고 맥 원본 유지" '[[ $r13b == 0 && $(cat "$OUTM/시간초과.txt") == keep13 ]]'
check "로그에 시간 초과 기록" 'grep -q "시간 초과" "$LOGF"'
pkill -f "sleep 6061" 2>/dev/null
# 멈춘 vmrun을 기다리는 중에 프로그램을 끝내면(예: 로그아웃) vmrun도 함께 끝나야 함
env MOCK_HANG_CMDS=copyFileFromHostToGuest VMSHARE_LOOPS=2 zsh -f "$S" & m13=$!
for i in $(seq 80); do hung && break; sleep 0.1; done
kill $m13 2>/dev/null
for i in $(seq 30); do kill -0 $m13 2>/dev/null || break; sleep 0.1; done
check "끝내라는 신호(TERM)를 받으면 3초 안에 끝남" '! kill -0 $m13 2>/dev/null'
kill -9 $m13 2>/dev/null; wait $m13 2>/dev/null; sleep 0.5
check "기다리는 중에 끝내도 vmrun이 남지 않음" '! hung'
pkill -f "sleep 6061" 2>/dev/null; rm -f "$OUTM/시간초과.txt"
run 1   # 위에서 남은 Windows 작업 폴더 정리

echo "[14] 맥에서 열려 있는 파일은 보내지 않음 (H2, lsof)"
echo "쓰는 중" > "$OUTM/열린문서.txt"; sleep 2
sleep 30 < "$OUTM/열린문서.txt" & holder=$!
run 3
check "열려 있는 동안은 보내지 않음" '[[ -f "$OUTM/열린문서.txt" && ! -e "$ING/열린문서.txt" ]]'
kill $holder; wait $holder 2>/dev/null
run 2
check "닫힌 뒤에는 보냄" '[[ ! -e "$OUTM/열린문서.txt" && -f "$ING/열린문서.txt" ]]'

echo "[15] 받는 폴더에는 완성된 것만 (M1)"
mkdir -p "$ING/자료"; echo mine > "$ING/자료/내파일.txt"
mkdir -p "$OUTM/자료"; echo m1 > "$OUTM/자료/m1.txt"; sleep 2
MOCK_CORRUPT_PUSH=1 run 2
check "보내기가 실패해도 받는 폴더의 같은 이름 사용자 폴더는 그대로" '[[ $(cat "$ING/자료/내파일.txt") == mine && ! -e "$ING/자료/m1.txt" && ! -e "$ING/자료 (2)" && -f "$OUTM/자료/m1.txt" ]]'
check "실패한 사본은 Windows 작업 폴더에서만 정리" 'empty "$GWI"'
env MOCK_HANG_CMDS=copyFileFromHostToGuest VMSHARE_LOOPS=2 zsh -f "$S" 2>/dev/null & m15=$!
for i in $(seq 80); do hung && break; sleep 0.1; done
kill -9 $m15; wait $m15 2>/dev/null; pkill -f "sleep 6061" 2>/dev/null
check "보내는 중 강제 종료(SIGKILL)돼도 받는 폴더에 반쪽 사본 없음" '[[ ! -e "$ING/자료 (2)" ]] && ! empty "$GWI"'
run 2
check "다음 실행 때 작업 폴더를 정리하고 다시 보냄" 'empty "$GWI" && [[ -f "$ING/자료 (2)/m1.txt" && ! -e "$OUTM/자료" ]]'
check "강제 종료로 남은 맥 검증 사본도 정리됨" '[[ ! -e "$ST/work" ]]'

echo "[16] 결과가 불확실해도 손실 없음 (H1)"
echo h1 > "$OUTG/불확실.txt"
MOCK_LIE_CMDS=renameFileInGuest run 3
check "Windows→맥: 옮기기가 '실패'로 보고돼도 한 번만 도착, 원본은 보관함" '[[ $(cat "$INM/불확실.txt") == h1 && ! -e "$INM/불확실 (2).txt" ]] && in_box "$SENTG" 불확실.txt && empty "$GWO"'
echo h1m > "$OUTM/불확실맥.txt"; sleep 2
MOCK_LIE_CMDS=renameFileInGuest run 2
check "맥→Windows: 들여놓기가 '실패'로 보고돼도 한 번만 도착, 원본은 보관함" '[[ $(cat "$ING/불확실맥.txt") == h1m && ! -e "$ING/불확실맥 (2).txt" && ! -e "$OUTM/불확실맥.txt" ]] && in_box "$SENTM" 불확실맥.txt'
echo h2 > "$OUTG/보관실패.txt"
MOCK_ERR_MATCH='createDirectoryInGuest*보낸 파일 보관함\\*' run 3
check "Windows 원본을 보관함에 못 옮겨도 맥 사본 유지, 원본은 작업 폴더에 안전" '[[ $(cat "$INM/보관실패.txt") == h2 ]] && ls "$GWO"/*/보관실패.txt >/dev/null 2>&1'
run 2
check "다음에 보관함으로 옮기고, 맥에 중복 없음" 'in_box "$SENTG" 보관실패.txt && empty "$GWO" && empty "$ST/delivered" && [[ ! -e "$INM/보관실패 (2).txt" ]]'

echo "[17] 보관함 정리 (KEEP_DAYS 지난 것만, Windows는 재귀 삭제 안 함)"
mkdir -p "$SENTM/2000-01-01_000000_1" "$SENTM/내 보관"; echo old > "$SENTM/2000-01-01_000000_1/옛.txt"; echo keep > "$SENTM/내 보관/k.txt"
touch -t 199912312359 "$SENTM/2000-01-01_000000_1/옛.txt"   # 옮겨진 원본은 원래 수정 시각을 그대로 가짐
mkdir -p "$SENTG/2000-01-01_000000_1/옛폴더" "$SENTG/2000-01-01_000000_2/깊음/하위" "$SENTG/내 보관"
echo o > "$SENTG/2000-01-01_000000_1/옛폴더/o.txt"; echo o2 > "$SENTG/2000-01-01_000000_1/옛.txt"
echo d > "$SENTG/2000-01-01_000000_2/깊음/하위/d.txt"; echo keep > "$SENTG/내 보관/k.txt"
# 보관함으로 옮겨진 뒤에 맥 앱이 따라가 저장한 파일 (수정 시각이 보관함 시각보다 늦음) → 지우면 안 됨
mkdir -p "$SENTM/2000-01-01_000000_3"; echo edited > "$SENTM/2000-01-01_000000_3/고친문서.txt"
run 1
check "맥 보관함: 옮긴 뒤 고친 파일이 든 것은 지우지 않음" '[[ $(cat "$SENTM/2000-01-01_000000_3/고친문서.txt") == edited ]] && grep -q "보관함으로 옮긴 뒤 고친 파일" "$LOGF"'
check "맥 보관함: 기간 지난 것만 지움" '[[ ! -e "$SENTM/2000-01-01_000000_1" && -f "$SENTM/내 보관/k.txt" ]] && in_box "$SENTM" 보고서.hwp'
check "Windows 보관함: 기간 지난 것만 하나씩 지움" '[[ ! -e "$SENTG/2000-01-01_000000_1" && -f "$SENTG/내 보관/k.txt" ]] && in_box "$SENTG" 가계부.xlsx'
check "Windows 보관함: 하위 폴더가 있으면 지우지 않고 건너뜀" '[[ -f "$SENTG/2000-01-01_000000_2/깊음/하위/d.txt" ]]'

echo "[18] Windows 쪽 복구: 지난번에 멈춘 작업"
mkdir -p "$GWI/200-1-1/반쪽"; echo p > "$GWI/200-1-1/반쪽/p.txt"
mkdir -p "$GWO/200-1-2"; echo r > "$GWO/200-1-2/이어받기.txt"
mkdir -p "$GWO/200-1-3"; echo a > "$GWO/200-1-3/이미받음.txt"; : > "$ST/delivered/200-1-3"; echo a > "$INM/이미받음.txt"
mkdir -p "$GWO/사용자폴더"; echo u > "$GWO/사용자폴더/u.txt"
run 1
check "보내다 멈춘 Windows 작업 폴더 정리" '[[ ! -e "$GWI/200-1-1" ]]'
check "잠갔지만 못 받은 것은 그 자리에서 이어 받음 (보내기 폴더로 되돌리지 않음)" '[[ $(cat "$INM/이어받기.txt") == r && ! -e "$OUTG/이어받기.txt" ]] && in_box "$SENTG" 이어받기.txt'
check "이미 받은 것은 다시 받지 않고 보관함으로만" '[[ ! -e "$INM/이미받음 (2).txt" && ! -e "$ST/delivered/200-1-3" ]] && in_box "$SENTG" 이미받음.txt'
check "id 형식이 아닌 작업 폴더 항목은 건드리지 않음" '[[ -f "$GWO/사용자폴더/u.txt" ]]'
rm -rf "$GWO/사용자폴더"

echo "[19] 이름 길이(바이트)·특수 이름"
long=$(printf '가%.0s' $(seq 81)); short=$(printf '나%.0s' $(seq 70))   # 243+4바이트 / 210+4바이트
echo L > "$OUTG/$long.txt"; echo K > "$OUTG/$short.txt"; echo c > "$OUTG/a^b.txt"; echo e > "$OUTG/x^%y.txt"
run 3
check "240바이트 넘는 긴 이름은 받지 않고 Windows에 그대로" '[[ -f "$OUTG/$long.txt" && ! -e "$INM/$long.txt" ]]'
check "240바이트 이하 한글 이름은 받음" '[[ -f "$INM/$short.txt" ]]'
check "^ 이름은 받고, ^% 이름은 받지 않음" '[[ -f "$INM/a^b.txt" && -f "$OUTG/x^%y.txt" && ! -e "$INM/x^%y.txt" ]]'
rm -f "$OUTG/$long.txt" "$OUTG/x^%y.txt"

echo "[20] 받는 중 맥 저장 공간이 줄면 멈춤 (M2)"
FREE="$T/free"; echo 999999 > "$FREE"
echo big2 > "$OUTG/큰자료.bin"
env VMSHARE_TEST_FREE_FILE="$FREE" VMSHARE_TEST_SPACE_EVERY=1 MOCK_HANG_CMDS=copyFileFromGuestToHost VMSHARE_LOOPS=2 zsh -f "$S" 2>/dev/null & m20=$!
for i in $(seq 80); do hung && break; sleep 0.1; done
echo 1 > "$FREE"
for i in $(seq 150); do kill -0 $m20 2>/dev/null || break; sleep 0.1; done
check "공간이 줄자 받기를 멈추고 끝남" '! kill -0 $m20 2>/dev/null && ! hung'
kill -9 $m20 2>/dev/null; wait $m20 2>/dev/null; pkill -f "sleep 6061" 2>/dev/null
check "맥에 반쪽 사본 없고, Windows 원본은 작업 폴더에 안전" '[[ ! -e "$INM/큰자료.bin" ]] && empty "$ST/incoming" && ls "$GWO"/*/큰자료.bin >/dev/null 2>&1'
check "로그에 공간 부족 기록" 'grep -q "저장 공간이 부족해져" "$LOGF"'
echo 999999 > "$FREE"
VMSHARE_TEST_FREE_FILE="$FREE" run 1
check "공간이 생기면 이어서 받음" '[[ $(cat "$INM/큰자료.bin") == big2 ]] && empty "$GWO"'

echo "[22] 계속 받지 못하면 눈에 보이는 곳으로 옮겨 둠"
echo pf > "$OUTG/계속실패.txt"
MOCK_ERR_MATCH='copyFileFromGuestToHost*계속실패*' VMSHARE_TEST_GIVEUP=2 run 8
check "Windows '받지 못한 파일' 폴더로 옮겨 둠 (작업 폴더에 숨어 있지 않음)" 'in_box "$G/받지 못한 파일" 계속실패.txt && ! ls "$GWO"/*/계속실패.txt >/dev/null 2>&1 && [[ ! -e "$INM/계속실패.txt" ]]'
check "로그에 어디로 옮겼는지 기록, 실패 횟수 기록은 정리" 'grep -q "받지 못해 Windows의 .받지 못한 파일" "$LOGF" && empty "$ST/fails"'

echo "[22b] 폴더째 바꿔 보기로 id가 바뀌어도 재시도 간격은 늘어남"
c0=$(grep -c "copyFileFromGuestToHost.*재시도간격" "$MOCK_ROOT/calls.log")
echo rt > "$OUTG/재시도간격.txt"
MOCK_ERR_MATCH='copyFileFromGuestToHost*재시도간격*' run 12
c1=$(grep -c "copyFileFromGuestToHost.*재시도간격" "$MOCK_ROOT/calls.log")
# 간격이 2·4·8초로 늘면 12번 도는 동안 3~4번만 시도함 (간격이 늘지 않으면 6번 넘게)
check "받기가 계속 실패하면 다시 시도하는 간격이 늘어남" '(( c1 - c0 >= 2 && c1 - c0 <= 4 ))'
check "잠깐의 오류로 '받지 못한 파일'로 옮겨지지 않음" '! in_box "$G/받지 못한 파일" 재시도간격.txt && ls "$GWO"/*/재시도간격.txt >/dev/null 2>&1'
run 2
check "오류가 사라지면 받음" '[[ $(cat "$INM/재시도간격.txt") == rt ]] && empty "$ST/fails"'

echo "[23] 있음/없음 확인이 오류여도 덮어쓰지 않음"
echo "사용자 최종본" > "$ING/최종.txt"; echo "맥에서 보낸 것" > "$OUTM/최종.txt"; sleep 2
MOCK_GARBLE_MATCH='*Exists*맥에서 온 파일\\*' run 2     # 받는 폴더 '안'의 이름 확인만 오류로
check "오류 문구에 'does not exist'가 있어도 '없음'으로 보지 않음 → 사용자 파일 그대로" '[[ $(cat "$ING/최종.txt") == "사용자 최종본" && -f "$OUTM/최종.txt" ]] && empty "$GWI"'
rm -f "$OUTM/최종.txt"

echo "[24] 조용히 영원히 안 보내지는 항목이 없음"
echo fut > "$OUTM/미래시각.txt"; touch -t 203001010000 "$OUTM/미래시각.txt"
mkdir -p "$OUTM/임시든폴더"; echo t > "$OUTM/임시든폴더/x.tmp"
run 2
check "수정 시각이 미래인 파일도 보냄" '[[ -f "$ING/미래시각.txt" && ! -e "$OUTM/미래시각.txt" ]]'
check "임시 파일이 든 폴더는 기다리고, 이유를 기록" '[[ -d "$OUTM/임시든폴더" ]] && grep -q "임시 파일이 들어 있어 기다림: 임시든폴더" "$LOGF"'
rm -rf "$OUTM/임시든폴더"

echo "[24b] 엑셀·워드 소유 파일(~\$) 규칙"
# 7글자 이름은 앞 한 글자만 바뀜 (예: 가나다라마바사.docx → ~\$나다라마바사.docx)
echo s7 > "$OUTG/가나다라마바사.docx"; echo o > "$OUTG/~\$나다라마바사.docx"
run 3
check "7글자 이름의 소유 파일도 알아봄 (잠그지 않음)" '[[ -f "$OUTG/가나다라마바사.docx" && ! -e "$INM/가나다라마바사.docx" ]]'
rm -f "$OUTG/가나다라마바사.docx" "$OUTG/~\$나다라마바사.docx"
# 비정상 종료로 남은 소유 파일: 오래 남아 있으면 무시하고 진행 (받기 전 폴더째 바꿔 보기가 여전히 지켜 줌)
echo st > "$OUTG/남은소유.xlsx"; echo o > "$OUTG/~\$남은소유.xlsx"
VMSHARE_TEST_OWNER_WAIT=2 run 5
check "소유 파일이 오래 남아 있으면 무시하고 받음 (기록 남김)" '[[ $(cat "$INM/남은소유.xlsx") == st ]] && grep -q "오래 남아 있어 무시하고 진행" "$LOGF"'
rm -f "$OUTG/~\$남은소유.xlsx"

echo "[25] 실행 중에 받는 폴더를 지워도 다시 만들어 받음"
n25=$(grep -c "VMShare 시작" "$LOGF")
VMSHARE_LOOPS=6 zsh -f "$S" 2>/dev/null & m25=$!
for i in $(seq 50); do [[ $(grep -c "VMShare 시작" "$LOGF") -gt $n25 ]] && break; sleep 0.1; done
rm -rf "$INM"; echo again > "$OUTG/다시.txt"
wait $m25
check "'윈도우에서 온 파일' 폴더를 다시 만들고 받음" '[[ $(cat "$INM/다시.txt") == again ]] && empty "$ST/incoming"'

echo "[21] install.sh — 가짜 키체인·가짜 launchctl·임시 HOME으로 처음부터 끝까지"
IH="$T/ihome"; M2="$T/mock2"; KCDB="$T/kc.db"; FAKE="$T/fake"
mkdir -p "$IH" "$M2/C/Users/testuser" "$M2/C/Users/Public" "$FAKE"
# 가짜 키체인: 한 줄에 서비스·계정·이름·암호 (탭으로 구분). 예전 VM 항목(틀린 암호)과 지금 VM 항목을 넣어 둠
printf '%s\t%s\t%s\t%s\n' "VMware Fusion encryption" old-vm "VMware Fusion encryption" "oldVMpw" \
                          "VMware Fusion encryption" new-vm "VMware Fusion encryption" "$MOCK_VP" > "$KCDB"
cat > "$FAKE/security" <<'SEC'
#!/bin/bash
db=$KCDB; sub=$1; shift; s="" a="" l="" w="" want=0
while [[ $# -gt 0 ]]; do case $1 in -s) s=$2; shift 2;; -a) a=$2; shift 2;; -l) l=$2; shift 2;; -w) if [[ $# -ge 2 ]]; then w=$2; shift 2; else want=1; shift; fi;; -U) shift;; *) shift;; esac; done
match() { [[ ( -z $s || $1 == "$s" ) && ( -z $a || $2 == "$a" ) && ( -z $l || $3 == "$l" ) ]]; }
case $sub in
  dump-keychain) while IFS=$'\t' read -r S A L P; do
      printf 'keychain: "/x/login.keychain-db"\nclass: "genp"\nattributes:\n    0x00000007 <blob>="%s"\n    "acct"<blob>="%s"\n    "svce"<blob>="%s"\n' "$L" "$A" "$S"
    done < "$db" ;;
  find-generic-password) while IFS=$'\t' read -r S A L P; do match "$S" "$A" "$L" && { echo "$P"; exit 0; }; done < "$db"; exit 44 ;;
  add-generic-password) grep -v -F -e "$s"$'\t'"$a"$'\t' "$db" > "$db.n"; mv "$db.n" "$db"; printf '%s\t%s\t%s\t%s\n' "$s" "$a" "$l" "$w" >> "$db" ;;
  delete-generic-password) grep -q -F -e "$s"$'\t'"$a"$'\t' "$db" || exit 44; grep -v -F -e "$s"$'\t'"$a"$'\t' "$db" > "$db.n"; mv "$db.n" "$db" ;;
esac
exit 0
SEC
cat > "$FAKE/launchctl" <<'LCTL'
#!/bin/bash
echo "$*" >> "$T_LCTL_LOG"
# 진짜 launchd 대신: 설치된 프로그램을 한 번만 돌려 봄 (설정은 설치된 것을 쓰도록 시험용 설정 경로를 지움)
[[ $1 == bootstrap ]] && ( env -u VMSHARE_CONFIG VMSHARE_LOOPS=1 zsh -f "$HOME/Library/Application Support/VMShare/vmshare.sh" >/dev/null 2>&1 & )
exit 0
LCTL
printf '#!/bin/bash\necho "$*" >> "$T_OPEN_LOG"\nexit 0\n' > "$FAKE/open"
# 가짜 Swift 컴파일러: -o 경로에 실행 파일만 만듦 (시험에서는 진짜 컴파일을 하지 않음)
cat > "$FAKE/swiftc" <<'SWC'
#!/bin/bash
out=""; while [[ $# -gt 0 ]]; do [[ $1 == -o ]] && { out=$2; shift; }; shift; done
[[ -n $out ]] || exit 1
printf '#!/bin/bash\nexit 0\n' > "$out"; chmod 755 "$out"
SWC
printf '#!/bin/bash\necho "error: 시험용 컴파일 실패" >&2\nexit 1\n' > "$FAKE/swiftc_bad"
chmod 755 "$FAKE/security" "$FAKE/launchctl" "$FAKE/open" "$FAKE/swiftc" "$FAKE/swiftc_bad"
inst() { env HOME="$IH" ZDOTDIR="$IH" MOCK_ROOT="$M2" KCDB="$KCDB" T_LCTL_LOG="$T/lctl.log" T_OPEN_LOG="$T/open.log" \
             VMSHARE_TEST_VMRUN="$MOCK" VMSHARE_TEST_SECURITY="$FAKE/security" VMSHARE_TEST_OPEN="$FAKE/open" "$@"; }
# 시험용 설정이 격리되지 않은 채 남아 있으면 설치를 멈춰야 함 (가짜 launchctl이 없음 → 격리 아님)
inst zsh -f "$ROOT/src/install.sh" > "$T/inst0.txt" 2>&1 </dev/null; r21a=$?
check "시험 설정이 반쯤만 있으면 설치를 멈춤 (아무것도 만들지 않음)" '[[ $r21a != 0 ]] && grep -q "시험용 설정(VMSHARE_TEST…)이 남아 있어" "$T/inst0.txt" && [[ ! -e "$IH/Library" ]]'
# 시험 예외는 임시 HOME + 가짜 키체인 + 가짜 launchctl일 때만
inst env HOME=/nonexistent-vmshare-home VMSHARE_TEST_LAUNCHCTL="$FAKE/launchctl" zsh -f "$ROOT/src/install.sh" > "$T/inst1.txt" 2>&1 </dev/null; r21b=$?
check "임시 HOME이 아니면 시험 도구를 지정해도 설치를 멈춤" '[[ $r21b != 0 ]] && grep -q "시험용 설정(VMSHARE_TEST…)이 남아 있어" "$T/inst1.txt"'
# 입력: 계정 이름 → 한글 암호(거부됨) → 바른 암호 → 폴더 위치 확인 → 실행 방식(그냥 Enter = 1 필요할 때만)
printf '%s\n' testuser '암호123' '암호123' "$MOCK_GP" "$MOCK_GP" y '' \
  | inst VMSHARE_TEST_LAUNCHCTL="$FAKE/launchctl" zsh -f "$ROOT/src/install.sh" > "$T/inst.txt" 2>&1; r21=$?
for i in $(seq 150); do pgrep -f "$IH/Library" >/dev/null || break; sleep 0.1; done   # 가짜 launchd가 띄운 프로그램이 끝날 때까지
APPLET="$IH/Applications/VMShare 지금 옮기기.app"
check "설치가 끝까지 됨, 설치 직후 한 번 실행해 연결 확인됨" '[[ $r21 == 0 ]] && grep -q "설치 완료 — Windows 연결 확인됨" "$T/inst.txt"'
check "필요할 때만(기본): 앱을 만들고, 자동 실행은 등록하지 않음" '[[ -d "$APPLET" && ! -e "$IH/Library/LaunchAgents/local.vmshare.plist" ]] && grep -q "^bootout" "$T/lctl.log" && ! grep -q "^bootstrap" "$T/lctl.log" && grep -q "^RUN_MODE=once" "$IH/Library/Application Support/VMShare/config"'
check "Swift 컴파일러가 없으면 예전 앱으로 설치 (메뉴 막대 앱 없음)" 'grep -q "예전 방식(.VMShare 지금 옮기기. 앱)으로 설치" "$T/inst.txt" && [[ ! -e "$IH/Applications/VMShare.app" ]]'
check "앱은 설치된 프로그램을 --once로 실행함" 'grep -q -e "--once" "$APPLET/Contents/Resources/Scripts/main.scpt" 2>/dev/null || osadecompile "$APPLET/Contents/Resources/Scripts/main.scpt" | grep -q "vmshare.sh.*--once"'
check "한글이 든 암호는 거부" 'grep -q "한글 같은 글자가 든 암호" "$T/inst.txt"'
check "VM 암호는 키체인에서 찾음 (예전 VM 항목은 건너뜀)" 'grep -q "키체인에서 VM 암호를 찾았습니다 (항목 2/2)" "$T/inst.txt"'
check "Windows 폴더는 사용자 폴더 안 (C:\\VMShare 아님)" 'grep -q "^GUEST_ROOT=.C:.Users.testuser.VMShare.$" "$IH/Library/Application Support/VMShare/config" && [[ ! -e "$M2/C/VMShare" ]]'
check "Windows 폴더 모두 만듦 (보관함·작업 폴더 포함), 기능 시험 폴더는 지움" '[[ -d "$M2/C/Users/testuser/VMShare/보낸 파일 보관함" && -d "$M2/C/Users/testuser/VMShare/.vmshare-work/out" ]] && ! ls -a "$M2/C/Users/testuser/VMShare" | grep -q captest'
check "키체인에 Windows·VM 암호 저장 (다시 읽기 확인 통과)" 'grep -q -F -e "VMShare.windows"$'"'"'\t'"'"'"testuser" "$KCDB" && grep -q -F -e "VMShare.vm"$'"'"'\t'"'"'"vm" "$KCDB"'
check "설정에 KEEP_DAYS" 'grep -q "^KEEP_DAYS=7" "$IH/Library/Application Support/VMShare/config"'
check "설치 화면에 암호가 나오지 않음" '! grep -q -F -e "$MOCK_GP" "$T/inst.txt" && ! grep -q -F -e "$MOCK_VP" "$T/inst.txt"'
# 기능 시험이 실패하면 '어느 단계에서 무슨 출력이 나왔는지'를 보여 주고, 아무것도 설치하지 않아야 함
mv "$IH/Library/Application Support/VMShare/config" "$T/inst_config_ok"
printf '%s\n' testuser "$MOCK_GP" "$MOCK_GP" y \
  | inst MOCK_GARBLE_MATCH='fileExistsInGuest*없음.txt*' VMSHARE_TEST_LAUNCHCTL="$FAKE/launchctl" \
         zsh -f "$ROOT/src/install.sh" > "$T/inst2.txt" 2>&1; r21c=$?
check "기능 시험 실패 시 실패한 단계와 받은 출력을 보여 줌" '[[ $r21c != 0 ]] && grep -q "실패한 단계: 파일 없음 확인 — 기대 .The file does not exist.., 받은 출력: .Error: Cannot check" "$T/inst2.txt"'
check "기능 시험 실패 시 설정을 만들지 않음 (아무것도 설치 안 함)" '[[ ! -e "$IH/Library/Application Support/VMShare/config" ]]'
# 메뉴 막대 앱: 컴파일러가 있으면 VMShare.app을 만들고 예전 앱은 지움, 설치 끝에 앱을 엶
BAR="$IH/Applications/VMShare.app"; : > "$T/open.log"
printf '%s\n' testuser "$MOCK_GP" "$MOCK_GP" y '' \
  | inst VMSHARE_TEST_SWIFTC="$FAKE/swiftc" VMSHARE_TEST_LAUNCHCTL="$FAKE/launchctl" zsh -f "$ROOT/src/install.sh" > "$T/inst4.txt" 2>&1; r21e=$?
for i in $(seq 150); do pgrep -f "$IH/Library" >/dev/null || break; sleep 0.1; done
check "메뉴 막대 앱을 만들고(실행 파일·LSUIElement), 예전 앱은 지움" '[[ $r21e == 0 && -x "$BAR/Contents/MacOS/VMShare" && ! -e "$APPLET" ]] && grep -A1 LSUIElement "$BAR/Contents/Info.plist" | grep -q "<true/>"'
check "설치 끝에 메뉴 막대 앱을 열고, 사용법을 메뉴 막대 기준으로 안내" 'grep -q "Applications/VMShare.app" "$T/open.log" && grep -q "메뉴 막대에 ⇄ 모양 VMShare 아이콘" "$T/inst4.txt"'
check "메뉴 막대 앱을 만든 뒤 빌드 임시 파일·기록이 남지 않음" '[[ ! -e "$IH/Library/Application Support/VMShare/build.log" ]] && ! ls "$BAR/Contents" | grep -qv -e Info.plist -e MacOS -e Resources'
printf '%s\n' testuser "$MOCK_GP" "$MOCK_GP" y '' \
  | inst VMSHARE_TEST_SWIFTC="$FAKE/swiftc_bad" VMSHARE_TEST_LAUNCHCTL="$FAKE/launchctl" zsh -f "$ROOT/src/install.sh" > "$T/inst5.txt" 2>&1; r21f=$?
for i in $(seq 150); do pgrep -f "$IH/Library" >/dev/null || break; sleep 0.1; done
check "컴파일이 실패하면 이유를 보여 주고 예전 앱으로 설치 (지난 메뉴 막대 앱은 지움)" '[[ $r21f == 0 && -d "$APPLET" && ! -e "$BAR" ]] && grep -q "이유: .*시험용 컴파일 실패" "$T/inst5.txt"'
VMSHARE_TEST_SWIFTC="$FAKE/swiftc" zsh -f "$ROOT/src/install.sh" > "$T/inst6.txt" 2>&1 </dev/null; r21g=$?
check "시험용 컴파일러 설정만 남아 있어도 설치를 멈춤" '[[ $r21g != 0 ]] && grep -q "시험용 설정(VMSHARE_TEST…)이 남아 있어" "$T/inst6.txt"'
# 실행 방식 2(항상 켜 두기): 자동 실행을 등록하고, 앱은 지움
: > "$T/lctl.log"
printf '%s\n' testuser "$MOCK_GP" "$MOCK_GP" y 2 \
  | inst VMSHARE_TEST_LAUNCHCTL="$FAKE/launchctl" zsh -f "$ROOT/src/install.sh" > "$T/inst3.txt" 2>&1; r21d=$?
for i in $(seq 150); do pgrep -f "$IH/Library" >/dev/null || break; sleep 0.1; done
check "항상 켜 두기: plist는 zsh -f, 자동 실행 등록, 앱은 지움" '[[ $r21d == 0 ]] && grep -q "<string>-f</string>" "$IH/Library/LaunchAgents/local.vmshare.plist" && grep -q "^bootstrap" "$T/lctl.log" && [[ ! -e "$APPLET" && ! -e "$BAR" ]] && grep -q "^RUN_MODE=always" "$IH/Library/Application Support/VMShare/config"'

echo "[26] '한 번 실행' 모드 (VMShare 지금 옮기기 앱)"
once() { VMSHARE_ONCE=1 zsh -f "$S"; }
echo stay > "$OUTM/꺼짐시험.txt"; sleep 2
within 15 env MOCK_RUNNING=0 VMSHARE_ONCE=1 zsh -f "$S"; r26a=$?
check "Windows가 꺼져 있으면 바로 끝나고 아무것도 건드리지 않음" '[[ $r26a == 0 && -f "$OUTM/꺼짐시험.txt" ]] && grep -q "한 번 실행 멈춤: Windows 가상 머신이 꺼져 있어" "$LOGF"'
echo w2m > "$OUTG/한번받기.txt"
within 60 env VMSHARE_ONCE=1 zsh -f "$S"; r26b=$?
check "양쪽에 쌓인 파일을 옮기고 스스로 끝남" '[[ $r26b == 0 && -f "$ING/꺼짐시험.txt" && $(cat "$INM/한번받기.txt") == w2m ]]'
check "끝날 때 결과를 기록 (보냄·받음 개수)" 'grep -q "한 번 실행 끝(할 일을 마침): 윈도우로 1개, 맥으로 1개" "$LOGF"'
echo L > "$OUTG/열린채.pdf"; touch "$MOCK_ROOT/locks/열린채.pdf"
within 60 env VMSHARE_ONCE=1 zsh -f "$S"; r26c=$?
check "열린 파일이 있어도 끝없이 기다리지 않고 끝남 (남은 항목으로 알림)" '[[ $r26c == 0 ]] && grep -q "한 번 실행 끝(할 일을 마침): 윈도우로 0개, 맥으로 0개, 남은 항목 [1-9]" "$LOGF"'
check "열려 있어 작업 폴더에서 기다리는 파일 수와 위치를 따로 알림" 'grep -q "열려 있어 기다리는 파일 1개(Windows VMShare.\.vmshare-work" "$LOGF"'
rm -f "$MOCK_ROOT/locks/열린채.pdf"
within 60 env VMSHARE_ONCE=1 zsh -f "$S"
check "닫은 뒤 다시 누르면 받음" '[[ -f "$INM/열린채.pdf" ]]'
# VMware가 응답하지 않으면(일시정지 등) 첫 시간 초과에서 바로 알리고 끝냄
c26=$(grep -c "directoryExistsInGuest" "$MOCK_ROOT/calls.log")
within 30 env MOCK_HANG_CMDS=directoryExistsInGuest VMSHARE_TEST_TIMEOUT=1 VMSHARE_ONCE=1 zsh -f "$S"; r26e=$?
pkill -f "sleep 6061" 2>/dev/null
check "응답이 없으면 오래 붙잡지 않고 바로 멈춤" '[[ $r26e == 0 ]] && grep -q "한 번 실행 멈춤: VMware가 응답하지 않음" "$LOGF" && (( $(grep -c "directoryExistsInGuest" "$MOCK_ROOT/calls.log") - c26 <= 2 ))'

check "끝날 때 메뉴 막대 앱이 읽을 결과 파일을 남김 (나만 읽기, 개수만)" '[[ -f "$ST/last-result" && $(perm "$ST/last-result") == 600 ]] && grep -q "^result=" "$ST/last-result" && grep -q "^time=[0-9]" "$ST/last-result"'
echo w > "$OUTG/결과파일.txt"
within 60 env VMSHARE_RUN_TOKEN=tok123ABC VMSHARE_ONCE=1 zsh -f "$S"
check "결과 파일: 다 옮기면 result=done과 받은 개수" 'grep -q "^result=done" "$ST/last-result" && grep -q "^got=1$" "$ST/last-result" && grep -q "^left=[0-9]" "$ST/last-result"'
check "결과 파일에 앱이 준 실행 표시(token)가 들어감" 'grep -q "^token=tok123ABC$" "$ST/last-result"'
check "결과 파일에 파일 이름이 들어가지 않음" '! grep -q "결과파일" "$ST/last-result"'
within 15 env MOCK_RUNNING=0 VMSHARE_RUN_TOKEN='a;b$(x)' VMSHARE_ONCE=1 zsh -f "$S"
check "영문·숫자가 아닌 실행 표시는 결과 파일에 쓰지 않음" '! grep -q "^token=" "$ST/last-result"'
check "결과 파일: Windows가 꺼져 있으면 result=stopped와 안내 문구" 'grep -q "^result=stopped" "$ST/last-result" && grep -q "^message=Windows가 꺼져 있어" "$ST/last-result"'

echo "[27] 상태 보기(--status) — 메뉴 막대 앱이 Windows가 켜져 있는지 물을 때"
: > "$MOCK_ROOT/calls.log"
st_on=$(env -u VMSHARE_GUEST_PW -u VMSHARE_VM_PW zsh -f "$S" --status 2>/dev/null)
check "켜져 있으면 vm=on과 맥 VMShare 폴더 위치" '[[ $st_on == *"vm=on"* && $st_on == *"mac_root=$MAC"* ]]'
check "암호 없이 vmrun list만 실행 (게스트 작업·파일 손대기 없음)" '[[ $(sort -u "$MOCK_ROOT/calls.log") == "list " ]]'
st_off=$(MOCK_RUNNING=0 zsh -f "$S" --status 2>/dev/null)
check "꺼져 있으면 vm=off" '[[ $st_off == *"vm=off"* ]]'
env VMSHARE_ONCE=1 MOCK_HANG_CMDS=directoryExistsInGuest VMSHARE_TEST_TIMEOUT=20 zsh -f "$S" & lh=$!; sleep 2
st_busy=$(within 10 zsh -f "$S" --status 2>/dev/null; echo "rc=$?")
kill $lh 2>/dev/null; wait $lh 2>/dev/null; pkill -f "sleep 6061" 2>/dev/null
check "옮기는 중(잠금을 잡고 있어도)에도 바로 답함" '[[ $st_busy == *"vm=on"* && $st_busy == *"rc=0"* ]]'
st_hang=$(within 10 env MOCK_HANG_CMDS=list VMSHARE_TEST_TIMEOUT=1 zsh -f "$S" --status 2>/dev/null; echo "rc=$?")
pkill -f "sleep 6061" 2>/dev/null
check "vmrun이 멈춰도 오래 기다리지 않고 vm=unknown" '[[ $st_hang == *"vm=unknown"* && $st_hang == *"rc=0"* ]]'
cp "$T/config" "$T/config.st"; echo "VMX=" >> "$T/config"
within 10 sh -c 'zsh -f "$1" --status > /dev/null 2>&1; echo $? > "$2"' _ "$S" "$T/r27"; r27=$(cat "$T/r27" 2>/dev/null)
cp "$T/config.st" "$T/config"
check "설정이 잘못되면 기다리지 않고 바로 끝남 (오류)" '[[ $r27 == 1 ]]'

echo "[28] 메뉴 막대 앱 소스 — 보안 원칙 (네트워크·암호·원본 지우기 없음)"
APPSRC="$ROOT/src/app/VMShareBar.swift"
check "네트워크 기능을 쓰지 않음" '! grep -n -E "URLSession|NWConnection|NWListener|CFSocket|import Network|WebKit|http://|https://" "$APPSRC"'
check "키체인·암호를 다루지 않음" '! grep -n -i -E "SecItem|SecKeychain|kSecClass|/usr/bin/security|password|-vp|-gp" "$APPSRC"'
check "vmrun을 직접 부르지 않고 설치된 vmshare.sh만 실행" '! grep -n "vmrun" "$APPSRC" | grep -v "^[0-9]*: *//" && grep -q "\"--once\"" "$APPSRC" && grep -q "\"--status\"" "$APPSRC"'
check "지우는 것은 앱이 만든 숨김 사본(.vmshare-copy-)뿐" '[[ $(grep -c "removeItem" "$APPSRC") == $(grep -c -E "removeItem\(at: (tmp|u)\)" "$APPSRC") ]] && grep -q "hasPrefix(\".vmshare-copy-\")" "$APPSRC"'
check "끌어 놓은 원본은 옮기지 않고 복사 (moveItem은 숨김 사본에만)" 'grep -q "copyItem(at: src, to: tmp)" "$APPSRC" && [[ $(grep -c -w "moveItem" "$APPSRC") == 1 ]] && grep -q "moveItem(at: tmp," "$APPSRC"'
if [[ -x /usr/bin/swiftc ]] && xcrun --find swiftc >/dev/null 2>&1; then
  swiftc -typecheck -parse-as-library -target "$(uname -m)-apple-macos13.0" -module-cache-path "$T/swiftcache" "$APPSRC" > "$T/swift.txt" 2>&1; rsw=$?
  check "Swift 소스가 오류·경고 없이 컴파일됨" '[[ $rsw == 0 ]] && ! grep -q -E "warning:|error:" "$T/swift.txt"'
  # 끌어 놓기 규칙을 실제 코드로 시험 (앱 대신 시험용 main을 붙여 컴파일)
  swiftc -parse-as-library -D VMSHARE_SNAPSHOT -module-cache-path "$T/swiftcache" -o "$T/app_rules" \
    "$APPSRC" "$ROOT/tests/app_rules_test.swift" > "$T/swift2.txt" 2>&1 && "$T/app_rules" "$T/rules" > "$T/rules.txt" 2>&1; rrules=$?
  check "끌어 놓기 규칙: VMShare 폴더·그 안·그 위 폴더(홈)·링크 경로·대소문자 우회·숨김/임시 이름 거부, 보통 파일은 받음" '[[ $rrules == 0 ]] && grep -q "^OK" "$T/rules.txt"'
  [[ $rrules == 0 ]] || cat "$T/swift2.txt" "$T/rules.txt"
else
  echo "  - Swift 컴파일러가 없어 컴파일 확인은 건너뜀"
fi

echo; echo "결과: 통과 $pass / 실패 $fail"
[[ $fail == 0 ]]
