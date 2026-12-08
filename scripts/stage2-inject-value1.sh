#!/bin/sh
# 在 4 核上执行: ./stage2-inject-value1.sh --go
# 只在 K2P 的两个运行期 .dat 末尾追加 PowerUpVHT80=1:1:1:1:1:1:1，然后重载 /tmp 里的补丁模块。
# 不写 AP.dat、AP_5G.dat、DBDC_card0.dat，不把配置写入闪存。
# 密钥只使用路径 ~/.ssh/router_key，脚本不读取、不打印密钥内容。

set -eu

if [ "${1:-}" != "--go" ]; then
  echo "用法: $0 --go" >&2
  echo "只在 4 核上、用户在场、且阶段 1 试连通过之后执行。WiFi 会再断一次。" >&2
  exit 2
fi

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
LOG_DIR=$SCRIPT_DIR/logs
mkdir -p "$LOG_DIR"
LOG_FILE=$LOG_DIR/stage2-$(date +%Y%m%d-%H%M%S).log

if [ -z "${_KIT_LOGGED:-}" ]; then
  _KIT_LOGGED=1
  export _KIT_LOGGED
  export KIT_LOG_FILE="$LOG_FILE"
  rcfile=$LOG_DIR/.stage2.$$.rc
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

trap 'echo "本地中断。若已经改过 .dat 或 down 过接口，请执行 ./rollback.sh --go"; exit 130' INT TERM

echo "日志: ${KIT_LOG_FILE}"
echo "开始: $(date '+%Y-%m-%d %H:%M:%S')"
echo "进度: 阶段 2，两个运行期 .dat 追加值 1，并重载 /tmp 补丁模块"

key=${ROUTER_SSH_KEY:-$HOME/.ssh/router_key}
TARGET=admin@127.0.0.1

if [ ! -r "$key" ]; then
  echo "错误: 找不到或不可读密钥 ~/.ssh/router_key 。没有连接路由器。" >&2
  exit 1
fi

echo "==> 注值并重载"
set +e
ssh -i "$key" -p ${ROUTER_SSH_PORT:-22} \
    -o StrictHostKeyChecking=no \
    -o BatchMode=yes \
    -o IdentitiesOnly=yes \
    -o PreferredAuthentications=publickey \
    -o ConnectTimeout=15 \
    "$TARGET" sh -s <<'END_REMOTE'
set -eu

edited=0
downed=0
trap 'st=$?; if [ "$st" -ne 0 ]; then echo "错误: 远端退出码 $st。"; if [ "$edited" -eq 1 ]; then echo "运行期 .dat 可能已改，没有写入闪存。备份在 /tmp/iNIC_ap.dat.bak 和 /tmp/RT2860AP.dat.bak 。"; fi; if [ "$downed" -eq 1 ]; then echo "已经开始 down 接口。"; fi; if [ "$edited" -eq 1 ] || [ "$downed" -eq 1 ]; then echo "请在 4 核执行 ./rollback.sh --go"; else echo "失败发生在改文件和 down 接口之前。"; fi; exit "$st"; fi' EXIT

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
LINE='PowerUpVHT80=1:1:1:1:1:1:1'
INIC=/etc/Wireless/iNIC/iNIC_ap.dat
RT=/etc/Wireless/RT2860/RT2860AP.dat
G1=/etc/storage/wlan/AP.dat
G2=/etc/storage/wlan/AP_5G.dat
G3=/etc/Wireless/RT2860/DBDC_card0.dat

echo "进度: 核对 /tmp 补丁模块。不在的话先停，不改 .dat。"
if [ ! -f "$KO" ]; then
  echo "错误: $KO 不在。先跑 stage1。没有改 .dat。"
  exit 1
fi
MD5=$(find_bin md5sum) || {
  echo "错误: 找不到 md5sum。没有改 .dat。"
  exit 1
}
got=$("$MD5" "$KO" | awk '{print $1}')
echo "补丁模块 MD5: $got"
if [ "$got" != "$EXPECT" ]; then
  echo "错误: MD5 不符，期望 $EXPECT 。没有改 .dat。"
  exit 1
fi

echo "进度: 备份两个运行期文件到 /tmp，并确认没有 PowerUpVHT80"
if [ ! -f "$INIC" ] || [ ! -f "$RT" ]; then
  echo "错误: 缺少 $INIC 或 $RT 。没有改文件。"
  exit 1
fi
cp "$INIC" /tmp/iNIC_ap.dat.bak
cp "$RT" /tmp/RT2860AP.dat.bak
echo "已备份 /tmp/iNIC_ap.dat.bak 和 /tmp/RT2860AP.dat.bak"

for f in "$INIC" "$RT"; do
  if awk '/PowerUpVHT80/ {found=1} END {exit found ? 0 : 1}' "$f"; then
    echo "错误: $f 里已经有 PowerUpVHT80。没有改文件。已停止。"
    exit 1
  fi
  echo "确认没有 PowerUpVHT80: $f"
done

echo "进度: 记录三份不允许改动的文件 MD5"
s1=$("$MD5" "$G1" | awk '{print $1}')
s2=$("$MD5" "$G2" | awk '{print $1}')
s3=$("$MD5" "$G3" | awk '{print $1}')
echo "AP.dat $s1"
echo "AP_5G.dat $s2"
echo "DBDC_card0.dat $s3"

append_line() {
  f=$1
  # 解析按「换行 + 键名 + 等号」找键。前面一律再写一个换行：
  # 文件已有换行时多一个空行，文件末尾没有换行时避免粘到上一行。
  printf '\n%s\n' "$LINE" >> "$f"
}

echo "进度: 追加 $LINE"
edited=1
append_line "$INIC"
append_line "$RT"

for f in "$INIC" "$RT"; do
  n=$(awk -v line="$LINE" '$0 == line {c++} END {print c+0}' "$f")
  any=$(awk '/PowerUpVHT80/ {c++} END {print c+0}' "$f")
  echo "$f 精确匹配行数 $n ，PowerUpVHT80 出现次数 $any"
  if [ "$n" != "1" ] || [ "$any" != "1" ]; then
    echo "错误: 写入结果不对。没有重载模块。请 rollback.sh --go"
    exit 1
  fi
done

t1=$("$MD5" "$G1" | awk '{print $1}')
t2=$("$MD5" "$G2" | awk '{print $1}')
t3=$("$MD5" "$G3" | awk '{print $1}')
if [ "$s1" != "$t1" ] || [ "$s2" != "$t2" ] || [ "$s3" != "$t3" ]; then
  echo "错误: 不允许改动的文件 MD5 变了。没有重载模块。请 rollback.sh --go"
  echo "改后 AP.dat $t1"
  echo "改后 AP_5G.dat $t2"
  echo "改后 DBDC_card0.dat $t3"
  exit 1
fi
echo "进度: 三份不允许改动的文件 MD5 未变"

echo "进度: down ra0 rax0 ra1 rax1，重载补丁模块"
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
  echo "错误: 模块大小不是 2826880。请 rollback.sh --go"
  exit 1
fi

echo "进度: up ra0 和 rax0。ra1、rax1 保持 down。"
/sbin/ifconfig ra0 up
/sbin/ifconfig rax0 up
/usr/sbin/brctl addif br0 ra0 2>/dev/null || true
/usr/sbin/brctl addif br0 rax0 2>/dev/null || true
echo "br0 成员: $(ls /sys/class/net/br0/brif/ 2>/dev/null)"
echo "进度: 等 5 秒"
sleep 5

dmesg > /tmp/kit-dmesg.txt
echo "Power Boost 行:"
awk 'index($0, "Power Boost")' /tmp/kit-dmesg.txt || true
nb=$(awk 'index($0, "Power Boost") {c++} END {print c+0}' /tmp/kit-dmesg.txt)
echo "Power Boost 行数: $nb"
echo "PowerUpenable 行:"
awk 'index($0, "PowerUpenable")' /tmp/kit-dmesg.txt || true

IW=$(find_bin iwconfig || true)
if [ -n "$IW" ]; then
  echo "使用 iwconfig: $IW"
  echo "iwconfig ra0:"
  "$IW" ra0 2>&1 || true
  echo "iwconfig rax0:"
  "$IW" rax0 2>&1 || true
else
  echo "不确定: 找不到 iwconfig。"
fi

n=$(awk 'index($0, "Beacon lost") {c++} END {print c+0}' /tmp/kit-dmesg.txt)
echo "Beacon lost 计数: $n"
echo "Beacon lost 行:"
awk 'index($0, "Beacon lost")' /tmp/kit-dmesg.txt || true

IWPRIV=$(find_bin iwpriv) || {
  echo "错误: 找不到 iwpriv。配置已改、模块已重载。请 rollback.sh --go"
  exit 1
}
echo "使用 iwpriv: $IWPRIV"
nt_before=$(awk 'index($0, "Power Up Table") {c++} END {print c+0}' /tmp/kit-dmesg.txt)
echo "iwpriv 之前 Power Up Table 段数: $nt_before"
set +e
echo "执行: $IWPRIV ra0 show TxPowerBoostInfo"
"$IWPRIV" ra0 show TxPowerBoostInfo
rc_ra=$?
echo "iwpriv ra0 退出码: $rc_ra"
echo "执行: $IWPRIV rax0 show TxPowerBoostInfo"
"$IWPRIV" rax0 show TxPowerBoostInfo
rc_rax=$?
echo "iwpriv rax0 退出码: $rc_rax"
set -e

dmesg > /tmp/kit-dmesg.txt
echo "Power Up Table 片段:"
awk 'index($0, "Power Up Table") {left=45} left>0 {print; left--; }' /tmp/kit-dmesg.txt || true
nt=$(awk 'index($0, "Power Up Table") {c++} END {print c+0}' /tmp/kit-dmesg.txt)
nt_new=$((nt - nt_before))
echo "Power Up Table 总段数: $nt ，本次新增: $nt_new"
echo "若总段数多于本次新增，多出来的是这次 iwpriv 之前的旧表，看最后两段。"
echo "panic/Oops/BUG 行（只打印，脚本不拿它做通过条件）:"
awk 'index($0, "panic") || index($0, "Oops") || index($0, "BUG:")' /tmp/kit-dmesg.txt || true

if [ "$rc_ra" -ne 0 ] || [ "$rc_rax" -ne 0 ]; then
  echo "错误: iwpriv 退出码不是 0。请 rollback.sh --go"
  exit 1
fi
if [ "$nb" -lt 1 ]; then
  echo "错误: dmesg 没有 Power Boost 行，这次 probe 没有读到键。请 rollback.sh --go"
  exit 1
fi
if [ "$nt_new" -lt 2 ]; then
  echo "错误: 本次 iwpriv 之后新增的 Power Up Table 少于 2 段。分析写过这条 show 在这台 hiboy 上没有跑过，输出是否进 dmesg 不确定。没有全 0/全 1 的证据就不要让用户试连。请 rollback.sh --go"
  exit 1
fi
echo "进度: 阶段 2 远端步骤结束。数值是否落在正确的行，由人看上面的表，脚本不代判。dmesg 副本在 /tmp/kit-dmesg.txt 。"
exit 0
END_REMOTE
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo "错误: 阶段 2 失败，退出码 $rc 。不要让用户继续试连。需要恢复就执行 ./rollback.sh --go" >&2
  exit 1
fi

echo "结束: $(date '+%Y-%m-%d %H:%M:%S')"
echo "退出码 0 只表示命令跑完，dmesg 里有 Power Boost，并且这次 iwpriv 之后新增了两段 Power Up Table。VHT80 是否全是 1、其他行是否全是 0，要人看日志。"
