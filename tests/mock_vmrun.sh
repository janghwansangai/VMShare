#!/bin/bash
# 시험용 가짜 vmrun: Windows 경로 C:\x\y → $MOCK_ROOT/C/x/y
vp="" gu="" gp=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -T) shift 2;; -vp) vp=$2; shift 2;; -gu) gu=$2; shift 2;; -gp) gp=$2; shift 2;;
    *) break;;
  esac
done
cmd=$1; shift
echo "$cmd $*" >> "$MOCK_ROOT/calls.log"
# MOCK_HANG_CMDS="명령 ...": 응답 없이 멈춤 흉내 (exec로 바꿔서, 이 프로세스를 끄면 멈춘 것도 함께 끝남)
[[ " ${MOCK_HANG_CMDS:-} " == *" $cmd "* ]] && exec sleep 6061
if [[ $cmd == list ]]; then
  echo "Total running VMs: ${MOCK_RUNNING:-1}"; [[ ${MOCK_RUNNING:-1} == 1 ]] && echo "$MOCK_VMX"; exit 0
fi
vmx=$1; shift
[[ "$vmx" == "$MOCK_VMX" ]] || { echo "Error: Cannot open VM: $vmx, unknown file suffix"; exit 255; }
[[ "$vp" == "$MOCK_VP" ]] || { echo "Encrypted virtual machine password: "; echo "Error: Cannot open VM: $vmx, Incorrect password"; exit 255; }
[[ "$gu" == "$MOCK_GU" && "$gp" == "$MOCK_GP" ]] || { echo "Error: Invalid user name or password for the guest OS"; echo "AUTHFAIL" >> "$MOCK_ROOT/authfail.log"; exit 255; }
# 실제 VM에서 생길 수 있는 '불확실한 결과' 흉내 (명령 이름을 띄어 써서 여러 개 지정)
#   MOCK_ERR_CMDS : 아무것도 하지 않고 실패로 보고 (예: 시간 초과, Windows 종료 중)
#   MOCK_LIE_CMDS : 실제로는 해 놓고 실패로 보고 (docs/DESIGN.md H1)
in_list() { [[ " $1 " == *" $2 "* ]]; }
#   MOCK_ERR_MATCH: "명령 인자..." 전체가 이 패턴(bash 패턴)과 맞으면 아무것도 하지 않고 실패로 보고
in_list "${MOCK_ERR_CMDS:-}" "$cmd" && { echo "Error: The operation timed out"; exit 255; }
[[ -n "${MOCK_ERR_MATCH:-}" && "$cmd $*" == $MOCK_ERR_MATCH ]] && { echo "Error: The operation timed out"; exit 255; }
#   MOCK_GARBLE_MATCH: 맞으면 'does not exist'라는 글자가 든 오류를 냄 (확인 실패를 '없음'으로 잘못 읽는지 시험)
[[ -n "${MOCK_GARBLE_MATCH:-}" && "$cmd $*" == $MOCK_GARBLE_MATCH ]] && { echo "Error: Cannot check the path: it does not exist or is not accessible"; exit 255; }
lie=0; in_list "${MOCK_LIE_CMDS:-}" "$cmd" && lie=1
# 실제 VM에서 확인: vmrun은 이름 속 ':'를 거부하지 않고 '^%'로 바꿔 저장함
map() { local p="$1"; p="${p//\\//}"; p="${p/#C:/C}"; p="${p//:/^%}"; echo "$MOCK_ROOT/$p"; }
badchar() { local rest="${1#C:}"; [[ "$rest" == *[\*\?\"\<\>\|]* ]]; }
locked() {   # 경로(파일이면 그 파일, 폴더면 안의 파일 중 하나라도)가 '열려 있음'이면 참
  local f
  if [[ -d "$1" ]]; then
    while IFS= read -r f; do [[ -e "$MOCK_ROOT/locks/$(basename "$f")" ]] && return 0; done < <(find "$1" -type f)
    return 1
  fi
  [[ -e "$MOCK_ROOT/locks/$(basename "$1")" ]]
}
case $cmd in
  listDirectoryInGuest) d=$(map "$1"); [[ -d "$d" ]] || { echo "Error: A file was not found"; exit 255; }
    extra=""; [[ -n "${MOCK_EXTRA_NAMES:-}" && "$1" == *"맥으로 보내기" ]] && extra="$MOCK_EXTRA_NAMES"
    n=$(ls -A "$d" | wc -l); [[ -n "$extra" ]] && n=$((n + $(printf '%s\n' "$extra" | wc -l)))
    echo "Directory list: $n"; ls -A "$d"; [[ -n "$extra" ]] && printf '%s\n' "$extra" ;;
  directoryExistsInGuest) [[ -d "$(map "$1")" ]] && echo "The directory exists." || echo "The directory does not exist." ;;
  fileExistsInGuest) [[ -f "$(map "$1")" ]] && echo "The file exists." || echo "The file does not exist." ;;
  createDirectoryInGuest) badchar "$1" && { echo "Error: Invalid name"; exit 255; }
    d=$(map "$1"); [[ -e "$d" ]] && { echo "Error: The file already exists"; exit 255; }; mkdir -p "$d" ;;
  copyFileFromHostToGuest) badchar "$2" && { echo "Error: Invalid name"; exit 255; }
    g=$(map "$2"); [[ -d "$(dirname "$g")" ]] || { echo "Error: A file was not found"; exit 255; }; cp "$1" "$g" || exit 255
    [[ "${MOCK_CORRUPT_PUSH:-}" == 1 ]] && printf 'X' >> "$g" ;;
  copyFileFromGuestToHost) g=$(map "$1"); [[ -f "$g" ]] || { echo "Error: A file was not found"; exit 255; }; cp "$g" "$2" || exit 255 ;;
  deleteFileInGuest) f=$(map "$1"); [[ -f "$f" ]] || { echo "Error: A file was not found"; exit 255; }
    [[ -e "$MOCK_ROOT/locks/$(basename "$f")" ]] && { echo "Error: The file is already in use"; exit 255; }; rm "$f" ;;
  deleteDirectoryInGuest) d=$(map "$1"); [[ -d "$d" ]] || { echo "Error: A file was not found"; exit 255; }; rm -rf "$d" ;;
  renameFileInGuest) s=$(map "$1"); d=$(map "$2")
    [[ -e "$s" ]] || { echo "Error: A file was not found"; exit 255; }
    [[ -d "$(dirname "$d")" ]] || { echo "Error: A file was not found"; exit 255; }
    # 실제 VM에서 확인: 엑셀로 연 파일 '자체'는 옮겨지지만, 그런 파일이 든 '폴더'는 옮기기가 거부됨
    [[ -d "$s" ]] && locked "$s" && { echo "Error: The file is already in use"; exit 255; }
    # 실제 VM에서 확인: 파일 → 이미 있는 파일 = 경고 없이 덮어씀 / 폴더 → 이미 있는 폴더 = 거부
    if [[ -e "$d" && ! ( -f "$s" && -f "$d" ) ]]; then echo "Error: The file already exists"; exit 255; fi
    mv -f "$s" "$d" || exit 255 ;;
  *) echo "Error: unknown command"; exit 255 ;;
esac

[[ $lie == 1 ]] && { echo "Error: The operation timed out"; exit 255; }
exit 0
