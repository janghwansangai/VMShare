#!/bin/zsh -f
# ─────────────────────────────────────────────────────────────────────────────
# VMShare v2 — 맥 ↔ VMware Fusion Windows 가상 머신 파일 전달 프로그램
# 설치: src/install.sh (README.md 참고)
#
# 네트워크(SMB) 대신 VMware Tools 내부 통로(vmrun 게스트 작업)를 쓰기 때문에
# Windows에서 VPN이 켜져 있어도, 와이파이가 바뀌어도 동작합니다.
# 네트워크 포트를 하나도 열지 않습니다.
#
#   맥      ~/VMShare/윈도우로 보내기        →  Windows  (GUEST_ROOT)\맥에서 온 파일
#   Windows (GUEST_ROOT)\맥으로 보내기        →  맥       ~/VMShare/윈도우에서 온 파일
#
# 무결성 원칙 (자세한 설명: docs/DESIGN.md)
#   1. 검증된 사본 없이는 원본을 지우지 않음 — 보낸 원본은 '보낸 파일 보관함'으로 옮김 (KEEP_DAYS일 뒤 정리)
#   2. 받는 폴더에는 완성된 것만 — 작업 폴더에서 확인한 뒤 이름 바꾸기로 한 번에 들여놓음
#   3. 쓰는 중인 파일은 보내지 않음 — 맥: 두 번 연속 같은 상태 + lsof / Windows: 이름 바꾸기로 '잠근' 뒤 받음
#   4. 상태가 불확실하면 데이터를 남기는 쪽으로 (중복은 허용, 손실은 불허)
#   5. 한 번에 하나만 실행
#   6. Windows 이름 바꾸기는 덮어쓰므로, 새로 만든 빈 폴더 안이나 방금 비어 있음을 확인한 이름으로만 옮김
# 설정: ~/Library/Application Support/VMShare/config   기록: ~/Library/Logs/VMShare.log
# ─────────────────────────────────────────────────────────────────────────────

# ── 실행 환경 고정 ──────────────────────────────────────────────────────────
# zsh가 -f 없이 실행되면 ~/.zshenv의 alias·함수가 끼어듭니다(예: 가짜 cmp가 검증을 늘 성공시킴).
# 그래서 맨 먼저 모두 지웁니다. 앞의 \ 와 builtin은 같은 이름의 alias·함수를 건너뛰게 합니다.
\builtin emulate -R zsh
\builtin unalias -m '*' 2>/dev/null
\builtin unalias -s -m '*' 2>/dev/null
\builtin unfunction -m '*' 2>/dev/null
setopt extended_glob null_glob no_aliases
IFS=$' \t\n\0'
path=(/usr/bin /bin /usr/sbin /sbin); export PATH
umask 077                                   # 새로 만드는 파일·폴더는 나만 읽기
zmodload zsh/datetime zsh/system
zmodload -F zsh/stat b:zstat

# launchd로 실행되면 언어 설정이 비어 있음 → 한글 파일 이름을 바르게 다루도록 UTF-8 지정
if [[ "$(locale charmap 2>/dev/null)" != UTF-8 ]]; then
  unset LC_ALL
  for loc in ko_KR.UTF-8 en_US.UTF-8 C.UTF-8; do
    export LC_CTYPE=$loc
    [[ "$(locale charmap 2>/dev/null)" == UTF-8 ]] && break
  done
fi

# 실행 방식
#  • 항상 켜 두기: LaunchAgent가 로그인할 때 실행 → 계속 감시
#  • 한 번 실행(--once): 메뉴 막대 앱(VMShare.app)이 실행 → 양쪽에 쌓인 파일을 옮기고 스스로 끝남
#  • 상태 보기(--status): 메뉴 막대 앱이 실행 → Windows가 켜져 있는지만 알려 주고 끝남
#    (암호를 쓰지 않고, 파일을 하나도 건드리지 않음 — vmrun list만 실행)
integer ONCE=0 STATUS=0
[[ ${1:-} == --once || -n ${VMSHARE_ONCE:-} ]] && ONCE=1
[[ ${1:-} == --status ]] && { STATUS=1; ONCE=0 }
integer START_AT=$EPOCHSECONDS

# 알림에는 파일 이름을 넣지 않음 (잠금 화면에 개인정보가 든 파일 이름이 보이지 않도록)
notify() {
  [[ -n ${VMSHARE_TEST:-} ]] && return 0
  [[ -x /usr/bin/osascript ]] || return 0
  /usr/bin/osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "VMShare"' \
            -e 'end run' "$1" >/dev/null 2>&1
  return 0
}

if [[ -z $HOME || $HOME != /?* ]]; then
  print -u2 "VMShare: HOME 경로가 올바르지 않습니다."; (( ONCE || STATUS )) || sleep 60; exit 1
fi
CONFIG=${VMSHARE_CONFIG:-"$HOME/Library/Application Support/VMShare/config"}
if [[ ! -r $CONFIG ]]; then
  print -u2 "VMShare: 설정 파일이 없습니다 ($CONFIG). install.sh를 먼저 실행하세요."
  (( ONCE )) && notify "VMShare가 설치되어 있지 않아요. 터미널에서 install.sh를 실행해 주세요"
  (( ONCE || STATUS )) || sleep 60          # launchd가 너무 자주 다시 띄우지 않도록
  exit 1
fi
source "$CONFIG"

: ${INTERVAL:=5} ${STABLE_SECS:=3} ${MIN_FREE_MB:=2048} ${KEEP_DAYS:=7}
: ${KC_GUEST:=VMShare.windows} ${KC_VM:=VMShare.vm}
: ${LOG:="$HOME/Library/Logs/VMShare.log"}
: ${MAC_ROOT:="$HOME/VMShare"}
[[ $INTERVAL == <1-3600> ]]        || INTERVAL=5
[[ $STABLE_SECS == <0-600> ]]      || STABLE_SECS=3
[[ $MIN_FREE_MB == <0-10000000> ]] || MIN_FREE_MB=2048
[[ $KEEP_DAYS == <0-3650> ]]       || KEEP_DAYS=7
(( ONCE && INTERVAL > 2 )) && INTERVAL=2       # 한 번 실행은 빨리 끝나도록 2초 간격
integer MAX_ITEMS=200            # 한 번에 처리할 최대 항목 수
integer MAX_FOLDER_FILES=5000    # Windows에서 받는 폴더 하나의 최대 파일 수
integer MAX_NAME_BYTES=240       # 받는 이름의 최대 길이(바이트) — APFS 한도 255바이트에 " (2)" 붙일 여유
integer GIVEUP_AFTER=10          # 잠근 항목을 이만큼 받지 못하면 '받지 못한 파일' 폴더로 옮겨 둠
integer OWNER_WAIT=3600          # 엑셀·워드 소유 파일(~$)이 이보다 오래 남아 있으면 비정상 종료로 남은 것으로 봄(초)
integer LOOPS=${VMSHARE_LOOPS:-0}          # 시험용: 정해진 횟수만 돌고 끝냄 (0 = 계속)
[[ -n ${VMSHARE_TEST:-} && ${VMSHARE_TEST_GIVEUP:-} == <1-> ]] && GIVEUP_AFTER=$VMSHARE_TEST_GIVEUP
[[ -n ${VMSHARE_TEST:-} && ${VMSHARE_TEST_OWNER_WAIT:-} == <1-> ]] && OWNER_WAIT=$VMSHARE_TEST_OWNER_WAIT

# 하위 폴더 이름은 설정으로 바꿀 수 없게 고정합니다 (설정 파일에 있어도 덮어씀)
MAC_OUT="$MAC_ROOT/윈도우로 보내기"
MAC_IN="$MAC_ROOT/윈도우에서 온 파일"
MAC_SENT="$MAC_ROOT/보낸 파일 보관함"
STATE="$MAC_ROOT/.vmshare"                 # 잠금·받는 중인 사본·완료 표시
GUEST_OUT="$GUEST_ROOT\\맥으로 보내기"
GUEST_IN="$GUEST_ROOT\\맥에서 온 파일"
GUEST_SENT="$GUEST_ROOT\\보낸 파일 보관함"
GW="$GUEST_ROOT\\.vmshare-work"            # Windows 작업 폴더
GW_IN="$GW\\in"                             #   맥 → Windows: 확인이 끝나기 전 사본
GW_OUT="$GW\\out"                           #   Windows → 맥: 잠가 둔 원본
GUEST_FAILED="$GUEST_ROOT\\받지 못한 파일"   # 계속 받지 못했거나 받을 수 없는 항목을 옮겨 두는 곳

typeset -g OUT="" GUEST_PW="" VM_PW="" SIG="" REPLY="" SPLIT_BASE="" SPLIT_EXT=""
typeset -gi RC=0 AUTH_FAIL=0 GUEST_READY=0 RECENT=0 HAS_TEMP=0 HAS_ODD=0 ID_N=0 VERIFY_N=0
typeset -gi SPACE_WATCH=0 SPACE_SHORT=0 SENT=0 GOT=0 LAST_HOURLY=0 CHILD_PID=0 WATCH_PID=0
typeset -gi ONCE_HUNG=0 ACT=0 TOTAL_SENT=0 TOTAL_GOT=0    # ACT: 옮기기·잠그기·보관 등 일을 한 횟수 (한 번 실행이 언제 끝날지 판단)
typeset -gA PREV_SEEN PREV_SIG SENT_SIG FAILN NEXT_TRY NOTED TOLD OWNER_SEEN
typeset -ga INSPECT_ALL

# ── 기록·알림 ────────────────────────────────────────────────────────────────
mkdir -p -- "${LOG:h}"
[[ -f $LOG ]] && chmod -- 600 "$LOG"

log()  { print -r -- "$(strftime '%Y-%m-%d %H:%M:%S' $EPOCHSECONDS) $*" >> "$LOG" }
# 같은 메시지는 10분에 한 번만 기록 (5초마다 기록이 쌓이지 않도록)
note() {
  (( EPOCHSECONDS - ${NOTED[$1]:-0} < 600 )) && return 0
  NOTED[$1]=$EPOCHSECONDS
  log "$1"
}


# ── 설정 안전장치: 경로가 이상하면 아예 시작하지 않음 (엉뚱한 곳을 지우지 않도록) ──
bad_cfg() {
  print -u2 "VMShare: 설정이 안전하지 않아 시작하지 않습니다 — $1"
  log "설정 오류로 중지: $1"
  (( ONCE )) && notify "설정 문제로 시작하지 못했어요 (자세한 내용: VMShare.log)"
  (( LOOPS || ONCE || STATUS )) || sleep 60     # launchd가 너무 자주 다시 띄우지 않도록 (시험·한 번 실행·상태 보기 때는 바로 끝냄)
  exit 1
}
[[ -n $VMX && -n $GUEST_USER && -n $VMRUN && -n $GUEST_ROOT ]] \
  || bad_cfg "VMX / GUEST_USER / VMRUN / GUEST_ROOT 설정이 비어 있습니다"
# 맥: 홈 폴더 바로 아래 한 단계 폴더만. 숨김 폴더·링크·중요한 기본 폴더는 안 됨
[[ $MAC_ROOT == "$HOME"/[^/]## ]] || bad_cfg "MAC_ROOT는 홈 폴더 바로 아래 폴더여야 합니다 ($MAC_ROOT)"
[[ ${MAC_ROOT:t} == .* ]] && bad_cfg "MAC_ROOT에 숨김 폴더(.으로 시작)는 쓸 수 없습니다 ($MAC_ROOT)"
typeset -a DENY_ROOT=(desktop documents downloads library movies music pictures public applications sites)
(( ${DENY_ROOT[(Ie)${(L)MAC_ROOT:t}]} )) && bad_cfg "MAC_ROOT로 ${MAC_ROOT:t} 폴더는 쓸 수 없습니다"
[[ -L $MAC_ROOT ]] && bad_cfg "MAC_ROOT가 바로가기(링크)입니다 ($MAC_ROOT)"
# Windows: 사용자 폴더 안 (C:\Users\<계정>\<폴더>) — C:\ 바로 아래는 다른 계정도 읽을 수 있음(M4)
[[ $GUEST_ROOT == [A-Za-z]:\\[Uu][Ss][Ee][Rr][Ss]\\[^\\]##\\[^\\]## ]] \
  || bad_cfg "GUEST_ROOT는 C:\\Users\\<계정>\\<폴더> 형식이어야 합니다 ($GUEST_ROOT)"
[[ ${GUEST_ROOT#?:} == *[/:\*\?\"\<\>\|]* ]] && bad_cfg "GUEST_ROOT에 쓸 수 없는 글자가 있습니다 ($GUEST_ROOT)"
[[ $GUEST_ROOT == *\\(.|..)(\\*|) ]] && bad_cfg "GUEST_ROOT에 . 이나 .. 를 쓸 수 없습니다 ($GUEST_ROOT)"
[[ ${(L)${${GUEST_ROOT#?:\\[Uu][Ss][Ee][Rr][Ss]\\}%%\\*}} == (public|default|'default user'|'all users') ]] \
  && bad_cfg "GUEST_ROOT로 공용·기본 사용자 폴더는 쓸 수 없습니다 ($GUEST_ROOT)"

# ── 상태 보기(--status): 잠금·작업 폴더·암호 없이 vmrun list만 보고 끝냄 ──────
# 출력: vm=on|off|unknown  /  mac_root=<맥 VMShare 폴더>  (메뉴 막대 앱이 읽음)
if (( STATUS )); then
  integer limit=15 i=0
  [[ -n ${VMSHARE_TEST:-} && ${VMSHARE_TEST_TIMEOUT:-} == <1-> ]] && limit=$VMSHARE_TEST_TIMEOUT
  st=unknown
  if [[ -x $VMRUN ]] && sf=$(mktemp -t vmshare-status 2>/dev/null); then
    "$VMRUN" list >| "$sf" 2>/dev/null </dev/null &
    spid=$!
    while kill -0 $spid 2>/dev/null && (( i++ < limit * 10 )); do sleep 0.1; done
    if kill -0 $spid 2>/dev/null; then
      kill $spid 2>/dev/null; sleep 1; kill -9 $spid 2>/dev/null
    elif wait $spid; then
      st=off
      for l in "${(@f)$(<"$sf")}"; do [[ ${l%$'\r'} == "$VMX" ]] && st=on; done
    fi
    rm -f -- "$sf"
  fi
  print -r -- "vm=$st"
  print -r -- "mac_root=$MAC_ROOT"
  exit 0
fi

# ── 한 번에 하나만 실행 (docs/DESIGN.md H4) ─────────────────────────────────
# 두 개가 함께 돌면 같은 이름을 골라 서로의 사본을 지울 수 있으므로, 잠금을 못 잡으면 바로 끝냅니다.
# 잠금(fcntl)은 이 프로세스가 끝나면 저절로 풀립니다. 잠근 뒤에는 잠금 파일을 다시 열지 않습니다.
mkdir -p -- "$STATE" && chmod -- 700 "$MAC_ROOT" "$STATE" 2>/dev/null
LOCK="$STATE/lock"
: >> "$LOCK" 2>/dev/null
if ! zsystem flock -t 0 -f LOCKFD "$LOCK" 2>/dev/null; then
  print -u2 "VMShare: 이미 실행 중이라 이번 실행은 끝냅니다."
  log "이미 다른 VMShare가 실행 중이라 이번 실행은 끝냄"
  (( ONCE )) && notify "이미 옮기는 중이에요. 잠시 뒤에 다시 눌러 주세요"
  (( LOOPS || ONCE )) || sleep 60     # launchd가 너무 자주 다시 띄우지 않도록
  exit 0
fi

# 기록이 너무 커지면 바꿔 둠 (잠금을 잡은 뒤에 해야 두 실행이 함께 건드리지 않음)
if [[ -f $LOG ]] && (( $(wc -c < "$LOG") > 2000000 )); then
  mv -f -- "$LOG" "$LOG.old"
fi

# 맥 작업 폴더: 검증용 사본 등. 강제 종료로 남은 것이 있을 수 있으므로 시작할 때 비움
WORK="$STATE/work"
rm -rf -- "$WORK"
if ! mkdir -p -- "$WORK" "$STATE/incoming" "$STATE/delivered" "$STATE/fails"; then
  print -u2 "VMShare: 작업 폴더를 만들 수 없습니다 ($STATE)"; (( LOOPS || ONCE )) || sleep 60; exit 1
fi
TMP_OUT="$WORK/out"
# 끝날 때(로그아웃 등) 기다리던 vmrun과 시간 감시도 함께 끝냄 → 주인 없는 vmrun이 남지 않도록
trap '(( CHILD_PID )) && kill $CHILD_PID 2>/dev/null; (( WATCH_PID )) && kill $WATCH_PID 2>/dev/null; rm -rf -- "$WORK"' EXIT
trap 'exit 0' TERM INT HUP

# ── 암호 (맥 키체인) ─────────────────────────────────────────────────────────
get_secret() {   # 서비스 계정 [시험(VMSHARE_TEST=1)·키체인 없는 환경에서 쓸 환경변수 이름]
  if [[ -z ${VMSHARE_TEST:-} ]] && (( $+commands[security] )); then
    security find-generic-password -s "$1" -a "$2" -w 2>/dev/null
  else
    print -rn -- "${(P)3}"
  fi
}
load_creds() {
  GUEST_PW=$(get_secret "$KC_GUEST" "$GUEST_USER" VMSHARE_GUEST_PW)
  VM_PW=$(get_secret "$KC_VM" vm VMSHARE_VM_PW)
}

auth_failed() {
  AUTH_FAIL=1
  log "인증 실패: $1 — Windows 계정 잠김을 막으려고 자동 재시도를 멈춥니다. install.sh를 다시 실행해 암호를 저장하세요."
  notify "$1. 터미널에서 install.sh를 다시 실행해 주세요."
}

# ── 맥 저장 공간 ─────────────────────────────────────────────────────────────
free_mb() {   # → REPLY = 맥(VMShare 폴더 디스크)의 남은 공간(MB). 알 수 없으면 실패
  local avail
  if [[ -n ${VMSHARE_TEST:-} && -n ${VMSHARE_TEST_FREE_FILE:-} && -r $VMSHARE_TEST_FREE_FILE ]]; then
    REPLY=$(<"$VMSHARE_TEST_FREE_FILE"); [[ $REPLY == <-> ]]; return
  fi
  avail=$(df -Pk -- "$MAC_ROOT" 2>/dev/null | awk 'NR==2 {print $4}')
  [[ $avail == <-> ]] || return 1
  REPLY=$(( avail / 1024 ))
}
space_ok() {   # 필요MB → 남은 공간이 그 이상이면 참 (확인할 수 없으면 참)
  free_mb || return 0
  (( REPLY >= $1 ))
}

# ── 시간 제한을 두고 실행 ────────────────────────────────────────────────────
# vmrun이 멈추면 프로그램 전체가 영원히 기다리므로, 정해진 시간이 지나면 끝냅니다.
# SPACE_WATCH=1이면 받는 동안 맥 남은 공간도 봅니다(M2).
# 출력은 $TMP_OUT에 남습니다. 반환값: 명령의 반환값 / 124 시간 초과 / 125 맥 공간 부족으로 멈춤
run_limited() {   # 제한초 명령 [인자...]
  integer limit=$1 rc every=5; shift
  if [[ -n ${VMSHARE_TEST:-} ]]; then
    [[ ${VMSHARE_TEST_TIMEOUT:-} == <1-> ]] && limit=$VMSHARE_TEST_TIMEOUT
    [[ ${VMSHARE_TEST_SPACE_EVERY:-} == <1-> ]] && every=$VMSHARE_TEST_SPACE_EVERY
  fi
  rm -f -- "$WORK/timed_out" "$WORK/space_low"
  "$@" >| "$TMP_OUT" 2>&1 </dev/null &
  CHILD_PID=$!
  ( integer i=0
    while (( i++ < limit )); do
      sleep 1
      kill -0 $CHILD_PID 2>/dev/null || exit 0
      if (( SPACE_WATCH && i % every == 0 )) && ! space_ok $(( MIN_FREE_MB / 2 )); then
        : >| "$WORK/space_low"; break
      fi
    done
    [[ -e $WORK/space_low ]] || : >| "$WORK/timed_out"
    kill $CHILD_PID 2>/dev/null; sleep 5; kill -9 $CHILD_PID 2>/dev/null ) &!
  WATCH_PID=$!
  wait $CHILD_PID; rc=$?
  # 감시는 바로 끝냄 (남겨 두면 나중에 같은 번호를 받은 엉뚱한 프로세스를 끌 수 있음)
  kill $WATCH_PID 2>/dev/null
  CHILD_PID=0 WATCH_PID=0
  if [[ -e $WORK/space_low ]]; then rm -f -- "$WORK/space_low"; return 125; fi
  if [[ -e $WORK/timed_out ]]; then rm -f -- "$WORK/timed_out"; return 124; fi
  return $rc
}

# ── vmrun 호출 ───────────────────────────────────────────────────────────────
vmr() {   # 명령 [인자...]  → OUT, RC
  (( AUTH_FAIL )) && return 1
  local cmd=$1; shift
  local -a a=(-T fusion)
  [[ -n $VM_PW ]] && a+=(-vp "$VM_PW")
  a+=(-gu "$GUEST_USER" -gp "$GUEST_PW")
  integer limit=60
  [[ $cmd == copy* ]] && limit=1800

  run_limited $limit "$VMRUN" "${a[@]}" "$cmd" "$VMX" "$@"; RC=$?
  OUT=$(<"$TMP_OUT")
  (( RC == 124 )) && OUT="시간 초과(${limit}초 동안 응답 없음): $cmd ${OUT}"
  (( RC == 124 && ONCE )) && ONCE_HUNG=1           # 한 번 실행: 응답 없으면 더 붙잡지 않고 멈춤
  (( RC == 125 )) && OUT="맥 저장 공간이 부족해져 받기를 멈춤"

  if (( RC != 0 )); then
    case $OUT in
      (*"Invalid user name or password"*|*"anonymous user"*)
        auth_failed "Windows 계정 이름이나 암호가 맞지 않습니다" ;;
      (*"Incorrect password"*)
        auth_failed "가상 머신 암호(VM 암호)가 맞지 않습니다" ;;
    esac
    return 1
  fi
  return 0
}

vm_running() {   # 0 켜져 있음 / 1 꺼져 있음 / 2 vmrun이 응답하지 않음
  run_limited 30 "$VMRUN" list
  (( $? == 124 )) && return 2
  local l
  for l in "${(@f)$(<"$TMP_OUT")}"; do
    [[ ${l%$'\r'} == "$VMX" ]] && return 0
  done
  return 1
}

# ── Windows 쪽 파일 다루기 ───────────────────────────────────────────────────
# 반환값: 0 있음 / 1 없음 / 2 확인 실패
# 실제 VM에서 확인: directoryExists는 파일을, fileExists는 폴더를 "없음"으로 봄 → 이름이 비었는지는 둘 다 봐야 함
# 확인 자체가 실패했는데 '없음'으로 잘못 읽으면 덮어쓸 수 있으므로, 오류 줄이 없고
# 마지막 줄이 정해진 문구일 때만 인정합니다.
exists_answer() {   # 종류(file|directory) → OUT을 읽어 0 있음 / 1 없음 / 2 모름
  local o=${OUT//$'\r'/} last
  [[ $'\n'$o == *$'\n'[[:space:]]#Error* ]] && return 2
  last=${${${o%%[[:space:]]#}##*$'\n'}##[[:space:]]#}
  [[ $last == "The $1 exists"(.|) ]] && return 0
  [[ $last == "The $1 does not exist"(.|) ]] && return 1
  return 2
}
guest_dir_exists() {
  vmr directoryExistsInGuest "$1"
  (( AUTH_FAIL )) && return 2
  exists_answer directory
}
guest_file_exists() {
  vmr fileExistsInGuest "$1"
  (( AUTH_FAIL )) && return 2
  exists_answer file
}
guest_exists() {
  guest_dir_exists "$1"; local r=$?
  (( r == 1 )) || return $r
  guest_file_exists "$1"
}
guest_kind() {   # Windows경로 → REPLY = file / dir / none (확인 실패면 반환값 1)
  local err
  guest_dir_exists "$1"; local r=$?
  (( r == 0 )) && { REPLY=dir; return 0 }
  (( r == 2 )) && return 1
  guest_file_exists "$1"; r=$?
  (( r == 0 )) && { REPLY=file; return 0 }
  (( r == 2 )) && return 1
  REPLY=none; return 0
}

guest_list() {   # 폴더 → reply 배열
  reply=()
  vmr listDirectoryInGuest "$1" || return 1
  local line
  for line in "${(@f)OUT}"; do
    line=${line%$'\r'}
    [[ -z $line || $line == "Directory list:"* ]] && continue
    reply+=("$line")
  done
  return 0
}

# 이름 바꾸기(옮기기). 실패로 보고되면 실제로 어떻게 됐는지 확인합니다 (H1).
# 반환: 0 옮겨짐 / 1 확실히 안 옮겨짐(원래 자리에 그대로) / 2 알 수 없음
guest_move() {   # 원래경로 새경로
  vmr renameFileInGuest "$1" "$2" && return 0
  (( AUTH_FAIL )) && return 2
  local err=$OUT a b
  guest_kind "$2" || { OUT=$err; return 2 }; b=$REPLY
  guest_kind "$1" || { OUT=$err; return 2 }; a=$REPLY
  OUT=$err
  [[ $b != none && $a == none ]] && return 0
  [[ $b == none && $a != none ]] && return 1
  return 2
}

# 비어 있을 때만 폴더를 지움 (Windows 쪽에서는 재귀 삭제를 쓰지 않기 위해)
guest_rmdir_empty() {
  guest_list "$1" || return 1
  (( ${#reply} == 0 )) || { OUT="폴더가 비어 있지 않음"; return 1 }
  vmr deleteDirectoryInGuest "$1"
}
# 맥 → Windows 작업 폴더(GW_IN\<id>)만 지움 — 우리가 만들고 채운 폴더이고, 맥 원본은 그대로 있음
guest_drop_work() { vmr deleteDirectoryInGuest "$1" }

# ── 이름 처리 ────────────────────────────────────────────────────────────────
is_junk() { [[ $1 == (.DS_Store|._*|Thumbs.db|[Dd]esktop.ini|.localized) ]] }
is_temp() { [[ $1 == ('~$'*|*.crdownload|*.part|*.partial|*.download|*.tmp|*.TMP|*.temp) ]] }
skip_top() { [[ $1 == .* ]] || is_junk "$1" || is_temp "$1" }
is_id()   { [[ $1 == <->-<->-<-> ]] }                 # 이 프로그램이 만든 작업 이름 (<시각>-<pid>-<번호>)
new_id()  { (( ID_N++ )); REPLY="$EPOCHSECONDS-$$-$ID_N" }
name_bytes() { setopt local_options no_multibyte; REPLY=${#1} }

# Windows(게스트)에서 온 이름이 맥에서 안전한지 — 경로 탈출(../, /) 차단
safe_guest_name() {
  local n=$1
  [[ -n $n && $n != (.|..) ]] || return 1
  [[ $n == *[/\\]* ]] && return 1
  [[ $n == *[[:cntrl:]]* ]] && return 1
  [[ $n == *'^%'* ]] && return 1        # vmrun은 ':'를 '^%'로 바꿔 저장함 → 다시 읽을 때 어떻게 될지 몰라 받지 않음
  name_bytes "$n"; (( REPLY <= MAX_NAME_BYTES )) || return 1
  return 0
}

split_name() {   # 이름 폴더여부 → SPLIT_BASE, SPLIT_EXT
  if [[ $2 != 1 && $1 == ?*.?* ]]; then
    SPLIT_BASE=${1%.*}; SPLIT_EXT=.${1##*.}
  else
    SPLIT_BASE=$1; SPLIT_EXT=""
  fi
}

# 맥 파일 이름 → Windows에서 쓸 수 있는 이름 (한글 자모 분리 방지 + 금지 문자·예약어 처리)
# vmrun은 금지 문자를 거부하지 않고 다른 글자로 바꿔 저장하므로(실제 VM에서 확인), 여기서 직접 정리합니다.
win_name() {
  local s=$1 t stem
  if (( $+commands[iconv] )) && t=$(print -rn -- "$s" | iconv -f UTF-8-MAC -t UTF-8 2>/dev/null) && [[ -n $t ]]; then
    s=$t
  elif (( $+commands[perl] )) && t=$(perl -CSA -MUnicode::Normalize -e 'print NFC($ARGV[0])' -- "$s" 2>/dev/null) && [[ -n $t ]]; then
    s=$t
  fi
  s=${s//[[:cntrl:]]/_}
  s=${s//[\\\/:*?\"<>|]/_}
  s=${s%%[. ]#}
  [[ -z $s ]] && s=_
  stem=${s%%.*}
  [[ ${(U)stem} == (CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9]) ]] && s="_$s"
  REPLY=$s
}

local_unique() {   # 폴더 이름 폴더여부 → REPLY = 겹치지 않는 경로
  local dir=$1 name=$2; integer n=2
  if [[ ! -e "$dir/$name" && ! -L "$dir/$name" ]]; then REPLY="$dir/$name"; return 0; fi
  split_name "$name" "$3"
  while [[ -e "$dir/$SPLIT_BASE ($n)$SPLIT_EXT" || -L "$dir/$SPLIT_BASE ($n)$SPLIT_EXT" ]]; do (( n++ )); done
  REPLY="$dir/$SPLIT_BASE ($n)$SPLIT_EXT"
}

guest_unique() {   # 폴더 이름 폴더여부 → REPLY = 파일도 폴더도 없는 이름 (Windows는 대소문자 구분 안 함)
  local dir=$1 name=$2 cand; integer n=2 r
  guest_exists "$dir\\$name"; r=$?
  (( r == 1 )) && { REPLY=$name; return 0 }
  (( r == 2 )) && return 1
  split_name "$name" "$3"
  while (( n < 300 )); do
    cand="$SPLIT_BASE ($n)$SPLIT_EXT"
    guest_exists "$dir\\$cand"; r=$?
    (( r == 1 )) && { REPLY=$cand; return 0 }
    (( r == 2 )) && return 1
    (( n++ ))
  done
  return 1
}

# ── 재시도 간격 늘리기 (같은 파일이 계속 실패해도 과부하·기록 폭주가 없도록) ──
can_try() { (( EPOCHSECONDS >= ${NEXT_TRY[$1]:-0} )) }
mark_fail() {
  integer n=$(( ${FAILN[$1]:-0} + 1 )) d
  FAILN[$1]=$n
  d=$(( INTERVAL << (n < 6 ? n : 6) ))
  (( d > 300 )) && d=300
  NEXT_TRY[$1]=$(( EPOCHSECONDS + d ))
  (( n == 5 )) && notify "옮기지 못하고 있는 파일이 있어요. 파일이 열려 있다면 닫아 주세요 (자세한 내용: VMShare.log)"
  return 0
}
mark_ok() { FAILN[$1]=0; NEXT_TRY[$1]=0 }

# ── 맥 쪽 상태 ───────────────────────────────────────────────────────────────
# SIG: 개수·크기·파일의 최근 수정 시각·이름 목록 체크섬. 폴더의 수정 시각과 .DS_Store 같은 쓰레기 파일은
# 빼서, Finder가 폴더를 열기만 해도 상태가 바뀌는 일이 없게 합니다(M1).
# RECENT(방금 수정됨), HAS_TEMP(임시 파일), HAS_ODD(링크·특수 파일)
mac_sig() {
  local -a items=( "$1" "$1"/**/*(DN) ) parts
  local f; local -A h
  integer cnt=0 size=0 newest=0
  HAS_TEMP=0 HAS_ODD=0
  for f in "${items[@]}"; do
    is_junk "${f:t}" && continue
    zstat -L -H h -- "$f" 2>/dev/null || continue
    (( cnt++ ))
    if [[ -L $f ]] || [[ ! -f $f && ! -d $f ]]; then HAS_ODD=1; fi
    if [[ -f $f && ! -L $f ]]; then
      (( size += h[size] ))
      (( h[mtime] > newest )) && newest=$h[mtime]
      parts+=("${f#"$1"}:$h[size]:$h[mtime]")
    else
      parts+=("${f#"$1"}/")
    fi
    is_temp "${f:t}" && HAS_TEMP=1
  done
  SIG="$cnt:$size:$newest:$(print -r -- "${(pj:\n:)parts}" | cksum)"
  # 수정 시각이 미래인 파일(카메라·압축 파일에서 온 것)은 시각으로 판단할 수 없으므로
  # '두 번 연속 같은 상태 + lsof'에만 맡김 (예전에는 영원히 '방금 수정됨'이라 안 보내졌음)
  RECENT=0
  (( newest <= EPOCHSECONDS && EPOCHSECONDS - newest < STABLE_SECS )) && RECENT=1
  return 0
}

# 맥에서 어떤 프로그램이 열어 둔 파일이 있으면 참 (lsof). 확인이 늦어지면 '사용 중'으로 봄
mac_in_use() {
  [[ -x /usr/sbin/lsof ]] || return 1
  integer rc
  if [[ -d $1 ]]; then run_limited 60 /usr/sbin/lsof -Fp +D "$1"; rc=$?
  else run_limited 60 /usr/sbin/lsof -Fp -- "$1"; rc=$?; fi
  (( rc == 124 || rc == 125 )) && return 0
  local o=$(<"$TMP_OUT")
  [[ $'\n'$o == *$'\n'p* ]]          # -Fp 출력에서 'p<번호>' 줄 = 열어 둔 프로세스
}

# 받은 파일에 '인터넷에서 받은 파일' 표시 → 맥 Gatekeeper가 실행 전에 검사
quarantine() {
  (( $+commands[xattr] )) || return 0
  local v f
  v=$(printf '0083;%x;VMShare;' $EPOCHSECONDS)
  for f in "$1" "$1"/**/*(DN); do
    [[ -L $f ]] && continue
    xattr -w com.apple.quarantine "$v" "$f" 2>/dev/null
  done
  return 0
}

verify_path() { (( VERIFY_N++ )); REPLY="$WORK/verify.$VERIFY_N"; rm -rf -- "$REPLY" }

# ── 보관함 ───────────────────────────────────────────────────────────────────
# 보낸 원본은 지우지 않고 '보낸 파일 보관함/<시각>_<번호>/원래 이름'으로 옮김 (원칙 1)
archive_time() {   # 보관함 폴더 이름 → REPLY = 만든 시각(epoch). 형식이 다르면(사용자가 만든 것) 실패
  [[ $1 == [0-9](#c4)-[0-9](#c2)-[0-9](#c2)_[0-9](#c6)_<-> ]] || return 1
  strftime -r -s REPLY '%Y-%m-%d_%H%M%S' "${1%_*}" 2>/dev/null
}
mac_archive() {   # 맥경로 → 보관함으로 옮김
  local stamp d; integer n=1
  strftime -s stamp '%Y-%m-%d_%H%M%S' $EPOCHSECONDS
  mkdir -p -- "$MAC_SENT" || return 1
  until mkdir -- "$MAC_SENT/${stamp}_$n" 2>/dev/null; do (( n++ >= 999 )) && return 1; done
  d="$MAC_SENT/${stamp}_$n"
  if mv -- "$1" "$d/" && [[ ! -e $1 && ! -L $1 ]]; then return 0; fi
  rmdir -- "$d" 2>/dev/null
  return 1
}
guest_archive() {   # Windows경로(GW_OUT\<id>\이름) → '보낸 파일 보관함\<시각>_<번호>\이름' (원칙 6의 가)
  local stamp d name=${1##*\\}; integer n=1 r
  strftime -s stamp '%Y-%m-%d_%H%M%S' $EPOCHSECONDS
  until vmr createDirectoryInGuest "$GUEST_SENT\\${stamp}_$n"; do   # 이미 있으면 실패하므로 '새 빈 폴더'가 보장됨
    (( AUTH_FAIL || n++ >= 20 )) && { OUT="보관함 폴더를 만들지 못함 — $OUT"; return 2 }
  done
  d="$GUEST_SENT\\${stamp}_$n"
  guest_move "$1" "$d\\$name"; r=$?
  (( r == 1 )) && guest_rmdir_empty "$d"
  return $r
}

# ── 맥 → Windows (흐름 A) ────────────────────────────────────────────────────
push_file() {   # 맥경로 Windows경로 — 보낸 뒤 다시 읽어 와 내용 비교
  vmr copyFileFromHostToGuest "$1" "$2" || return 1
  verify_path; local v=$REPLY
  if ! vmr copyFileFromGuestToHost "$2" "$v" || [[ ! -f $v || -L $v ]]; then rm -rf -- "$v"; return 1; fi
  if ! cmp -s -- "$1" "$v"; then
    OUT="검증 실패(Windows에 도착한 내용이 원본과 다름)"; rm -rf -- "$v"; return 1
  fi
  rm -rf -- "$v"
  return 0
}

push_dir() {   # 맥폴더 Windows폴더 — Windows폴더는 새로 만듦(이미 있으면 실패, 있는 폴더를 쓰지 않음)
  vmr createDirectoryInGuest "$2" || return 1
  local p base; local -A used; integer n isd
  for p in "$1"/*(DN); do
    is_junk "${p:t}" && continue
    isd=0; [[ -d $p ]] && isd=1
    win_name "${p:t}"; base=$REPLY
    if [[ -n ${used[${(L)base}]} ]]; then        # Windows는 대소문자 구분 없음 → 겹치면 (2)
      split_name "$base" $isd; n=2
      while [[ -n ${used[${(L)SPLIT_BASE} ($n)${(L)SPLIT_EXT}]} ]]; do (( n++ )); done
      base="$SPLIT_BASE ($n)$SPLIT_EXT"
    fi
    used[${(L)base}]=1
    if (( isd )); then push_dir "$p" "$2\\$base" || return 1
    else push_file "$p" "$2\\$base" || return 1; fi
  done
  return 0
}

# 항목 하나를 Windows 작업 폴더에 보내 확인한 뒤 받는 폴더로 들여놓음
# 반환: 0 들여놓음(REPLY = Windows 이름) / 1 못 함(맥 원본은 그대로)
send_one() {   # 맥경로 이름 폴더여부 보내기전상태
  local p=$1 name=$2 before=$4 gw wname final err; integer isdir=$3 r
  new_id; gw="$GW_IN\\$REPLY"
  vmr createDirectoryInGuest "$gw" || { OUT="Windows 작업 폴더를 만들지 못함 — $OUT"; return 1 }
  win_name "$name"; wname=$REPLY
  if (( isdir )); then push_dir "$p" "$gw\\$wname"; r=$?
  else push_file "$p" "$gw\\$wname"; r=$?; fi
  if (( r != 0 )); then err=$OUT; guest_drop_work "$gw"; OUT=$err; return 1; fi

  mac_sig "$p"                                     # 보내는 동안 바뀌거나 열렸으면 들여놓지 않음
  if [[ $SIG != "$before" ]] || mac_in_use "$p"; then
    guest_drop_work "$gw"; OUT="보내는 동안 맥 원본이 바뀌거나 열림"; return 1
  fi
  if ! guest_unique "$GUEST_IN" "$wname" $isdir; then
    err=$OUT; guest_drop_work "$gw"; OUT="Windows 받는 폴더의 이름 확인 실패 — $err"; return 1
  fi
  final=$REPLY
  guest_move "$gw\\$wname" "$GUEST_IN\\$final"; r=$?     # 원칙 6의 (나): 방금 비어 있음을 확인한 이름
  if (( r == 0 )); then
    guest_rmdir_empty "$gw" || note "빈 Windows 작업 폴더는 나중에 정리합니다"
    REPLY=$final; return 0
  fi
  err=$OUT
  (( r == 1 )) && guest_drop_work "$gw"            # 확실히 안 옮겨짐 → 작업 폴더만 정리
  # r == 2(알 수 없음): 작업 폴더는 나중에 복구가 정리, 맥 원본은 그대로 → 최악은 중복
  OUT="받는 폴더로 들여놓지 못함 — $err"
  return 1
}

process_outbox() {
  [[ -d $MAC_OUT ]] || mkdir -p -- "$MAC_OUT"
  local p name key before final; local -A now; integer isdir count=0
  for p in "$MAC_OUT"/*(N); do
    (( AUTH_FAIL )) && break
    (( count++ >= MAX_ITEMS )) && break
    name=${p:t}
    skip_top "$name" && continue
    [[ -L $p ]] && continue
    if [[ -d $p ]]; then isdir=1
    elif [[ -f $p ]]; then isdir=0
    else continue; fi

    mac_sig "$p"; before=$SIG
    now[$name]=$SIG
    (( RECENT )) && continue                              # 아직 저장·복사 중일 수 있음 → 다음에
    if (( HAS_TEMP )); then                               # 조용히 영원히 기다리지 않도록 이유를 남김
      note "임시 파일이 들어 있어 기다림: $name (안의 .tmp·~\$ 같은 파일을 지우거나 저장을 마치면 보냄)"
      continue
    fi
    if (( HAS_ODD )); then
      note "보내지 않음: '$name' 안에 바로가기(심볼릭 링크)나 특수 파일이 있습니다. 실제 파일로 바꿔 넣어 주세요."
      continue
    fi
    [[ ${PREV_SIG[$name]} == "$SIG" ]] || continue        # 두 번 연속 같은 상태일 때만 (H2)
    [[ ${SENT_SIG[$name]} == "$SIG" ]] && continue        # 이미 보냈지만 보관함으로 옮기지 못한 것
    key="o:$name:$SIG"
    can_try "$key" || continue
    if mac_in_use "$p"; then                              # 어떤 프로그램이 열어 두었음 (H2)
      note "맥에서 아직 사용 중이라 기다림: $name"; continue
    fi

    if send_one "$p" "$name" $isdir "$before"; then
      final=$REPLY
      mark_ok "$key"; (( SENT++, ACT++ ))
      if [[ $final == "$name" ]]; then log "→ 윈도우로 보냄: $name"
      else log "→ 윈도우로 보냄: $name (Windows 이름: $final)"; fi
      mac_sig "$p"
      if [[ $SIG != "$before" ]]; then
        log "보낸 뒤 맥 원본이 또 바뀌어 보관함으로 옮기지 않음(바뀐 내용은 다음에 다시 보냄): $name"
      elif ! mac_archive "$p"; then
        SENT_SIG[$name]=$before
        log "보냈지만 맥 원본을 보관함으로 옮기지 못함 — 같은 상태로는 다시 보내지 않습니다: $name"
      fi
    else
      (( AUTH_FAIL )) || mark_fail "$key"
      note "보내기 실패(맥 원본 유지, 잠시 뒤 다시 시도): $name — ${OUT[1,300]}"
    fi
  done
  PREV_SIG=( "${(@kv)now}" )
  return 0
}

# ── Windows → 맥 (흐름 B) ────────────────────────────────────────────────────
pull_file() {   # Windows경로 맥경로 — 두 번 읽어 같은지 확인, 받는 동안 맥 공간 감시(M2)
  local v; integer rc; local -A h
  # 공간 때문에 실패하면 SPACE_SHORT=1 (이런 실패는 '계속 받지 못함' 횟수에 넣지 않고 기다림)
  space_ok $MIN_FREE_MB || { SPACE_SHORT=1; OUT="맥 저장 공간이 ${MIN_FREE_MB}MB보다 적음"; return 1 }
  SPACE_WATCH=1; vmr copyFileFromGuestToHost "$1" "$2"; rc=$?; SPACE_WATCH=0
  (( RC == 125 )) && SPACE_SHORT=1
  if (( rc != 0 )) || [[ ! -f $2 || -L $2 ]]; then rm -rf -- "$2"; return 1; fi
  zstat -L -H h -- "$2" 2>/dev/null
  if ! space_ok $(( ${h[size]:-0} / 1048576 + MIN_FREE_MB )); then   # 확인용으로 한 번 더 받을 자리
    SPACE_SHORT=1; rm -rf -- "$2"; OUT="맥 저장 공간이 부족해 확인용으로 한 번 더 받지 못함"; return 1
  fi
  verify_path; v=$REPLY
  SPACE_WATCH=1; vmr copyFileFromGuestToHost "$1" "$v"; rc=$?; SPACE_WATCH=0
  (( RC == 125 )) && SPACE_SHORT=1
  if (( rc != 0 )) || [[ ! -f $v || -L $v ]]; then rm -rf -- "$2" "$v"; return 1; fi
  if ! cmp -s -- "$2" "$v"; then
    rm -rf -- "$2" "$v"; OUT="두 번 읽은 내용이 다름(아직 저장 중일 수 있음)"; return 1
  fi
  rm -rf -- "$v"
  return 0
}

# Windows 폴더를 받을 수 있는지 봄. 폴더는 '하위 폴더가 없는 폴더'만 받음(Windows 쪽 재귀 작업을 피하려고)
# reply = 받을 파일 이름(쓰레기 파일 제외), INSPECT_ALL = 전체 목록
# 반환: 0 받을 수 있음 / 1 지금은 안 됨(다시 시도) / 3 받을 수 없는 폴더(이유는 OUT)
inspect_guest_dir() {   # Windows폴더 [pre|post]  (pre: 잠그기 전, post: 잠근 뒤)
  guest_list "$1" || return 1
  INSPECT_ALL=( "${reply[@]}" )
  local -a files; local n; integer r
  (( ${#INSPECT_ALL} <= MAX_FOLDER_FILES )) || { OUT="파일이 너무 많음(${#INSPECT_ALL}개)"; return 3 }
  for n in "${INSPECT_ALL[@]}"; do
    safe_guest_name "$n" || { OUT="안전하지 않은 이름이 들어 있음: ${(q+)n}"; return 3 }
    guest_dir_exists "$1\\$n"; r=$?
    (( r == 2 )) && return 1
    (( r == 0 )) && { OUT="하위 폴더가 있는 폴더는 받지 않습니다. Windows에서 압축(ZIP)해서 넣어 주세요"; return 3 }
    if is_temp "$n"; then
      OUT="아직 쓰는 중인 파일이 들어 있음: $n"
      [[ $2 == post ]] && return 3
      return 1
    fi
    is_junk "$n" || files+=("$n")
  done
  reply=( "${files[@]}" )
  return 0
}

pull_flat_dir() {   # Windows폴더(잠근 것) 맥폴더 → 반환은 inspect_guest_dir와 같음
  local n; local -a names; integer r
  inspect_guest_dir "$1" post; r=$?
  (( r == 0 )) || return $r
  names=( "${reply[@]}" )
  mkdir -p -- "$2" || return 1
  for n in "${names[@]}"; do
    # NTFS는 한글 이름의 두 가지 표기(NFC·NFD)를 다른 파일로 두지만, 맥은 같은 이름으로 봄 → 덮어쓰지 않음
    if [[ -e $2/$n || -L $2/$n ]]; then
      OUT="맥에서 같은 이름으로 보이는 파일이 둘 들어 있음: $n"; return 3
    fi
    pull_file "$1\\$n" "$2/$n" || return 1
  done
  return 0
}

# 받은 사본(incoming/<id>)을 '윈도우에서 온 파일'로 옮김 — 완료 표시(.complete)가 있을 때만
finish_incoming() {   # id
  local inc="$STATE/incoming/$1" f; integer isd ok=1
  [[ -e $inc/.complete ]] || return 1
  [[ -e $STATE/delivered/$1 ]] || : >| "$STATE/delivered/$1" || return 1
  for f in "$inc"/*(DN); do
    [[ ${f:t} == .complete ]] && continue
    isd=0; [[ -d $f ]] && isd=1
    local_unique "$MAC_IN" "${f:t}" $isd
    # -n: 그 사이 같은 이름이 생겼으면 덮어쓰지 않음 → 옮겨졌는지 직접 확인
    if mv -n -- "$f" "$REPLY" && [[ ! -e $f && ! -L $f ]]; then
      quarantine "$REPLY"; log "← 맥으로 받음: ${REPLY:t}"; (( GOT++, ACT++ ))
    else
      ok=0
    fi
  done
  (( ok )) || { OUT="맥 받는 폴더로 옮기지 못함(다음에 다시 시도)"; return 1 }
  rm -rf -- "$inc"
  return 0
}

# 맥 쪽 복구: 완료 표시가 있으면 마저 옮기고, 없으면 미완성이므로 지움
# (미완성이면 Windows 원본은 작업 폴더 GW_OUT\<id>에 그대로 있어 다시 받을 수 있음)
recover_incoming() {
  local d id
  for d in "$STATE"/incoming/*(N/); do
    id=${d:t}; is_id "$id" || continue
    if [[ -e $d/.complete ]]; then
      finish_incoming "$id" || note "지난번 받기를 마저 옮기지 못함(다음에 다시): ${OUT[1,200]}"
    else
      rm -rf -- "$d"
    fi
  done
}

# 잠근 항목(GW_OUT\<id>\이름)을 맥으로 받음
# 반환: 0 맥에 완전한 사본이 있음 / 1 못 함(다시 시도) / 3 받을 수 없는 항목
receive_locked() {   # id 이름
  local id=$1 name=$2 src="$GW_OUT\\$1\\$2" inc="$STATE/incoming/$1" kind; integer r
  SPACE_SHORT=0
  space_ok $MIN_FREE_MB || { SPACE_SHORT=1; OUT="맥 저장 공간이 ${MIN_FREE_MB}MB보다 적음"; return 1 }
  guest_kind "$src" || return 1
  kind=$REPLY
  rm -rf -- "$inc"
  mkdir -p -- "$inc" || { OUT="맥 작업 폴더를 만들지 못함"; return 1 }
  case $kind in
    (dir)  pull_flat_dir "$src" "$inc/$name"; r=$? ;;
    (file) pull_file "$src" "$inc/$name"; r=$? ;;
    (*)    OUT="작업 폴더에서 항목을 찾지 못함"; r=1 ;;
  esac
  if (( r != 0 )); then rm -rf -- "$inc"; return $r; fi
  # 완료 표시: 여기까지 오면 맥에 완전한 사본이 있음 (.complete → delivered 순서로 남김)
  if ! : >| "$inc/.complete" || ! : >| "$STATE/delivered/$id"; then
    rm -f -- "$STATE/delivered/$id"; rm -rf -- "$inc"; OUT="완료 표시를 쓰지 못함"; return 1
  fi
  finish_incoming "$id" || note "받은 파일을 받는 폴더로 옮기지 못함(맥에 안전하게 있음, 다음에 다시): $name"
  return 0
}

# 받을 수 없거나 계속 받지 못한 잠근 항목을, 사용자 눈에 보이는 '받지 못한 파일\<시각>_<번호>\이름'으로 옮겨 둠
# 새로 만든 빈 폴더 안으로만 옮기므로(원칙 6의 가) 덮어쓸 위험이 없음
set_aside() {   # id 이름 사유
  local src="$GW_OUT\\$1\\$2" stamp d; integer n=1 r
  guest_dir_exists "$GUEST_FAILED"; r=$?
  (( r == 2 )) && return 1
  (( r == 1 )) && { vmr createDirectoryInGuest "$GUEST_FAILED" || return 1 }
  strftime -s stamp '%Y-%m-%d_%H%M%S' $EPOCHSECONDS
  until vmr createDirectoryInGuest "$GUEST_FAILED\\${stamp}_$n"; do
    (( AUTH_FAIL || n++ >= 20 )) && return 1
  done
  d="$GUEST_FAILED\\${stamp}_$n"
  guest_move "$src" "$d\\$2"; r=$?
  if (( r != 0 )); then
    (( r == 1 )) && guest_rmdir_empty "$d"
    return 1
  fi
  guest_rmdir_empty "$GW_OUT\\$1"
  rm -f -- "$STATE/fails/$1"; (( ACT++ ))
  log "받지 못해 Windows의 '받지 못한 파일\\${stamp}_$n' 폴더로 옮겨 둠: $2 — $3"
  notify "윈도우에서 받지 못한 파일이 있어요. Windows의 VMShare\\받지 못한 파일 폴더를 확인해 주세요"
  return 0
}
# 작업 폴더 GW_OUT\<id>를 새 이름 GW_OUT\<새 id>로 바꿔 봄 (새 이름이라 덮어쓸 것이 없음)
# 반환: 0 아무 프로그램도 안 열고 있음(REPLY = 새 id) / 1 열려 있거나 확인하지 못함
probe_closed() {   # id
  local old=$1 new; integer r
  new_id; new=$REPLY
  guest_move "$GW_OUT\\$old" "$GW_OUT\\$new"; r=$?
  (( r == 0 )) || return 1      # r == 2(알 수 없음)라도 옮겨졌다면 다음 반복에서 새 id로 다시 봄
  [[ -e $STATE/fails/$old ]] && mv -f -- "$STATE/fails/$old" "$STATE/fails/$new"
  REPLY=$new
  return 0
}
fails_bump() {   # id → REPLY = 지금까지 받지 못한 횟수 (재시작해도 이어지도록 맥 상태 폴더에 기록)
  local f="$STATE/fails/$1" c=""
  [[ -r $f ]] && c=$(<"$f")
  [[ $c == <-> ]] || c=0
  REPLY=$(( c + 1 ))
  print -r -- "$REPLY" >| "$f" 2>/dev/null
  return 0
}

# GW_OUT\<id> 하나: 아직이면 맥으로 받고, 맥에 있으면 Windows 원본을 보관함으로 (중간에 멈췄던 것도 여기서 이어 함)
handle_locked() {   # id
  local id=$1 g="$GW_OUT\\$1" name key="w:$1" why; integer r
  can_try "$key" || return 1
  guest_list "$g" || return 1
  if (( ${#reply} == 0 )); then                         # 빈 작업 폴더 (보관을 마쳤거나 잠그기 실패 뒤 남은 것)
    guest_rmdir_empty "$g"
    [[ -d $STATE/incoming/$id ]] || rm -f -- "$STATE/delivered/$id"
    rm -f -- "$STATE/fails/$id"
    return 0
  fi
  if (( ${#reply} != 1 )) || ! safe_guest_name "$reply[1]"; then
    note "Windows 작업 폴더의 내용이 예상과 달라 건드리지 않음: $g"; mark_fail "$key"; return 1
  fi
  name=$reply[1]
  if [[ ! -e $STATE/delivered/$id ]]; then
    # 실제 VM에서 확인: 엑셀로 연 파일도 '옮기기'는 되므로, 잠갔다고 해서 아무도 안 쓰는 것은 아님.
    # 대신 그런 파일이 든 '폴더'는 옮기기가 거부됨 → 작업 폴더째 새 이름으로 바꿔 보고,
    # 거부되면 어떤 프로그램이 아직 열고 있는 것이므로 받지 않고 기다림 (덜 된 판을 받지 않도록)
    if ! probe_closed "$id"; then
      (( AUTH_FAIL )) || mark_fail "$key"
      note "Windows에서 아직 열려 있어 기다림(닫으면 옮겨짐, 지금은 VMShare\\.vmshare-work 폴더에 안전하게 있음): $name"
      return 1
    fi
    # 새 id로 계속. 실패 횟수(다시 시도 간격)도 이어받음 — 안 그러면 간격이 늘지 않음
    FAILN[w:$REPLY]=${FAILN[$key]:-0}; unset "FAILN[$key]" "NEXT_TRY[$key]"
    id=$REPLY; g="$GW_OUT\\$id"; key="w:$id"
    receive_locked "$id" "$name"; r=$?
    if (( r == 3 )); then                               # 받을 수 없는 항목(잠근 뒤 하위 폴더 발견 등)
      why=$OUT
      set_aside "$id" "$name" "$why" \
        || { mark_fail "$key"; note "받을 수 없는 항목을 옮겨 두지 못함(Windows 작업 폴더에 안전하게 있음): $name — $why" }
      return 1
    fi
    if (( r != 0 )); then
      why=$OUT
      (( AUTH_FAIL )) && return 1
      mark_fail "$key"
      if (( SPACE_SHORT )); then                        # 공간 부족은 기다리면 되므로 횟수에 넣지 않음
        note "받기를 기다림(Windows 원본은 VMShare\\.vmshare-work 폴더에 안전하게 있음): $name — ${why[1,200]}"
        return 1
      fi
      fails_bump "$id"
      if (( REPLY >= GIVEUP_AFTER )); then              # 계속 실패 → 작업 폴더에 숨어 있지 않게 옮겨 둠
        set_aside "$id" "$name" "${REPLY}번 받지 못함 — $why" && return 1
      fi
      note "받기 실패(Windows 원본은 VMShare\\.vmshare-work 폴더에 안전하게 있음, 잠시 뒤 다시 시도): $name — ${why[1,300]}"
      return 1
    fi
    rm -f -- "$STATE/fails/$id"
  fi
  guest_archive "$g\\$name"; r=$?
  if (( r == 0 )); then
    guest_rmdir_empty "$g" || note "빈 Windows 작업 폴더는 나중에 정리합니다"
    rm -f -- "$STATE/delivered/$id"
    mark_ok "$key"; (( ACT++ ))
    return 0
  fi
  (( AUTH_FAIL )) || mark_fail "$key"
  note "Windows 원본을 보관함으로 옮기지 못함(맥에는 이미 받음, 다음에 다시 시도): $name — ${OUT[1,300]}"
  return 1
}

process_locked() {   # 잠가 둔 항목들(GW_OUT\<id>)을 모두 처리
  guest_list "$GW_OUT" || return 1
  local id; local -a ids=( "${reply[@]}" )
  for id in "${ids[@]}"; do
    (( AUTH_FAIL )) && break
    is_id "$id" || continue
    handle_locked "$id"
  done
  return 0
}

# 보내기 폴더의 항목을 작업 폴더로 옮겨 '잠금' — 열린 파일은 Windows가 이름 바꾸기를 거부함 (H3)
# 반환: 0 잠금(REPLY = id) / 1 못 함
lock_one() {   # 이름
  local g; integer r
  new_id; local id=$REPLY
  g="$GW_OUT\\$id"
  vmr createDirectoryInGuest "$g" || { OUT="Windows 작업 폴더를 만들지 못함 — $OUT"; return 1 }
  guest_move "$GUEST_OUT\\$1" "$g\\$1"; r=$?           # 원칙 6의 (가): 방금 만든 빈 폴더 안
  (( r == 0 )) && { REPLY=$id; return 0 }
  (( r == 1 )) && guest_rmdir_empty "$g"               # 안 옮겨짐(열린 파일 등) → 빈 작업 폴더 정리
  # r == 2(알 수 없음): 작업 폴더는 그대로 둠. 실제로 옮겨졌다면 다음 반복에서 이어 받음
  return 1
}

process_inbox() {
  local err
  if ! process_locked || ! guest_list "$GUEST_OUT"; then
    (( AUTH_FAIL )) || note "Windows에 아직 연결할 수 없습니다 (Windows가 켜지는 중이거나 VMware Tools 대기 중) — ${OUT[1,200]}"
    GUEST_READY=0
    return 1
  fi
  local -a names=( "${reply[@]}" )
  local -A now
  local name key owner1 owner2 owner3; integer r count=0

  for name in "${names[@]}"; do
    (( AUTH_FAIL )) && break
    (( count++ >= MAX_ITEMS )) && break
    if skip_top "$name"; then                           # 건너뛰는 이유를 남김 (쓰레기 파일은 조용히)
      if is_temp "$name"; then note "받는 중인 파일 이름이라 기다림(받기가 끝나 이름이 바뀌면 옮겨짐): $name"
      elif [[ $name == .* ]]; then note "점(.)으로 시작하는 이름은 받지 않음(Windows에 그대로 둠): $name"; fi
      continue
    fi
    if ! safe_guest_name "$name"; then
      note "안전하지 않은 이름이라 건너뜀(Windows에 그대로 둠): ${(q+)name}"; continue
    fi
    now[$name]=1
    [[ -n ${PREV_SEEN[$name]} ]] || continue            # 처음 보이면 한 번 쉬었다가 (쓰는 중일 수 있음)
    # 엑셀·워드는 문서를 여는 동안 같은 폴더에 소유 파일 '~$이름'을 둠 (긴 이름은 앞 두 글자,
    # 7글자 이름은 앞 한 글자를 ~$로 바꿈) → 열린 문서는 잠그지도 않음 (보내기 폴더에서 갑자기 사라지지 않도록)
    # 비정상 종료로 소유 파일이 남는 일이 있으므로, OWNER_WAIT보다 오래 남아 있으면 무시하고 진행함
    # (그래도 열려 있다면 받기 전 '폴더째 바꿔 보기'에서 걸러짐)
    owner1='~$'$name; owner2='~$'${name:2}; owner3='~$'${name:1}
    if (( ${names[(Ie)$owner1]} || ${names[(Ie)$owner2]} || ${names[(Ie)$owner3]} )); then
      [[ -n ${OWNER_SEEN[$name]} ]] || OWNER_SEEN[$name]=$EPOCHSECONDS
      if (( EPOCHSECONDS - OWNER_SEEN[$name] < OWNER_WAIT )); then
        note "엑셀·워드에서 열려 있어 기다림(닫으면 옮겨짐): $name"; continue
      fi
      note "엑셀·워드 소유 파일(~\$)이 오래 남아 있어 무시하고 진행(정말 열려 있으면 받기 전 확인에서 기다림): $name"
    else
      unset "OWNER_SEEN[$name]"
    fi
    key="i:$name"
    can_try "$key" || continue
    if ! space_ok $MIN_FREE_MB; then
      note "맥 저장 공간이 ${MIN_FREE_MB}MB보다 적어 받기를 잠시 멈춥니다"
      break
    fi
    guest_kind "$GUEST_OUT\\$name" || continue
    [[ $REPLY == none ]] && continue
    if [[ $REPLY == dir ]]; then                         # 잠그기 전에 받을 수 있는 폴더인지 먼저 봄
      inspect_guest_dir "$GUEST_OUT\\$name" pre; r=$?
      if (( r != 0 )); then
        (( r == 3 )) && note "받지 않음(Windows에 그대로 둠): $name — $OUT"
        (( AUTH_FAIL )) || mark_fail "$key"
        continue
      fi
    fi
    if lock_one "$name"; then
      mark_ok "$key"; (( ACT++ ))
      handle_locked "$REPLY"
    else
      (( AUTH_FAIL )) || mark_fail "$key"
      note "Windows에서 아직 사용 중이라 기다림(파일을 닫으면 옮겨짐): $name — ${OUT[1,200]}"
    fi
  done

  PREV_SEEN=( "${(@kv)now}" )
  return 0
}

# ── Windows 쪽 복구 (연결될 때·1시간마다) ─────────────────────────────────────
recover_guest() {
  local id f; integer r
  if guest_list "$GW_IN"; then
    for id in "${reply[@]}"; do
      is_id "$id" || continue
      # 보내다 멈춘 작업 폴더 — 맥 원본은 보내기 폴더에 그대로 있으므로 지워도 안전
      vmr deleteDirectoryInGuest "$GW_IN\\$id" && log "보내다 멈췄던 Windows 작업 폴더를 정리함 ($id)"
    done
  fi
  for f in "$STATE"/delivered/*(N); do
    id=${f:t}; is_id "$id" || continue
    [[ -d $STATE/incoming/$id ]] && continue
    guest_dir_exists "$GW_OUT\\$id"; r=$?
    (( r == 1 )) && rm -f -- "$f"          # 짝 없는 완료 표시 (Windows 작업 폴더가 확실히 없을 때만)
  done
  for f in "$STATE"/fails/*(N); do
    id=${f:t}; is_id "$id" || continue
    guest_dir_exists "$GW_OUT\\$id"; r=$?
    (( r == 1 )) && rm -f -- "$f"          # 짝 없는 실패 횟수 기록
  done
  return 0
}

# ── 보관함 정리 (KEEP_DAYS가 지난 것) ─────────────────────────────────────────
# Windows 쪽은 재귀 삭제를 쓰지 않음: 파일을 하나씩 지우고, 빈 폴더만 지움. 하위 폴더가 있으면 건너뜀
guest_purge() {   # 보관함\<시각>_<번호>
  local top=$1 n m; local -a items sub
  guest_list "$top" || return 1; items=( "${reply[@]}" )
  for n in "${items[@]}"; do
    guest_kind "$top\\$n" || return 1
    case $REPLY in
      (file) vmr deleteFileInGuest "$top\\$n" || return 1 ;;
      (dir)  guest_list "$top\\$n" || return 1; sub=( "${reply[@]}" )
             for m in "${sub[@]}"; do
               guest_kind "$top\\$n\\$m" || return 1
               [[ $REPLY == file ]] || { OUT="하위 폴더가 있어 건너뜀"; return 1 }
               vmr deleteFileInGuest "$top\\$n\\$m" || return 1
             done
             guest_rmdir_empty "$top\\$n" || return 1 ;;
    esac
  done
  guest_rmdir_empty "$top"
}
cleanup_archives() {
  local e f; local -A h; integer cutoff=$(( EPOCHSECONDS - KEEP_DAYS * 86400 )) t changed
  for e in "$MAC_SENT"/*(N/); do
    archive_time "${e:t}" || continue
    t=$REPLY
    (( t <= cutoff )) || continue
    # 맥 앱(Pages·Office 등)은 옮겨진 문서를 따라가 저장하므로, 보관함에서 고쳐진 파일이 있을 수 있음.
    # 그런 내용은 Windows로 가지 않았으니 지우지 않고 알림
    changed=0
    for f in "$e"/**/*(DN.); do
      zstat -L -H h -- "$f" 2>/dev/null && (( h[mtime] > t + 60 )) && { changed=1; break }
    done
    if (( changed )); then
      note "보관함으로 옮긴 뒤 고친 파일이 있어 지우지 않음: 보낸 파일 보관함/${e:t} (필요하면 다시 보내 주세요)"
      if [[ -z ${TOLD[$e]} ]]; then
        TOLD[$e]=1
        notify "보낸 파일 보관함에 보낸 뒤 고친 파일이 있어요. 필요하면 다시 보내 주세요 (자세한 내용: VMShare.log)"
      fi
      continue
    fi
    rm -rf -- "$e"
  done
  (( GUEST_READY )) || return 0
  guest_list "$GUEST_SENT" || return 0
  local -a boxes=( "${reply[@]}" )
  for e in "${boxes[@]}"; do
    archive_time "$e" || continue
    (( REPLY <= cutoff )) || continue
    guest_purge "$GUEST_SENT\\$e" || note "Windows 보관함 정리 중 건너뜀: $e — ${OUT[1,200]}"
  done
  return 0
}

ensure_dirs() {
  local d; integer r
  for d in "$GUEST_ROOT" "$GUEST_OUT" "$GUEST_IN" "$GUEST_SENT" "$GW" "$GW_IN" "$GW_OUT"; do
    guest_dir_exists "$d"; r=$?
    (( r == 0 )) && continue
    (( r == 2 )) && return 1
    vmr createDirectoryInGuest "$d" || return 1
  done
  return 0
}

# ── 메인 반복 ────────────────────────────────────────────────────────────────
mkdir -p -- "$MAC_OUT" "$MAC_IN" "$MAC_SENT"
chmod -- 700 "$MAC_ROOT" 2>/dev/null
log "VMShare 시작 (가상 머신: ${VMX:t})"
recover_incoming
cleanup_archives
load_creds
if [[ -z $GUEST_PW ]]; then
  AUTH_FAIL=1
  log "키체인에 Windows 암호가 없습니다. install.sh를 실행하세요."
fi

# ── '한 번 실행' 모드 마무리: 결과를 기록하고 알림으로 알려 준 뒤 끝냄 ──────────
# 메뉴 막대 앱이 읽는 결과 파일 (~/VMShare/.vmshare/last-result, 나만 읽기) — 개수와 알림 문구만, 파일 이름·암호 없음
write_result() {   # 결과(done|stopped) 남은수 기다리는수 알림문구
  local f="$STATE/last-result"
  { print -r -- "result=$1"
    print -r -- "sent=$TOTAL_SENT"; print -r -- "got=$TOTAL_GOT"
    print -r -- "left=$2"; print -r -- "waiting=$3"
    print -r -- "message=${4//$'\n'/ }"
    print -r -- "time=$EPOCHSECONDS"
    if [[ ${VMSHARE_RUN_TOKEN:-} == [A-Za-z0-9](#c1,64) ]]; then   # 앱이 이번 실행의 결과인지 확인
      print -r -- "token=$VMSHARE_RUN_TOKEN"
    fi
  } >| "$f.tmp" 2>/dev/null && mv -f -- "$f.tmp" "$f"
  return 0
}

once_finish() {   # 이유
  local p n msg; integer left=0 waiting=0
  for p in "$MAC_OUT"/*(N); do
    skip_top "${p:t}" && continue
    [[ -L $p ]] && continue
    (( left++ ))
  done
  if (( GUEST_READY && ! ONCE_HUNG )) && guest_list "$GUEST_OUT"; then
    for n in "${reply[@]}"; do skip_top "$n" || (( left++ )); done
  fi
  # 잠갔지만 아직 열려 있어(또는 받지 못해) 작업 폴더에서 기다리는 것 — 보내기 폴더에서는 안 보이므로 따로 알림
  if (( GUEST_READY && ! ONCE_HUNG )) && guest_list "$GW_OUT"; then
    for n in "${reply[@]}"; do is_id "$n" && (( waiting++ )); done
  fi
  log "한 번 실행 끝($1): 윈도우로 ${TOTAL_SENT}개, 맥으로 ${TOTAL_GOT}개, 남은 항목 $(( left + waiting ))개"
  (( waiting )) && log "열려 있어 기다리는 파일 ${waiting}개(Windows VMShare\\.vmshare-work 폴더에 안전하게 있음) — 파일을 닫은 뒤 다시 누르면 옮겨짐"
  if (( TOTAL_SENT + TOTAL_GOT )); then msg="윈도우로 ${TOTAL_SENT}개 보내고, 맥으로 ${TOTAL_GOT}개 받았어요"
  else msg="새로 옮긴 파일이 없어요"; fi
  (( waiting )) && msg+=" · Windows에서 열려 있는 파일 ${waiting}개는 닫은 뒤 다시 눌러 주세요(그동안 VMShare 작업 폴더에 안전하게 있어요)"
  (( left )) && msg+=" · 아직 옮기지 못한 항목 ${left}개(자세한 내용: VMShare.log)"
  write_result done $left $waiting "$msg"
  notify "$msg"
  exit 0
}
once_stop() {   # 기록할 말 알림할 말 → 옮기지 않고 끝냄 (파일은 건드리지 않음)
  log "한 번 실행 멈춤: $1"
  write_result stopped 0 0 "$2"
  notify "$2"
  exit 0
}

integer loop=0 r IDLE=0 BEFORE=0 TRIES=0
TOTAL_GOT=$GOT                                         # 시작할 때 복구한 받기도 셈
while true; do
  (( LOOPS && loop++ >= LOOPS )) && break
  (( ONCE && EPOCHSECONDS - START_AT > 1800 )) && once_finish "30분이 지나 멈춤"

  if (( AUTH_FAIL )); then
    (( ONCE )) && once_stop "암호 문제" "암호 문제로 옮기지 못했어요. 터미널에서 install.sh를 다시 실행해 주세요"
    old="$GUEST_PW"$'\0'"$VM_PW"
    load_creds
    if [[ -n $GUEST_PW && "$GUEST_PW"$'\0'"$VM_PW" != "$old" ]]; then
      AUTH_FAIL=0; GUEST_READY=0
      log "새로 저장된 암호로 다시 시도합니다"
    else
      (( LOOPS )) || sleep 30
      continue
    fi
  fi

  if [[ ! -x $VMRUN ]]; then
    (( ONCE )) && once_stop "vmrun 없음: $VMRUN" "VMware Fusion을 찾을 수 없어 옮기지 못했어요"
    note "VMware Fusion의 vmrun을 찾을 수 없습니다: $VMRUN"
    (( LOOPS )) || sleep 60
    continue
  fi

  vm_running; r=$?
  if (( r != 0 )); then
    if (( ONCE )); then
      (( r == 2 )) && once_stop "vmrun이 응답하지 않음" "VMware가 응답하지 않아 옮기지 못했어요. 잠시 뒤 다시 눌러 주세요"
      once_stop "Windows 가상 머신이 꺼져 있어 옮기지 못함" "Windows가 꺼져 있어 옮기지 못했어요. Windows를 켜고 로그인한 뒤 다시 눌러 주세요"
    fi
    if (( r == 2 )); then note "vmrun이 응답하지 않습니다(시간 초과). 잠시 뒤 다시 확인합니다"
    else note "Windows 가상 머신이 꺼져 있어 기다리는 중"; fi
    GUEST_READY=0; PREV_SEEN=()
    (( LOOPS )) || sleep 15
    continue
  fi

  if (( ! GUEST_READY )); then
    if ensure_dirs; then
      GUEST_READY=1; LAST_HOURLY=0                     # 연결되면 복구·정리를 바로 한 번
      note "Windows와 연결됨 — 폴더 감시 중"
    else
      (( AUTH_FAIL )) || note "Windows에 아직 연결할 수 없습니다 — ${OUT[1,200]}"
      # 한 번 실행: VMware가 응답하지 않으면(일시정지 등) 바로 멈춤 — 오래 붙잡지 않도록
      (( ONCE && ONCE_HUNG )) && \
        once_stop "VMware가 응답하지 않음 — ${OUT[1,200]}" "VMware가 응답하지 않아 옮기지 못했어요. Windows가 일시 정지되어 있지 않은지 확인하고 다시 눌러 주세요"
      (( ONCE && ! AUTH_FAIL && ++TRIES >= 5 )) && \
        once_stop "Windows에 연결하지 못함 — ${OUT[1,200]}" "Windows에 연결하지 못했어요. Windows에 로그인했는지 확인하고 다시 눌러 주세요"
    fi
  fi

  if (( GUEST_READY )); then
    SENT=0 GOT=0 BEFORE=$ACT
    mkdir -p -- "$MAC_OUT" "$MAC_IN" "$MAC_SENT" 2>/dev/null   # 사용자가 지웠어도 다시 만듦
    if (( EPOCHSECONDS - LAST_HOURLY >= 3600 )); then
      recover_guest; cleanup_archives; LAST_HOURLY=$EPOCHSECONDS
    fi
    recover_incoming
    process_outbox
    process_inbox
    (( TOTAL_SENT += SENT, TOTAL_GOT += GOT ))
    (( ONCE && ONCE_HUNG )) && once_finish "VMware가 응답하지 않아 멈춤"
    if (( ONCE )); then
      # 할 일이 3번 연속 없으면 끝냄 (새 파일은 두 번 연속 같은 상태를 봐야 하므로 최소 3번은 돎)
      if (( ACT == BEFORE )); then (( IDLE++ )); else IDLE=0; fi
      (( loop >= 3 && IDLE >= 3 )) && once_finish "할 일을 마침"
    else
      (( SENT )) && notify "윈도우로 ${SENT}개 보냈어요"
      (( GOT )) && notify "윈도우에서 파일 ${GOT}개가 도착했어요"
    fi
  fi

  (( ONCE && ! LOOPS )) && (( loop++ ))
  sleep $INTERVAL
done
(( ONCE )) && once_finish "정해진 횟수를 마침"
