#!/bin/bash
# Restore tmux sessions at boot with the permissions of an SSH login.
#
# A tmux server started by cron keeps cron's background permissions for every
# pane (no ~/.Trash, no crontab edits, no login keychain). So the @reboot job
# logs in to this Mac over SSH and restores from there.
#
#   boot-restore.sh install   set up the key and the @reboot line (run outside tmux)
#   boot-restore.sh boot      called by cron at boot
#   boot-restore.sh run       forced command of the key; allows only check and restore
set -u
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$ROOT/boot-restore.sh"
KEY="$HOME/.ssh/tm_boot_restore"
HOSTS="$HOME/.ssh/tm_boot_restore_known_hosts"
WAIT_SECONDS="${TM_BOOT_WAIT:-600}"
stop() { echo "停止：$*" >&2; exit 1; }

can_read_trash() { ls "$HOME/.Trash" >/dev/null 2>&1; }

login() {
  ssh -F /dev/null -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 \
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$HOSTS" -o HostKeyAlgorithms=ssh-ed25519 \
    "$(id -un)@127.0.0.1" "$1"
}

restore() {
  # The panes must not look like a remote login from 127.0.0.1
  env -u SSH_CONNECTION -u SSH_CLIENT -u SSH_ORIGINAL_COMMAND \
    /bin/bash "$ROOT/tm.sh" restore --claude --codex
}

case "${1:-}" in
run)
  case "${SSH_ORIGINAL_COMMAND:-}" in
    check) if can_read_trash; then echo ok; else echo denied; fi ;;
    restore) can_read_trash || echo "WARN: this login cannot read ~/.Trash"; restore ;;
    *) stop "只允許 check 與 restore" ;;
  esac ;;

boot)
  date
  waited=0
  until state=$(login check 2>&1); do
    if (( waited >= WAIT_SECONDS )); then
      # Sessions with limited permissions are better than none
      echo "WARN: SSH login failed ($state); restoring with cron permissions"
      restore; exit $?
    fi
    sleep 5; waited=$((waited + 5))
  done
  echo "login permissions: $state (after ${waited}s)"
  login restore ;;

install)
  [[ -z "${TMUX:-}" ]] || stop "請在 tmux 外的 SSH 視窗執行。"
  can_read_trash || stop "這個視窗也沒有正常權限，沒有改動任何東西。"
  old=$(crontab -l) || stop "讀不到 crontab，沒有改動任何東西。"
  n=$(grep -cE '^@reboot .*session-manager/tm\.sh restore ' <<<"$old")
  already=$(grep -cF "$SELF boot" <<<"$old")
  [[ "$n" == 1 || ( "$n" == 0 && "$already" == 1 ) ]] || stop "crontab 中的還原排程有 $n 行，預期 1 行。"

  echo "將會："
  echo "  1. 建立只能用於還原的 SSH 金鑰 ${KEY}（無密碼，限本機連線）"
  echo "  2. 把公鑰加入 ~/.ssh/authorized_keys（先備份）"
  echo "  3. 實際連線測試，權限不正常就不改排程"
  echo "  4. 把 crontab 的開機還原改成經由 SSH（先備份）"
  read -r -p "輸入「安裝」繼續：" answer
  [[ "$answer" == "安裝" ]] || stop "已取消，沒有改動任何東西。"

  umask 077
  stamp=$(date +%Y%m%d-%H%M%S)
  auth="$HOME/.ssh/authorized_keys"
  mkdir -p "$HOME/.ssh"
  [[ -f "$KEY" ]] || ssh-keygen -q -t ed25519 -N '' -C tm-boot-restore -f "$KEY" || stop "建立金鑰失敗。"
  # Trust the host key from the local file, not from the network
  awk '{print "127.0.0.1", $1, $2}' /etc/ssh/ssh_host_ed25519_key.pub > "$HOSTS" || stop "讀不到本機主機金鑰。"
  pub=$(cut -d' ' -f1,2 "$KEY.pub")
  if ! grep -qF "$pub" "$auth" 2>/dev/null; then
    if [[ -f "$auth" ]]; then
      cp -p "$auth" "$auth.bak.$stamp" || stop "備份 authorized_keys 失敗。"
      # Start on a new line even if the file does not end with one
      [[ -n "$(tail -c1 "$auth")" ]] && echo >> "$auth"
    fi
    echo "restrict,from=\"127.0.0.1,::1\",command=\"/bin/bash $SELF run\" $pub tm-boot-restore" >> "$auth"
  fi

  state=$(login check 2>&1)
  [[ "$state" == ok ]] || stop "SSH 測試結果為「${state}」，crontab 沒有改動。"
  echo "SSH 測試：權限正常"

  if [[ "$n" == 1 ]]; then
    bak="$ROOT/snapshots/crontab.bak.$stamp"
    printf '%s\n' "$old" > "$bak" || stop "備份 crontab 失敗。"
    awk -v line="@reboot /bin/bash $SELF boot > $ROOT/tm_restore.log 2>&1" \
      '/^@reboot .*session-manager\/tm\.sh restore /{print line; next} {print}' "$bak" > "$bak.new"
    crontab "$bak.new" || stop "寫入 crontab 失敗，原內容在 $bak"
    diff "$bak" <(crontab -l)
    echo "crontab 備份：$bak"
  fi
  echo "完成。下次重開機會經由 SSH 自動還原，紀錄在 $ROOT/tm_restore.log" ;;

*) stop "用法：boot-restore.sh install" ;;
esac
