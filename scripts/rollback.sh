#!/bin/sh
# 在 4 核上执行: ./rollback.sh --go
# 只做一件事: 让 K2P reboot。/tmp 里的模块会消失，运行期 .dat 由 rc 从种子文件重生。
# 不上传模块，不改 .dat，不把配置写入闪存。
# 密钥只使用路径 ~/.ssh/router_key，脚本不读取、不打印密钥内容。

set -eu

if [ "${1:-}" != "--go" ]; then
  echo "用法: $0 --go" >&2
  echo "只在 4 核上执行。会重启 K2P，WiFi 大约一两分钟不可用。" >&2
  exit 2
fi

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
LOG_DIR=$SCRIPT_DIR/logs
mkdir -p "$LOG_DIR"
LOG_FILE=$LOG_DIR/rollback-$(date +%Y%m%d-%H%M%S).log

if [ -z "${_KIT_LOGGED:-}" ]; then
  _KIT_LOGGED=1
  export _KIT_LOGGED
  export KIT_LOG_FILE="$LOG_FILE"
  rcfile=$LOG_DIR/.rollback.$$.rc
  rm -f "$rcfile"
  echo "日志: $LOG_FILE" >&2
  set +e
  (
    set +e
    "$0" "$@"
    echo $? > "$rcfile"
  ) 2>&1 | tee -a "$LOG_FILE"
  set -e
  if [ ! -s "$rcfile" ]; then
    echo "错误: 没有拿到脚本返回码" >&2
    exit 1
  fi
  rc=$(cat "$rcfile")
  rm -f "$rcfile"
  exit "$rc"
fi

trap 'echo "本地中断。若 reboot 已经发出，路由器会自己起来；也可以再执行一次本脚本（会再重启一次）。人在旁边的话，断电再开和这次 reboot 一样。"; exit 130' INT TERM

echo "日志: ${KIT_LOG_FILE}"
echo "开始: $(date '+%Y-%m-%d %H:%M:%S')"
echo "进度: 回滚。只重启，不改文件。"

key=${ROUTER_SSH_KEY:-$HOME/.ssh/router_key}
TARGET=admin@127.0.0.1

if [ ! -r "$key" ]; then
  echo "错误: 找不到或不可读密钥 ~/.ssh/router_key 。没有连接路由器。" >&2
  exit 1
fi

ssh_n() {
  ssh -n -i "$key" -p ${ROUTER_SSH_PORT:-22} \
    -o StrictHostKeyChecking=no \
    -o BatchMode=yes \
    -o IdentitiesOnly=yes \
    -o PreferredAuthentications=publickey \
    -o ConnectTimeout=5 \
    "$TARGET" "$@"
}

echo "==> 发送 /sbin/reboot"
set +e
ssh_n /sbin/reboot
reboot_rc=$?
set -e
echo "reboot 的 ssh 返回码: $reboot_rc"
if [ "$reboot_rc" -ne 0 ] && [ "$reboot_rc" -ne 255 ]; then
  echo "错误: /sbin/reboot 的返回码不是 0 或 255。0 和 255 才像「命令已发出、连接被重启掐断」。没有进入等待。" >&2
  exit 1
fi
echo "返回码像连接被掐断，开始等待 SSH 恢复。"

limit=300
start=$(date +%s)
echo "进度: 先等 15 秒，避开正在退出的 sshd。之后每 10 秒试一次 SSH，上限 ${limit} 秒。连上之后再隔 3 秒复测一次，避免撞上半死的会话。"
sleep 15
up=0
while true; do
  now=$(date +%s)
  elapsed=$((now - start))
  if [ "$elapsed" -ge "$limit" ]; then
    break
  fi
  if ssh_n echo SSH_OK >/dev/null 2>&1; then
    sleep 3
    if ssh_n echo SSH_OK >/dev/null 2>&1; then
      now=$(date +%s)
      elapsed=$((now - start))
      echo "SSH 已稳定恢复，距发送 reboot 约 ${elapsed} 秒。"
      up=1
      break
    fi
    echo "SSH 闪断了一次，继续等。已过 ${elapsed} 秒。"
  else
    echo "还没连上。已过 ${elapsed} 秒。"
  fi
  now=$(date +%s)
  elapsed=$((now - start))
  if [ "$elapsed" -ge "$limit" ]; then
    break
  fi
  sleep 10
done

if [ "$up" -ne 1 ]; then
  echo "错误: ${limit} 秒内 SSH 没有稳定恢复。人在路由器旁可以断电再开，效果和这次 reboot 相同：/tmp 里的模块不在闪存里。" >&2
  exit 1
fi

echo "==> 重启后核对"
set +e
ssh -i "$key" -p ${ROUTER_SSH_PORT:-22} \
  -o StrictHostKeyChecking=no \
  -o BatchMode=yes \
  -o IdentitiesOnly=yes \
  -o PreferredAuthentications=publickey \
  -o ConnectTimeout=15 \
  "$TARGET" sh -s <<'END_REMOTE'
set -u
fail=0

pass() { echo "通过: $1"; }
bad() { echo "失败: $1"; fail=$((fail + 1)); }

find_bin() {
  what=$1
  found=$(command -v "$what" 2>/dev/null || true)
  if [ -n "$found" ]; then
    echo "$found"
    return 0
  fi
  for cand in "/bin/$what" "/usr/bin/$what" "/sbin/$what" "/usr/sbin/$what"; do
    if [ -x "$cand" ]; then
      echo "$cand"
      return 0
    fi
  done
  return 1
}

echo "进度: 核对模块大小、/tmp、三个 .dat、速率"

if ! /sbin/lsmod > /tmp/kit-lsmod.txt 2>/tmp/kit-lsmod.err; then
  bad "lsmod 命令失败"
else
  size=$(awk '$1=="mt_7615e" {print $2; exit}' /tmp/kit-lsmod.txt)
  echo "lsmod 行: $(awk '$1=="mt_7615e" {print; exit}' /tmp/kit-lsmod.txt)"
  if [ "$size" = "2826880" ]; then
    pass "模块大小 2826880"
  else
    bad "模块大小实际 [${size:-空}]，期望 2826880"
  fi
fi

if [ -e /tmp/mt_7615e-orig-patched.ko ]; then
  bad "/tmp/mt_7615e-orig-patched.ko 还在，重启没有清掉 /tmp"
else
  pass "/tmp 补丁模块已清除"
fi

MD5=$(find_bin md5sum || true)
FLASH=/lib/modules/3.4.113/kernel/drivers/net/wireless/ralink/mt7615_ap/mt_7615e.ko
if [ -z "$MD5" ]; then
  bad "附加 找不到 md5sum，不能核对闪存模块"
elif [ ! -f "$FLASH" ]; then
  bad "附加 闪存模块不存在: $FLASH （路径来自 stage0 记录，这次没有重新列目录）"
else
  got=$("$MD5" "$FLASH" | awk '{print $1}')
  if [ "$got" = "88fd16dab1a3890879beebdb7629ed86" ]; then
    pass "附加 闪存模块 MD5 $got 。大小 2826880 补丁模块也是这个数，所以要看这份 MD5，不能只看大小。"
  else
    bad "附加 闪存模块 MD5 [${got:-空}]，期望 88fd16dab1a3890879beebdb7629ed86"
  fi
fi

check_absent() {
  f=$1
  label=$2
  extra=${3:-}
  if [ ! -f "$f" ]; then
    bad "$label 文件不存在 ($f)"
    return
  fi
  grep -q 'PowerUpVHT80' "$f"
  g=$?
  if [ "$g" -eq 1 ]; then
    pass "$label 无 PowerUpVHT80"
  elif [ "$g" -eq 0 ]; then
    bad "$label 仍有 PowerUpVHT80 ($f)。$extra"
  else
    bad "$label 检查失败，grep 退出码 $g ($f)"
  fi
}

check_absent /etc/Wireless/iNIC/iNIC_ap.dat "iNIC_ap.dat"
check_absent /etc/Wireless/RT2860/RT2860AP.dat "RT2860AP.dat"
check_absent /etc/Wireless/RT2860/DBDC_card0.dat "DBDC_card0.dat"
check_absent /etc/storage/wlan/AP.dat "附加 AP.dat" "重启不够，种子文件里还有这个键。不要自行处理，把日志交给经理。"
check_absent /etc/storage/wlan/AP_5G.dat "附加 AP_5G.dat" "重启不够，种子文件里还有这个键。不要自行处理，把日志交给经理。"

IW=$(find_bin iwconfig || true)
ra_out=""
rax_out=""
ra_line=""
rax_line=""
if [ -z "$IW" ]; then
  bad "找不到 iwconfig（已查 PATH、/bin、/sbin、/usr/sbin）"
else
  echo "使用 iwconfig: $IW"
  try=0
  while [ "$try" -lt 12 ]; do
    ra_out=$("$IW" ra0 2>&1 || true)
    rax_out=$("$IW" rax0 2>&1 || true)
    ra_line=$(printf '%s\n' "$ra_out" | awk '/Bit Rate/ {print; exit}')
    rax_line=$(printf '%s\n' "$rax_out" | awk '/Bit Rate/ {print; exit}')
    case "$ra_line" in
      *867*)
        case "$rax_line" in
          *300*)
            try=12
            break
            ;;
        esac
        ;;
    esac
    try=$((try + 1))
    if [ "$try" -lt 12 ]; then
      echo "进度: 速率还不是 ra0 含 867 且 rax0 含 300（第 ${try} 次），5 秒后再看"
      sleep 5
    fi
  done
  echo "ra0 Bit Rate 行: ${ra_line:-无}"
  echo "rax0 Bit Rate 行: ${rax_line:-无}"
  echo "iwconfig ra0:"
  printf '%s\n' "$ra_out"
  echo "iwconfig rax0:"
  printf '%s\n' "$rax_out"
  case "$ra_line" in
    *867*) pass "ra0 速率含 867" ;;
    *) bad "ra0 速率不含 867" ;;
  esac
  case "$rax_line" in
    *300*) pass "rax0 速率含 300" ;;
    *) bad "rax0 速率不含 300" ;;
  esac
fi

echo "失败项: $fail"
exit "$fail"
END_REMOTE
rc=$?
set -e

if [ "$rc" -eq 255 ]; then
  echo "错误: 核对用的 SSH 没完成（退出码 255）。可以再执行一次本脚本，那会再重启一次。人在旁边也可以断电再开。" >&2
  exit 1
fi
if [ "$rc" -ne 0 ]; then
  echo "错误: 回滚核对有失败项，远端退出码 $rc 。不要接着跑 stage1 或 stage2。把日志交给经理。" >&2
  exit 1
fi

echo "结束: $(date '+%Y-%m-%d %H:%M:%S')"
echo "回滚核对全部通过。用户仍需试连 5G 和 2.4G 并打开网页，脚本不能代替这一步。"
