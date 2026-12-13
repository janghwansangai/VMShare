#!/bin/zsh -f
# VMShare 설치 — 터미널에서:  zsh install.sh
# 다시 실행하면 설정과 암호를 새로 저장합니다 (Windows 암호를 바꿨을 때도 이걸로).

# ~/.zshenv의 alias·함수가 끼어들지 않도록 (vmshare.sh와 같은 방식)
\builtin emulate -R zsh
\builtin unalias -m '*' 2>/dev/null
\builtin unalias -s -m '*' 2>/dev/null
\builtin unfunction -m '*' 2>/dev/null
setopt extended_glob null_glob no_aliases
IFS=$' \t\n\0'
path=(/usr/bin /bin /usr/sbin /sbin); export PATH
umask 077

SRC_DIR=${0:A:h}
APP_DIR="$HOME/Library/Application Support/VMShare"
CONFIG="$APP_DIR/config"
LABEL="local.vmshare"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/VMShare.log"
VMRUN="/Applications/VMware Fusion.app/Contents/Library/vmrun"
SECURITY=/usr/bin/security
LAUNCHCTL=/bin/launchctl
OPEN=/usr/bin/open
SWIFTC=/usr/bin/swiftc                  # 메뉴 막대 앱을 이 맥에서 직접 만들 때 씀 (Xcode 또는 명령어 도구)
KC_GUEST="VMShare.windows"
KC_VM="VMShare.vm"
KC_LABEL="VMware Fusion encryption"     # Fusion이 VM 암호를 저장한 키체인 항목 이름
MAC_ROOT="$HOME/VMShare"
# 모의 시험(tests/run_tests.sh) 전용: 가짜 키체인·가짜 launchctl과 임시 폴더 안의 HOME이 모두 있을 때만
# 가짜 도구를 씀 → 진짜 홈에서는 시험 설정이 있어도 실제 키체인·자동 실행(launchd)을 시험 모드로 건드리지 않음
integer TEST_ISOLATED=0
if [[ -n ${VMSHARE_TEST:-} && -n ${VMSHARE_TEST_SECURITY:-} && -n ${VMSHARE_TEST_LAUNCHCTL:-} \
      && -n ${TMPDIR:-} && $HOME == ${TMPDIR%/}/?* ]]; then
  TEST_ISOLATED=1
  VMRUN=${VMSHARE_TEST_VMRUN:-$VMRUN}; SECURITY=$VMSHARE_TEST_SECURITY
  LAUNCHCTL=$VMSHARE_TEST_LAUNCHCTL; OPEN=${VMSHARE_TEST_OPEN:-$OPEN}
  SWIFTC=${VMSHARE_TEST_SWIFTC:-/nonexistent/swiftc}     # 시험에서는 진짜 컴파일을 하지 않음
fi

say()  { print -r -- "$*" }

# 시험용 설정이 남아 있는데 격리(임시 HOME·가짜 도구)가 아니면 멈춤 — 진짜 설치에 시험 설정이 섞이지 않도록
if (( ! TEST_ISOLATED )) \
   && [[ -n ${VMSHARE_TEST:-}${VMSHARE_TEST_VMRUN:-}${VMSHARE_TEST_SECURITY:-}${VMSHARE_TEST_LAUNCHCTL:-}${VMSHARE_TEST_OPEN:-}${VMSHARE_TEST_SWIFTC:-} ]]; then
  print -r -- "✖ 시험용 설정(VMSHARE_TEST…)이 남아 있어 설치를 멈춥니다. 새 터미널 창을 열어 다시 실행하세요."
  exit 1
fi
step() { print; print -r -- "▶ $*" }
die()  { print; print -r -- "✖ $*"; exit 1 }

read_secret() {   # 안내문 → REPLY (화면에 보이지 않게 두 번 입력)
  local a b
  while true; do
    read -rs "a?$1"; print
    [[ -z $a ]] && { REPLY=""; return 0 }
    read -rs "b?  확인을 위해 한 번 더: "; print
    [[ $a == "$b" ]] && { REPLY=$a; return 0 }
    say "  두 번 입력한 내용이 다릅니다. 다시 입력해 주세요."
  done
}

vmrun_guest() {   # 명령 [인자...] → OUT, 반환값
  local -a a=(-T fusion)
  [[ -n $VM_PW ]] && a+=(-vp "$VM_PW")
  a+=(-gu "$GUEST_USER" -gp "$GUEST_PW")
  OUT=$("$VMRUN" "${a[@]}" "$1" "$VMX" "${@:2}" 2>&1 </dev/null)
}
exists_out()  { [[ $OUT == *exists* && $OUT != *"does not exist"* ]] }
# vmshare.sh는 있음/없음 답을 정해진 문구로만 인정함 → 이 VM의 vmrun이 그 문구를 쓰는지 설치 전에 확인
answer_is()   { local o=${OUT//$'\r'/}; o=${${${o%%[[:space:]]#}##*$'\n'}##[[:space:]]#}; [[ $o == "The $1"(.|) ]] }
try_connect() { vmrun_guest listDirectoryInGuest 'C:\'; CONNECT_RC=$? }
vp_wrong()    { [[ $OUT == *"Incorrect password"* ]] }
guest_wrong() { [[ $OUT == *"Invalid user name or password"* || $OUT == *"anonymous user"* ]] }

# 키체인에서 이름이 KC_LABEL인 항목들의 서비스·계정 이름(암호 아님) → KS, KA
# (dump-keychain은 -d 없이 쓰면 암호를 보여 주지 않음)
typeset -ga KS KA
find_kc_items() {
  local line cls="" lab="" s="" a=""
  KS=() KA=()
  { "$SECURITY" dump-keychain 2>/dev/null; print -r -- "keychain: (끝)" } | while IFS= read -r line; do
    if [[ $line == keychain:* ]]; then
      if [[ $cls == '"genp"' && $lab == "$KC_LABEL" ]]; then KS+=("$s"); KA+=("$a"); fi
      cls="" lab="" s="" a=""
    elif [[ $line == 'class: '* ]]; then cls=${line#class: }
    elif [[ $line == *'0x00000007 <blob>="'*'"' ]]; then lab=${${line#*'<blob>="'}%'"'}
    elif [[ $line == *'"svce"<blob>="'*'"' ]];     then s=${${line#*'<blob>="'}%'"'}
    elif [[ $line == *'"acct"<blob>="'*'"' ]];     then a=${${line#*'<blob>="'}%'"'}
    fi
  done
}

say "──────────────────────────────────────────"
say " VMShare 설치 (맥 ↔ Windows 가상 머신 파일 전달)"
say "──────────────────────────────────────────"

[[ -f "$SRC_DIR/vmshare.sh" ]] || die "vmshare.sh가 install.sh와 같은 폴더에 있어야 합니다."
[[ -x $VMRUN ]] || die "VMware Fusion을 찾을 수 없습니다: $VMRUN"
[[ -x $SECURITY ]] || die "맥 키체인 도구(security)를 찾을 수 없습니다."

# 이전 설정이 있으면 기본값으로 사용 (암호는 키체인에만 있고 설정 파일에는 없음)
[[ -r $CONFIG ]] && source "$CONFIG"

# 1. 가상 머신 찾기 ─────────────────────────────────────────
step "1/6 Windows 가상 머신 찾기"
typeset -a vms
while true; do
  vms=( ${(f)"$("$VMRUN" list 2>/dev/null | grep -i '\.vmx$')"} )
  (( ${#vms} )) && break
  say "  켜져 있는 가상 머신이 없습니다. Windows를 켜고 로그인한 뒤 Enter를 누르세요."
  read -r _ || die "입력이 끝나 멈춥니다."
done
if (( ${#vms} == 1 )); then
  VMX=$vms[1]
else
  PS3="  사용할 가상 머신 번호: "
  select VMX in $vms; do [[ -n $VMX ]] && break; done
fi
say "  → ${VMX:t}"

# 2. Windows 계정과 암호 ────────────────────────────────────
step "2/6 Windows 계정과 암호"
default_user=${GUEST_USER:-$USER}
while true; do
  read -r "ans?  Windows 계정 이름 [$default_user]: " || die "입력이 끝나 멈춥니다."
  GUEST_USER=${ans:-$default_user}
  [[ -n $GUEST_USER && $GUEST_USER != *[\\/:*?\"\<\>\|[:cntrl:]]* ]] && break
  say "  계정 이름에 쓸 수 없는 문자가 있습니다. 다시 입력해 주세요."
done
say "  (암호는 입력해도 화면에 보이지 않습니다. 영문·숫자·기호만 쓸 수 있습니다)"
ask_guest_pw() {
  integer n=0
  while (( n++ < 5 )); do
    read_secret "  Windows 암호: "; GUEST_PW=$REPLY
    if [[ -z $GUEST_PW ]]; then
      say "  Windows 암호가 비어 있으면 연결할 수 없습니다. 먼저 Windows에서 암호를 설정해 주세요."; continue
    fi
    if [[ -n ${GUEST_PW//[\ -\~]/} ]]; then      # 영문·숫자·기호(ASCII) 말고 다른 글자가 있음
      say "  한글 같은 글자가 든 암호는 키체인에서 바르게 읽지 못할 수 있어 쓸 수 없습니다."; continue
    fi
    return 0
  done
  die "Windows 암호를 받지 못해 멈춥니다."
}
ask_guest_pw

# 3. VM 암호와 연결 시험 ────────────────────────────────────
step "3/6 VM 암호 찾기와 연결 시험"
VM_PW=""; integer vp_ok=0 i CONNECT_RC=1
find_kc_items
if (( ${#KS} )); then
  say "  키체인의 '$KC_LABEL' 항목에서 VM 암호를 찾습니다. 맥이 키체인 접근을 물으면"
  say "  맥 로그인 암호를 넣고 [허용]을 누르세요. ([항상 허용]은 누르지 마세요)"
  for (( i = 1; i <= ${#KS}; i++ )); do
    q=(-l "$KC_LABEL")
    [[ -n $KS[i] ]] && q+=(-s "$KS[i]")
    [[ -n $KA[i] ]] && q+=(-a "$KA[i]")
    VM_PW=$("$SECURITY" find-generic-password "${q[@]}" -w 2>/dev/null) || VM_PW=""
    [[ -n $VM_PW ]] || continue
    try_connect
    vp_wrong || { vp_ok=1; say "  → 키체인에서 VM 암호를 찾았습니다 (항목 $i/${#KS})"; break }
    VM_PW=""
  done
fi
if (( ! vp_ok )); then
  for i in 1 2 3; do
    read -rs "VM_PW?  VM 암호를 직접 입력하세요(보이지 않음, 암호 없는 VM이면 그냥 Enter): " || die "입력이 끝나 멈춥니다."; print
    try_connect
    vp_wrong || { vp_ok=1; break }
    say "  VM 암호가 틀렸습니다. 영문 입력 상태인지, Caps Lock이 꺼져 있는지 확인하세요."
  done
  (( vp_ok )) || die "VM 암호가 3번 틀려 멈춥니다."
fi
# VM 암호는 맞음 → Windows 계정 확인 (계정 잠김을 막으려고 3번까지만)
integer guest_tries=1
until (( CONNECT_RC == 0 )); do
  if guest_wrong; then
    (( guest_tries++ >= 3 )) && die "Windows 계정 이름이나 암호가 3번 틀려 멈춥니다. 계정이 잠기지 않도록 잠시 뒤 다시 실행해 주세요."
    say "  Windows 계정 이름이나 암호가 맞지 않습니다."
    ask_guest_pw
  elif [[ $OUT == *Tools* ]]; then
    say "  Windows에 VMware Tools가 실행 중이 아닙니다. Windows에 로그인한 뒤 Enter를 누르세요."
    read -r _ || die "입력이 끝나 멈춥니다."
  else
    say "  ✖ 연결 실패: ${OUT[1,200]}"
    say "  Windows가 완전히 켜졌는지 확인하고 Enter를 누르세요."
    read -r _ || die "입력이 끝나 멈춥니다."
  fi
  try_connect
done
say "  → 연결 성공"

# 4. Windows 쪽 폴더 위치 ──────────────────────────────────
# 사용자 폴더(본인·관리자만 접근) 안에 만듭니다. C:\ 바로 아래는 다른 계정도 읽을 수 있어 쓰지 않습니다(M4).
step "4/6 Windows 쪽 폴더 위치"
vmrun_guest listDirectoryInGuest 'C:\Users' || die "Windows의 C:\\Users 목록을 읽지 못했습니다: ${OUT[1,200]}"
typeset -a homes=()
for l in "${(@f)OUT}"; do
  l=${l%$'\r'}
  [[ -z $l || $l == "Directory list:"* ]] && continue
  [[ ${(L)l} == (public|default|'default user'|'all users'|desktop.ini|defaultapppool|wdagutilityaccount) ]] && continue
  [[ $l == *[\\/:*?\"\<\>\|[:cntrl:]]* || $l == .* ]] && continue
  vmrun_guest directoryExistsInGuest "C:\\Users\\$l"; exists_out || continue
  homes+=("$l")
done
(( ${#homes} )) || die "C:\\Users 안에서 사용자 폴더를 찾지 못했습니다."
home=""
for l in "${homes[@]}"; do [[ ${(L)l} == ${(L)GUEST_USER} ]] && home=$l; done
if [[ -z $home ]]; then
  if (( ${#homes} == 1 )); then
    home=$homes[1]
  else
    say "  계정 이름과 같은 사용자 폴더가 없습니다. 쓸 사용자 폴더를 고르세요."
    PS3="  사용자 폴더 번호: "
    select home in "${homes[@]}"; do [[ -n $home ]] && break; done
    [[ -n $home ]] || die "사용자 폴더를 고르지 않아 멈춥니다."
  fi
fi
GUEST_ROOT="C:\\Users\\$home\\VMShare"
read -r "ans?  Windows 폴더를 $GUEST_ROOT 에 만듭니다. 이대로 할까요? (Y/n): " || die "입력이 끝나 멈춥니다."
[[ $ans == [nN]* ]] && die "설치를 멈췄습니다."

# 5. 기능 시험 → 암호 저장 → 프로그램 설치 ─────────────────
step "5/6 기능 시험, 암호 저장, 프로그램 설치"
vmrun_guest directoryExistsInGuest "$GUEST_ROOT"
exists_out || vmrun_guest createDirectoryInGuest "$GUEST_ROOT" || die "Windows 폴더를 만들지 못했습니다: ${OUT[1,200]}"
# v2는 이름 바꾸기(옮기기)로 파일을 '잠그고' 들여놓습니다. 안 되면 설치하지 않습니다.
captest="$GUEST_ROOT\\.vmshare-captest-$RANDOM$RANDOM"
ctmp=$(mktemp -d "${TMPDIR:-/tmp}/vmshare-install.XXXXXX") || die "임시 폴더를 만들지 못했습니다."
print -rn -- "VMShare install test" >| "$ctmp/f.txt"
# 단계마다 확인하고, 실패하면 '어느 단계에서 무슨 출력이 나왔는지'를 CAP_FAIL에 남깁니다
# (정리 명령이 출력을 덮어쓰기 전에 기록해 둠)
CAP_FAIL=""
one_line() { local o=${OUT//$'\r'/}; o=${o%%[[:space:]]#}; REPLY=${${o//$'\n'/ | }[1,160]} }
cap() {          # 설명 vmrun명령 [인자...] → 반환값 0이어야 통과
  local what=$1; integer rc; shift
  [[ -n $CAP_FAIL ]] && return 1
  vmrun_guest "$@"; rc=$?
  (( rc == 0 )) && return 0
  one_line; CAP_FAIL="$what — vmrun 반환값 $rc, 출력: '$REPLY'"
  return 1
}
cap_answer() {   # 설명 기대문구 vmrun명령 [인자...] → 반환값과 상관없이 출력 문구로 판단
  local what=$1 want=$2; integer rc; shift 2
  [[ -n $CAP_FAIL ]] && return 1
  vmrun_guest "$@"; rc=$?
  answer_is "$want" && return 0
  one_line; CAP_FAIL="$what — 기대 'The $want.', 받은 출력: '$REPLY' (반환값 $rc)"
  return 1
}
cap "시험 폴더 만들기"   createDirectoryInGuest "$captest"
cap "하위 폴더 a 만들기" createDirectoryInGuest "$captest\\a"
cap "하위 폴더 b 만들기" createDirectoryInGuest "$captest\\b"
cap "파일 보내기"        copyFileFromHostToGuest "$ctmp/f.txt" "$captest\\a\\f.txt"
cap "파일 옮기기"        renameFileInGuest "$captest\\a\\f.txt" "$captest\\b\\f.txt"
cap "폴더 옮기기"        renameFileInGuest "$captest\\b" "$captest\\a\\b2"
cap "파일 다시 읽기"     copyFileFromGuestToHost "$captest\\a\\b2\\f.txt" "$ctmp/back.txt"
if [[ -z $CAP_FAIL ]] && ! cmp -s -- "$ctmp/f.txt" "$ctmp/back.txt"; then CAP_FAIL="다시 읽은 내용이 보낸 내용과 다름"; fi
cap_answer "폴더 있음 확인" "directory exists"         directoryExistsInGuest "$captest\\a"
cap_answer "파일 있음 확인" "file exists"              fileExistsInGuest "$captest\\a\\b2\\f.txt"
cap_answer "파일 없음 확인" "file does not exist"      fileExistsInGuest "$captest\\a\\없음.txt"
cap_answer "폴더 없음 확인" "directory does not exist" directoryExistsInGuest "$captest\\없는폴더"
vmrun_guest deleteDirectoryInGuest "$captest" || say "  ※ 시험 폴더를 지우지 못했습니다. Windows에서 $captest 를 직접 지워 주세요."
rm -rf -- "$ctmp"
if [[ -n $CAP_FAIL ]]; then
  say ""
  say "  실패한 단계: $CAP_FAIL"
  die "이 가상 머신에서 기능 시험이 실패해 설치를 멈춥니다. 위의 '실패한 단계' 줄을 README의 '문제가 생기면' 안내에 따라 알려 주세요. (아직 아무것도 설치하지 않았습니다)"
fi
say "  → 기능 시험 통과 (파일·폴더 옮기기, 있음/없음 확인)"

# 암호는 맥 키체인에만 저장하고, 다시 읽어 같은지 확인합니다
"$SECURITY" add-generic-password -U -s "$KC_GUEST" -a "$GUEST_USER" -l "VMShare – Windows 암호" -w "$GUEST_PW" \
  || die "키체인에 Windows 암호를 저장하지 못했습니다."
[[ "$("$SECURITY" find-generic-password -s "$KC_GUEST" -a "$GUEST_USER" -w 2>/dev/null)" == "$GUEST_PW" ]] \
  || die "키체인에 저장한 Windows 암호를 다시 읽어 보니 달라서 멈춥니다."
if [[ -n $VM_PW ]]; then
  "$SECURITY" add-generic-password -U -s "$KC_VM" -a vm -l "VMShare – VM 암호" -w "$VM_PW" \
    || die "키체인에 VM 암호를 저장하지 못했습니다."
  [[ "$("$SECURITY" find-generic-password -s "$KC_VM" -a vm -w 2>/dev/null)" == "$VM_PW" ]] \
    || die "키체인에 저장한 VM 암호를 다시 읽어 보니 달라서 멈춥니다."
else
  "$SECURITY" delete-generic-password -s "$KC_VM" -a vm >/dev/null 2>&1
fi

# Windows 폴더 미리 만들기 (프로그램도 시작할 때 다시 확인함)
for d in "$GUEST_ROOT\\맥으로 보내기" "$GUEST_ROOT\\맥에서 온 파일" "$GUEST_ROOT\\보낸 파일 보관함" \
         "$GUEST_ROOT\\.vmshare-work" "$GUEST_ROOT\\.vmshare-work\\in" "$GUEST_ROOT\\.vmshare-work\\out"; do
  vmrun_guest directoryExistsInGuest "$d"
  exists_out || vmrun_guest createDirectoryInGuest "$d" || die "Windows 폴더를 만들지 못했습니다: $d"
done
unset GUEST_PW VM_PW

mkdir -p -- "$APP_DIR" "$HOME/Library/LaunchAgents" "${LOG:h}" \
            "$MAC_ROOT/윈도우로 보내기" "$MAC_ROOT/윈도우에서 온 파일" "$MAC_ROOT/보낸 파일 보관함" \
  || die "폴더를 만들 수 없습니다."
chmod -- 700 "$APP_DIR" "$MAC_ROOT" "$MAC_ROOT/윈도우로 보내기" "$MAC_ROOT/윈도우에서 온 파일" "$MAC_ROOT/보낸 파일 보관함"
cp -f -- "$SRC_DIR/vmshare.sh" "$APP_DIR/vmshare.sh" && chmod -- 700 "$APP_DIR/vmshare.sh" \
  || die "프로그램을 복사하지 못했습니다."
xattr -d com.apple.quarantine "$APP_DIR/vmshare.sh" 2>/dev/null
[[ ${KEEP_DAYS:-7} == <0-3650> ]] || KEEP_DAYS=7
{
  print -r -- "# VMShare 설정 (install.sh가 만든 파일 — 암호는 여기 없고 맥 키체인에 있습니다)"
  print -r -- "VMRUN=${(qq)VMRUN}"
  print -r -- "VMX=${(qq)VMX}"
  print -r -- "GUEST_USER=${(qq)GUEST_USER}"
  print -r -- "GUEST_ROOT=${(qq)GUEST_ROOT}"
  print -r -- "INTERVAL=${INTERVAL:-5}         # 몇 초마다 확인할지"
  print -r -- "STABLE_SECS=${STABLE_SECS:-3}      # 저장이 끝난 뒤 몇 초 기다렸다 보낼지"
  print -r -- "MIN_FREE_MB=${MIN_FREE_MB:-2048}   # 맥 남은 공간이 이보다 적으면 받기 멈춤"
  print -r -- "KEEP_DAYS=${KEEP_DAYS:-7}          # 보낸 원본을 '보낸 파일 보관함'에 며칠 둘지 (0이면 1시간 안에 지움)"
} >| "$CONFIG" || die "설정 파일을 쓰지 못했습니다."
chmod -- 600 "$CONFIG"

: >> "$HOME/Library/Logs/VMShare.err.log"; : >> "$LOG"
chmod -- 600 "$HOME/Library/Logs/VMShare.err.log" "$LOG"

# 6. 실행 방식 고르기와 시작 ────────────────────────────────
step "6/6 실행 방식 고르기와 시작"
APPLET="$HOME/Applications/VMShare 지금 옮기기.app"   # 예전 앱 (메뉴 막대 앱을 만들 수 없을 때만 씀)
BAR_APP="$HOME/Applications/VMShare.app"              # 메뉴 막대 앱
integer BAR_OK=0
say "  1) 필요할 때만 (권장) — 메뉴 막대의 VMShare 아이콘에서 [지금 옮기기]를 누르거나 파일을 끌어 놓으면"
say "                          양쪽에 쌓인 파일을 옮기고 멈춥니다. 평소에는 옮기는 프로그램이 돌지 않습니다."
say "  2) 항상 켜 두기       — 로그인하면 자동으로 켜져 5초마다 확인합니다."
def=1; [[ ${RUN_MODE:-} == always ]] && def=2
read -r "ans?  번호를 고르세요 [$def]: " || die "입력이 끝나 멈춥니다."
ans=${ans:-$def}
[[ $ans == (1|2) ]] || die "1이나 2를 골라 다시 실행해 주세요."
if (( ans == 1 )); then RUN_MODE=once; else RUN_MODE=always; fi
print -r -- "RUN_MODE=$RUN_MODE         # once: 필요할 때만(앱) / always: 항상 켜 두기" >> "$CONFIG"

start_lines=$( [[ -f $LOG ]] && wc -l < "$LOG" || print 0 ); start_lines=${start_lines// /}
"$LAUNCHCTL" bootout "gui/$UID/$LABEL" >/dev/null 2>&1      # 예전 실행을 먼저 멈춤
(( TEST_ISOLATED )) || /usr/bin/pkill -x -u $UID VMShare 2>/dev/null   # 켜져 있는 메뉴 막대 앱을 닫음 (새로 바꾸기 전에)
sleep 1

if [[ $RUN_MODE == once ]]; then
  # '항상 켜 두기' 등록을 지우고, 메뉴 막대 앱을 만듦 (앱은 버튼과 화면만 맡고, 옮기기는 vmshare.sh --once가 함)
  rm -f -- "$PLIST"
  mkdir -p -- "$HOME/Applications" || die "앱 폴더를 만들지 못했습니다."
  rm -rf -- "$APPLET"
  say "  메뉴 막대 앱을 이 맥에서 만드는 중입니다 (1분쯤 걸려요)..."
  # 명령어 도구가 없으면 swiftc가 '설치하시겠습니까?' 창을 띄우므로, 먼저 확인하고 없으면 바로 예전 앱으로
  if (( ! TEST_ISOLATED )) && ! { /usr/bin/xcode-select -p >/dev/null 2>&1 && /usr/bin/xcrun --find swiftc >/dev/null 2>&1 }; then
    print -r -- "Xcode 또는 명령어 도구가 설치되어 있지 않음" >| "$APP_DIR/build.log"
  elif VMSHARE_SWIFTC=$SWIFTC /bin/zsh -f "$SRC_DIR/app/build.sh" "$BAR_APP" >/dev/null 2>"$APP_DIR/build.log"; then
    BAR_OK=1; rm -f -- "$APP_DIR/build.log"
    say "  → 메뉴 막대 앱을 만들었습니다: ~/Applications/VMShare.app"
  else
    say "  ※ 메뉴 막대 앱을 만들지 못해 예전 방식('VMShare 지금 옮기기' 앱)으로 설치합니다."
    reason=$(grep -m 1 -i "error" "$APP_DIR/build.log" 2>/dev/null); [[ -n $reason ]] || reason=$(tail -n 1 "$APP_DIR/build.log" 2>/dev/null)
    say "    (이유: ${reason[1,200]} — Xcode가 설치되어 있는지 확인해 주세요)"
  fi
fi
if [[ $RUN_MODE == once ]] && (( ! BAR_OK )); then
  rm -rf -- "$BAR_APP"
  as_str() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; print -rn -- "\"$s\"" }   # AppleScript 문자열로
  /usr/bin/osacompile -o "$APPLET" -e \
    "do shell script \"/bin/zsh -f \" & quoted form of $(as_str "$APP_DIR/vmshare.sh") & \" --once >/dev/null 2>>\" & quoted form of $(as_str "$HOME/Library/Logs/VMShare.err.log") & \" &\"" \
    >/dev/null 2>&1 || die "'VMShare 지금 옮기기' 앱을 만들지 못했습니다."
fi
if [[ $RUN_MODE == once ]]; then
  say "  연결 확인 중 (한 번 실행해 봅니다. 보내기 폴더에 쌓인 파일이 있으면 함께 옮기고, 끝나면 알림이 뜹니다)..."
  env -u VMSHARE_CONFIG /bin/zsh -f "$APP_DIR/vmshare.sh" --once >/dev/null 2>>"$HOME/Library/Logs/VMShare.err.log" &!   # 뒤에서 실행 → 설치 화면은 연결만 확인하고 끝남
else
  rm -rf -- "$APPLET" "$BAR_APP"
  xml() { local s=${1//&/&amp;}; s=${s//</&lt;}; s=${s//>/&gt;}; print -rn -- "$s" }
  cat >| "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/zsh</string>
    <string>-f</string>
    <string>$(xml "$APP_DIR/vmshare.sh")</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>LANG</key><string>ko_KR.UTF-8</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>ProcessType</key><string>Background</string>
  <key>StandardErrorPath</key><string>$(xml "$HOME/Library/Logs/VMShare.err.log")</string>
</dict>
</plist>
EOF
  chmod -- 600 "$PLIST"
  "$LAUNCHCTL" bootstrap "gui/$UID" "$PLIST" 2>/dev/null || "$LAUNCHCTL" load -w "$PLIST" 2>/dev/null \
    || die "자동 실행 등록에 실패했습니다."
  say "  연결 확인 중..."
fi

ok=0
for i in {1..20}; do
  if tail -n +$(( start_lines + 1 )) "$LOG" 2>/dev/null | grep -q -e "Windows와 연결됨"; then ok=1; break; fi
  sleep 1
done

say ""
say "──────────────────────────────────────────"
if (( ok )); then say " ✔ 설치 완료 — Windows 연결 확인됨"
else say " ✔ 설치 완료 (Windows 연결은 확인하지 못했습니다: tail ~/Library/Logs/VMShare.log)"; fi
say "──────────────────────────────────────────"
say " 맥 → Windows : ~/VMShare/윈도우로 보내기  →  $GUEST_ROOT\\맥에서 온 파일"
say " Windows → 맥 : $GUEST_ROOT\\맥으로 보내기  →  ~/VMShare/윈도우에서 온 파일"
say ""
if [[ $RUN_MODE == once ]] && (( BAR_OK )); then
  say " • 화면 위쪽 메뉴 막대에 ⇄ 모양 VMShare 아이콘이 생깁니다. 누르면 창이 열립니다."
  say "   - 맥 → Windows: 창에 파일을 끌어 놓으면 복사해서 바로 보냅니다(원본은 그대로)."
  say "   - Windows → 맥: Windows에서 '맥으로 보내기' 폴더에 넣은 뒤, 창에서 [지금 옮기기]를 누릅니다."
  say "   - 맥을 다시 켜도 아이콘이 나오게 하려면: 창의 톱니바퀴 → '로그인할 때 자동으로 열기'."
elif [[ $RUN_MODE == once ]]; then
  say " • 보내기 폴더에 파일을 넣은 뒤 'VMShare 지금 옮기기' 앱을 누르면 양쪽 파일을 옮깁니다."
  say "   앱 위치: 홈 폴더의 '응용 프로그램' (Finder가 열립니다 — Dock에 끌어다 두면 편합니다)"
  say "   끝나면 알림으로 결과를 알려 주고 스스로 꺼집니다. Windows가 꺼져 있으면 알림만 띄우고 끝납니다."
else
  say " • 보내기 폴더에 넣으면 몇 초 뒤 상대편으로 '옮겨집니다'."
  say " • 메뉴 막대 앱을 로그인 항목으로 켜 두었다면 시스템 설정 › 일반 › 로그인 항목에서 VMShare를 지워 주세요."
  say " • '백그라운드 항목이 추가됨(zsh)' 알림이 뜰 수 있습니다. 정상이며, 끄면 작동하지 않습니다."
fi
say " • 상대편 사본이 원본과 똑같은지 확인한 뒤, 원본은 지우지 않고 '보낸 파일 보관함'으로 옮깁니다."
say "   보관함의 파일은 ${KEEP_DAYS:-7}일 뒤 자동으로 지워집니다."
say " • 열려 있는 파일은 닫은 뒤에 옮겨집니다. 보내기 전에 저장하고 닫으세요."
say " • Windows에서 폴더를 보낼 때 하위 폴더가 있으면 ZIP으로 압축해서 넣어 주세요."
say " • Windows 암호를 바꾸거나 실행 방식을 바꾸려면 이 install.sh를 다시 실행하세요."
say " • 작동 기록 보기: tail -f ~/Library/Logs/VMShare.log"
if [[ $RUN_MODE == once ]] && (( BAR_OK )); then "$OPEN" "$BAR_APP" 2>/dev/null
elif [[ $RUN_MODE == once ]]; then "$OPEN" -R "$APPLET" 2>/dev/null
else "$OPEN" "$MAC_ROOT" 2>/dev/null; fi
