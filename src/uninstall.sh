#!/bin/zsh -f
# VMShare 제거 — 터미널에서:  zsh uninstall.sh

# ~/.zshenv의 alias·함수가 끼어들지 않도록 (vmshare.sh와 같은 방식)
\builtin emulate -R zsh
\builtin unalias -m '*' 2>/dev/null
\builtin unalias -s -m '*' 2>/dev/null
\builtin unfunction -m '*' 2>/dev/null
setopt no_aliases
path=(/usr/bin /bin /usr/sbin /sbin); export PATH

LABEL="local.vmshare"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP_DIR="$HOME/Library/Application Support/VMShare"
[[ -n $HOME && $HOME == /?* ]] || { print -r -- "HOME 경로가 올바르지 않아 멈춥니다."; exit 1 }

/usr/bin/pkill -x -u $UID VMShare 2>/dev/null      # 메뉴 막대 앱을 먼저 닫음
launchctl bootout "gui/$UID/$LABEL" >/dev/null 2>&1 || launchctl unload -w "$PLIST" >/dev/null 2>&1
rm -f -- "$PLIST"
rm -rf -- "$APP_DIR"
rm -rf -- "$HOME/Applications/VMShare 지금 옮기기.app" "$HOME/Applications/VMShare.app"
print -r -- "✔ VMShare 자동 실행을 멈추고 프로그램과 앱(메뉴 막대 앱, 'VMShare 지금 옮기기')을 지웠습니다."
print -r -- "  (로그인 항목에 VMShare를 켜 두었다면 시스템 설정 › 일반 › 로그인 항목에서 지워 주세요)"

read -r "ans?키체인에 저장한 VMShare 암호도 지울까요? (y/N): "
if [[ $ans == [yY]* ]]; then
  while security delete-generic-password -s VMShare.windows >/dev/null 2>&1; do :; done
  while security delete-generic-password -s VMShare.vm >/dev/null 2>&1; do :; done
  print -r -- "✔ 키체인의 VMShare 암호를 지웠습니다."
fi

print -r -- "※ ~/VMShare 폴더와 Windows의 C:\\Users\\<계정>\\VMShare 폴더는 안의 파일 보호를 위해 그대로 두었습니다."
print -r -- "  지우기 전에 아래 폴더에 파일이 남아 있지 않은지 확인해 주세요."
print -r -- "  • 두 곳의 '보낸 파일 보관함' — 보낸 원본"
print -r -- "  • Windows의 '받지 못한 파일' — 맥으로 받지 못한 파일"
print -r -- "  • 맥 ~/VMShare/.vmshare, Windows VMShare\\.vmshare-work — 옮기던 중에 멈춘 파일"
print -r -- "  기록 파일: ~/Library/Logs/VMShare.log"
