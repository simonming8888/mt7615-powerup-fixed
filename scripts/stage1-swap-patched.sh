#!/bin/sh
# 在 4 核上执行: ./stage1-swap-patched.sh --go
# 经 frp 把补丁模块放进 K2P /tmp 并热切换。不在路由器上执行本文件。
# 密钥只使用路径 ~/.ssh/router_key，脚本不读取、不打印密钥内容。

set -eu

if [ "${1:-}" != "--go" ]; then
  echo "用法: $0 --go" >&2
  echo "只在用户在场时执行。会通过 路由器 SSH 切换 K2P 无线模块，WiFi 会断。" >&2
  exit 2
fi

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
LOG_DIR=$SCRIPT_DIR/logs
mkdir -p "$LOG_DIR"
LOG_FILE=$LOG_DIR/stage1-$(date +%Y%m%d-%H%M%S).log

if [ -z "${_KIT_LOGGED:-}" ]; then
  _KIT_LOGGED=1
  export _KIT_LOGGED
  export KIT_LOG_FILE="$LOG_FILE"
  rcfile=$LOG_DIR/.stage1.$$.rc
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

trap 'echo "本地中断。若路由器已经开始 down 接口，请执行 ./rollback.sh --go"; exit 130' INT TERM

echo "日志: ${KIT_LOG_FILE}"
echo "开始: $(date '+%Y-%m-%d %H:%M:%S')"
echo "进度: 阶段 1，补丁模块、不注值"

key=${ROUTER_SSH_KEY:-$HOME/.ssh/router_key}
TARGET=admin@127.0.0.1
KO=$SCRIPT_DIR/mt_7615e-orig-patched.ko
EXPECT=4a6057cacabf60bfab88e6659b1b1875

if [ ! -r "$key" ]; then
  echo "错误: 找不到或不可读密钥 ~/.ssh/router_key 。没有连接路由器。" >&2
  exit 1
fi
if [ ! -f "$KO" ]; then
  echo "错误: 找不到 $KO 。没有上传。" >&2
  exit 1
fi

got=$(md5sum "$KO" | awk '{print $1}')
echo "本地补丁模块 MD5: $got"
if [ "$got" != "$EXPECT" ]; then
  echo "错误: 本地 MD5 与 $EXPECT 不符。没有上传。" >&2
  exit 1
fi

echo "==> 上传补丁模块到路由器 /tmp/mt_7615e-orig-patched.ko"
if ! scp -i "$key" -P ${ROUTER_SSH_PORT:-22} \
    -o StrictHostKeyChecking=no \
    -o BatchMode=yes \
    -o IdentitiesOnly=yes \
    -o PreferredAuthentications=publickey \
    -o ConnectTimeout=15 \
    "$KO" "$TARGET:/tmp/mt_7615e-orig-patched.ko" < /dev/null
then
  echo "错误: 上传失败。没有 down 接口。" >&2
  exit 1
fi

echo "==> 在路由器上核 MD5，然后切换模块"
set +e
ssh -i "$key" -p ${ROUTER_SSH_PORT:-22} \
    -o StrictHostKeyChecking=no \
    -o BatchMode=yes \
    -o IdentitiesOnly=yes \
    -o PreferredAuthentications=publickey \
    -o ConnectTimeout=15 \
    "$TARGET" sh -s <<'END_REMOTE'
set -eu

downed=0
trap 'st=$?; if [ "$st" -ne 0 ]; then echo "错误: 远端退出码 $st。"; if [ "$downed" -eq 1 ]; then echo "已经开始 down 接口。不要跑 stage2。请在 4 核执行 ./rollback.sh --go"; else echo "失败发生在 down 接口之前，原模块应仍在运行。"; fi; exit "$st"; fi' EXIT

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

KO=/tmp/mt_7615e-orig-patched.ko
EXPECT=4a6057cacabf60bfab88e6659b1b1875

echo "进度: 核对 /tmp 补丁模块 MD5"
if [ ! -f "$KO" ]; then
  echo "错误: $KO 不存在。没有 down 接口。"
  exit 1
fi
MD5=$(find_bin md5sum) || {
  echo "错误: 找不到 md5sum。没有 down 接口。"
  exit 1
}
got=$("$MD5" "$KO" | awk '{print $1}')
echo "路由器补丁模块 MD5: $got"
if [ "$got" != "$EXPECT" ]; then
  echo "错误: MD5 不符，期望 $EXPECT 。没有 down 接口。"
  exit 1
fi
echo "进度: MD5 相符"

echo "进度: down ra0 rax0 ra1 rax1。WiFi 会断。"
downed=1
/sbin/ifconfig ra0 down
/sbin/ifconfig rax0 down
/sbin/ifconfig ra1 down
/sbin/ifconfig rax1 down

ref=$(awk '/^mt_7615e / {print $3; exit}' /proc/modules || true)
echo "down 后引用计数: ${ref:-空}"
if [ -z "${ref:-}" ]; then
  echo "错误: /proc/modules 里没有 mt_7615e，不执行 rmmod。"
  exit 1
fi
if [ "$ref" != "0" ]; then
  echo "错误: 引用计数是 $ref ，不是 0，不执行 rmmod。"
  exit 1
fi

echo "进度: rmmod mt_7615e"
/sbin/rmmod mt_7615e
if awk '/^mt_7615e / {found=1} END {exit found ? 0 : 1}' /proc/modules; then
  echo "错误: rmmod 之后模块仍在。"
  exit 1
fi

echo "进度: insmod $KO"
/sbin/insmod "$KO"
size=$(/sbin/lsmod | awk '$1=="mt_7615e" {print $2; exit}')
echo "模块大小: ${size:-空}"
/sbin/lsmod | awk '$1=="mt_7615e" {print}'
if [ "$size" != "2826880" ]; then
  echo "错误: 模块大小不是 2826880。阶段 9 里这份补丁模块的 lsmod 大小是 2826880。不要跑 stage2。请 rollback.sh --go"
  exit 1
fi

echo "进度: up ra0 和 rax0。ra1、rax1 保持 down。"
/sbin/ifconfig ra0 up
/sbin/ifconfig rax0 up
/usr/sbin/brctl addif br0 ra0 2>/dev/null || true
/usr/sbin/brctl addif br0 rax0 2>/dev/null || true
echo "br0 成员: $(ls /sys/class/net/br0/brif/ 2>/dev/null)"
echo "进度: 等 5 秒再读速率"
sleep 5

IW=$(find_bin iwconfig) || {
  echo "错误: 找不到 iwconfig（已查 PATH、/bin、/sbin、/usr/sbin）。模块已经换成补丁版且接口已 up。不要跑 stage2。要恢复原状再执行 rollback.sh --go"
  exit 1
}
echo "使用 iwconfig: $IW"
ra_out=$("$IW" ra0 2>&1) || {
  echo "错误: iwconfig ra0 失败。模块已经换成补丁版。不要跑 stage2。请 rollback.sh --go"
  exit 1
}
rax_out=$("$IW" rax0 2>&1) || {
  echo "错误: iwconfig rax0 失败。模块已经换成补丁版。不要跑 stage2。请 rollback.sh --go"
  exit 1
}
echo "iwconfig ra0:"
printf '%s\n' "$ra_out"
echo "iwconfig rax0:"
printf '%s\n' "$rax_out"
ra_line=$(printf '%s\n' "$ra_out" | awk '/Bit Rate/ {print; exit}')
rax_line=$(printf '%s\n' "$rax_out" | awk '/Bit Rate/ {print; exit}')
if [ -z "$ra_line" ] || [ -z "$rax_line" ]; then
  echo "错误: 没有 Bit Rate 行。不要跑 stage2。请 rollback.sh --go"
  exit 1
fi
case "$ra_line" in
  *":0 "*|*"=0 "*)
    echo "错误: ra0 速率是 0。不要跑 stage2。请 rollback.sh --go"
    exit 1
    ;;
esac
case "$rax_line" in
  *":0 "*|*"=0 "*)
    echo "错误: rax0 速率是 0。不要跑 stage2。请 rollback.sh --go"
    exit 1
    ;;
esac

dmesg > /tmp/kit-dmesg.txt
n=$(awk 'index($0, "Beacon lost") {c++} END {print c+0}' /tmp/kit-dmesg.txt)
echo "Beacon lost 计数: $n"
echo "Beacon lost 行:"
awk 'index($0, "Beacon lost")' /tmp/kit-dmesg.txt || true
echo "panic/Oops/BUG 行（只打印，脚本不拿它做通过条件）:"
awk 'index($0, "panic") || index($0, "Oops") || index($0, "BUG:")' /tmp/kit-dmesg.txt || true

echo "进度: 只读 TxPowerBoostInfo。这是分析 3.2 阶段 B 的项，读失败不卸载模块。"
IWPRIV=$(find_bin iwpriv || true)
if [ -z "$IWPRIV" ]; then
  echo "不确定: 找不到 iwpriv。不要跑 stage2。先不要 rollback，把日志交给经理。"
  exit 0
fi
echo "使用 iwpriv: $IWPRIV"
set +e
echo "执行: $IWPRIV ra0 show TxPowerBoostInfo"
"$IWPRIV" ra0 show TxPowerBoostInfo
echo "iwpriv ra0 退出码: $?"
echo "执行: $IWPRIV rax0 show TxPowerBoostInfo"
"$IWPRIV" rax0 show TxPowerBoostInfo
echo "iwpriv rax0 退出码: $?"
set -e
dmesg > /tmp/kit-dmesg.txt
echo "Power Up Table 片段:"
awk 'index($0, "Power Up Table") {left=45} left>0 {print; left--; }' /tmp/kit-dmesg.txt || true
nt=$(awk 'index($0, "Power Up Table") {c++} END {print c+0}' /tmp/kit-dmesg.txt)
echo "Power Up Table 段数: $nt"
if [ "$nt" -lt 1 ]; then
  echo "不确定: dmesg 没有 Power Up Table。分析写过这条 show 在这台 hiboy 上没有跑过。不要跑 stage2。先不要 rollback，把日志交给经理。"
fi
echo "进度: 阶段 1 远端步骤结束。dmesg 副本在路由器 /tmp/kit-dmesg.txt ，重启后消失。"
exit 0
END_REMOTE
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo "错误: 路由器上的切换失败，退出码 $rc 。看上面的远端报错。不要跑 stage2。" >&2
  exit 1
fi

echo "结束: $(date '+%Y-%m-%d %H:%M:%S')"
echo "若上面出现「错误」或「不确定」，不要跑 stage2。"
