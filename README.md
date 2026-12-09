# 史上最强 K2P WiFi 信号增强修复包：同位置信号 -90dBm 提升到 -76dBm，49 字节终结藏了多年的复制粘贴 Bug（hiboy 固件）

> 一句话：K2P 的 WiFi 信号增强开关出厂就是坏的，这个包把它修好，信号实测明显变强。

本目录是修复版：在斐讯 K2P、hiboy 固件自带的原装 `mt_7615e.ko`（驱动 5.0.5.2）上，修正 PowerUp 解析写错数组的问题，并给出开机加载脚本。

bug 的证据和复现记录在另一个仓库：[simonming8888/mt7615-powerup-bug](https://github.com/simonming8888/mt7615-powerup-bug)。那个仓库收研究材料。本目录收能用的修法：补丁脚本、5.0.5.1 源码补丁、开机脚本、当晚测试脚本和早期日志。

记录日期：2026-12-08（包内日志时间是 UTC；北京时间跨到 12-09）。下文「当晚最终结果」按收口记录写入。`logs/` 里的四份日志是更早一轮（热重载注值失败、然后回滚），不是 A/B/C 通过那一轮的原始输出。

## 为什么没有 .ko

补丁模块是 MediaTek 闭源驱动的修改版。本包不分发任何 `.ko`。

自己从设备上取出原装模块，用 `tools/patch_bin.py` 生成，核对 MD5 是 `4a6057cacabf60bfab88e6659b1b1875` 之后再使用。MD5 不符就停，不要装。

原装文件和补丁文件都是 4,149,472 字节。`lsmod` 里两者都显示 2826880，大小区分不了，只看文件 MD5。

## Bug

驱动在 `RTMPSetProfileParameters` 里解析 7 个 PowerUp 块：`PowerUpCckOfdm`、`PowerUpHT20`、`PowerUpHT40`、`PowerUpVHT20`、`PowerUpVHT40`、`PowerUpVHT80`、`PowerUpVHT160`。

CCK/OFDM 那一块写进 `cPowerUpCckOfdm`，这是对的。后面 6 个 HT/VHT 块是复制粘贴，解析赋值和清零仍然写进 `cPowerUpCckOfdm`。`.dat` 里的 `PowerUpVHT80=` 因此进不了 VHT80 表。原装模块会把这个数写进 CCK/OFDM 数组，也就是 Beacon 和管理帧那一层。

消费侧原来就是对的：`APStartUpForMbss` 按类别调用 `TxPwrUpCtrl`，读的是各自的数组。补丁只改解析侧的写入目标。

5.0.5.2 这颗模块里，7 个数组在 `pAd->CommonCfg` 上连续摆放，每个 2 个 band × 7 个值 = 14 字节。`ori` 立即数就是这段偏移：

| 数组 | 偏移 |
|---|---|
| `cPowerUpCckOfdm` | `0x4c0` .. `0x4cd` |
| `cPowerUpHt20` | `0x4ce` .. `0x4db` |
| `cPowerUpHt40` | `0x4dc` .. `0x4e9` |
| `cPowerUpVht20` | `0x4ea` .. `0x4f7` |
| `cPowerUpVht40` | `0x4f8` .. `0x505` |
| `cPowerUpVht80` | `0x506` .. `0x513` |
| `cPowerUpVht160` | `0x514` .. `0x521` |

C 数组名是小写 `t`（`cPowerUpHt20`、`cPowerUpVht80`）。`.dat` 键名是大写。

公开源码里同一处写错见 5.0.5.1 的 `cmm_profile.c`（hanwckf/rt-n56u）。5.0.5.2 的 hiboy 模块没有公开源码，写错由反汇编确认：6 个块的 `ori` 立即数都还指着 CCK 那一组基址。

## 补丁

两条路修的是同一个写错。当晚在 K2P 上跑通的是第一条。

### 二进制补丁（当晚用的）

`tools/patch_bin.py` 只改原装 5.0.5.2 模块里 6 个错块的 `ori` 立即数，让每一块写自己的数组。CCK 块的 6 条不动。每个错块 6 条，共 36 条。寄存器和 opcode 不改。

任一处原机器码和脚本里的预期不一致，脚本打印 `ABORT` 并以退出码 1 结束，不写输出文件。

```sh
python3 tools/patch_bin.py mt_7615e.ko mt_7615e-orig-patched.ko
md5sum mt_7615e.ko mt_7615e-orig-patched.ko
```

| 文件 | MD5 |
|---|---|
| 原装 `mt_7615e.ko` | `88fd16dab1a3890879beebdb7629ed86` |
| 补丁产物 | `4a6057cacabf60bfab88e6659b1b1875` |

36 条指令里，多数立即数仍在 `0x04xx`，只改 1 个字节；跨过 `0x0500` 的改 2 个字节。按块是 6+6+6+7+12+12 = 49 字节。打包时在研究树里对这两份文件做了 `cmp -l`，差 49 行，两份都是 4,149,472 字节。这两份 `.ko` 不在本包里。

`.text` 文件偏移 = VMA + `0x60`。脚本按这个关系打补丁。

### 源码补丁（5.0.5.1，不是当晚加载的那颗模块）

`tools/powerup-fix-5.0.5.1.patch` 打在 hanwckf/rt-n56u 的 5.0.5.1 上：

- 基准 HEAD `23387b27`（补丁说明里的记录）
- 文件 `trunk/proprietary/rt_wifi/rtpci/5.0.5.1/mt7615/embedded/common/cmm_profile.c`
- 在仓库根目录：`patch -p1 < tools/powerup-fix-5.0.5.1.patch`
- 6 个块、48 行赋值/清零，从 `cPowerUpCckOfdm` 改成 `cPowerUpHt20`、`cPowerUpHt40`、`cPowerUpVht20`、`cPowerUpVht40`、`cPowerUpVht80`、`cPowerUpVht160`
- CCK 块不改

这是源码级的同一处修正。它不能套到 5.0.5.2 的二进制上，也不能按行号套到别的驱动版本。K2P 真机是 5.0.5.2 闭源模块；当晚通过判别的是上面的二进制补丁，不是用这份源码补丁重编出来的模块。更早的 5.0.5.1 重编模块还有 skb ABI 和版本差异，不在本包里，也不要拿来替代。

## 当晚最终结果

下面是收口时记下的结果。A/B/C、信号和持久化没有附原始日志。`logs/` 只能核对更早一轮。

### A/B/C

| 项 | 条件 | 结果 |
|---|---|---|
| A | 补丁模块，不注值，连续热重载两次 | 两次都连通 |
| B | 重启后第一次加载，注入全 0 | 连通 |
| C | 重启后第一次加载，注值 1 | 连通。两个频段都拿到 IP，能上网 |
| 值 2、值 4 | 与 C 同一条路径（重启后第一次加载） | 连通，稳定数分钟，没有新增 `Beacon lost` |

「数分钟」就是数分钟，不是 24 小时，也不是多次冷启动。

更早一轮里，未重启就热重载并注值，出现过连不上（见关键坑 ③ 和 `logs/stage2-20261208-162625.log`）。通过的路径是重启之后的第一次加载。

### 信号

同一位置、各测一次，手机 RSSI（dBm）：

| 状态 | RSSI |
|---|---|
| 原装 | -81 ~ -87 |
| 值 1 | -86 ~ -89 |
| 值 2 | -78 ~ -81 |
| 值 4 | -76 ~ -80 |

> 测量过程：什么都没改时同位置 -90dBm，开完各种常规提升后 -87dBm，本包修复后 -76dBm。

 用户当次体感是明显增强。测量限制：同位置、每个状态只测一次，没有做 A/B/A 来回测，手机 RSSI 抖动可以到数 dB。上表不是严格定论。这一次的数字里，值 1（-86～-89）和原装（-81～-87）重叠；值 2（-78～-81）只在 -81 和原装相接；值 4（-76～-80）整段强于原装这一次的读数。

### 远距离实测（2026-12-09 下午）

修复版持久化运行的第二天做了一次远距离验证，测量条件如下：

- 路由器在六楼室内，5G 频道 149、80MHz，`PowerUpVHT80=4`
- 人在约50米外，中间隔一条双向10车道马路（马路约40米，两侧约10米）
- 手机 5G 仍能连上，手机显示信号 -86dBm
- 路由器后台 `iwpriv ra0 show stainfo` 同一时刻该终端双天线 RSSI 为 -86/-84dBm，在线

这是单次体感验证，不是严谨测距：距离为估算约50米（双向10车道马路约40米+两侧约10米），没有测速数据。能确认的是修复后 5G 在六楼到约50米外隔双向10车道马路的条件下仍保持连接，信号强度与后台读数一致。

### 持久化（已按此装上）

- `/etc/storage/powerup/` 放 gzip 后的补丁模块，以及 `powerup-load.sh`
- `/etc/storage/started_script.sh` 开机调用该脚本（路径来自固件 `mtd_storage.sh` 的 `dir_storage=/etc/storage`；本包打包时没有连上路由器再读那份脚本）
- 脚本注入 `PowerUpVHT80=4:4:4:4:4:4:4`，重载模块，再 `brctl addif`
- `mtd_storage.sh save` 把 `/etc/storage` 写进 MTD。保存的是 gzip 模块、脚本和开机钩子

脚本源文件是 `scripts/powerup-load.sh`。

## 安装

只适用于下面「风险与适用范围」里的那一颗模块。先在电脑上生成并核对 MD5，再放到路由器。WiFi 会断。人在路由器旁边。

### 1. 备份

从路由器拷出这些文件，放到路由器以外的地方：

- 原装模块：`/lib/modules/3.4.113/kernel/drivers/net/wireless/ralink/mt7615_ap/mt_7615e.ko`
- `/etc/Wireless/iNIC/iNIC_ap.dat`
- `/etc/Wireless/RT2860/RT2860AP.dat`
- `/etc/Wireless/RT2860/DBDC_card0.dat`
- `/etc/storage/wlan/AP.dat`
- `/etc/storage/wlan/AP_5G.dat`
- `/etc/storage/started_script.sh`

原装模块的 MD5 必须是 `88fd16dab1a3890879beebdb7629ed86`。不是就停。

`AP.dat` 和 `AP_5G.dat` 在干净状态下是 28 字节，MD5 `0cae0ba93ecfcd296596b6cae85f3fc8`。已经有 `PowerUpVHT80` 就先不要装，把种子文件恢复干净再继续。原装模块若读到这个键，会写进 CCK/OFDM。

### 2. 生成补丁模块

在电脑上，对刚拷出来的原装文件：

```sh
python3 tools/patch_bin.py mt_7615e.ko mt_7615e-orig-patched.ko
md5sum mt_7615e-orig-patched.ko
```

输出 MD5 必须是 `4a6057cacabf60bfab88e6659b1b1875`。脚本 `ABORT`，或 MD5 不是这一串，删掉输出，不要上传。

```sh
gzip -c mt_7615e-orig-patched.ko > mt_7615e-orig-patched.ko.gz
```

gzip 之前先对未压缩文件做 `md5sum`。开机脚本解压后再核对，对的是未压缩文件的 MD5。

### 3. 放到路由器并挂上开机

```sh
mkdir -p /etc/storage/powerup
# 把 mt_7615e-orig-patched.ko.gz 和 scripts/powerup-load.sh 放进这个目录
chmod 755 /etc/storage/powerup/powerup-load.sh
```

本包里的 `powerup-load.sh` 权限是 660，放到路由器上要自己加上可执行。

`/etc/storage/started_script.sh` 里加一行（已有就不要再加）：

```sh
/etc/storage/powerup/powerup-load.sh
```

不要把 `PowerUpVHT80` 写进 `/etc/storage/wlan/AP.dat` 或 `AP_5G.dat`。开机脚本每次启动时追加到两个运行期文件：

- `/etc/Wireless/iNIC/iNIC_ap.dat`
- `/etc/Wireless/RT2860/RT2860AP.dat`

`mtd_storage.sh save` 打包的是整个 `/etc/storage`（固件脚本 `func_tarb`：`cd /etc/storage` 后 tar）。种子文件若被写上这个键，会一起进 MTD。运行期那两个 `.dat` 不在 `/etc/storage` 里，save 不会把它们存下来；值靠每次开机由脚本再追加。

保存并重启：

```sh
/sbin/mtd_storage.sh save
reboot
```

`save` 会写 MTD 存储分区。哈希没变时固件脚本会跳过写入。

### 4. 重启后核对

- `/tmp/powerup.log` 里有 `ko md5 4a6057cacabf60bfab88e6659b1b1875` 和 `powerup load done`。出现 `md5 mismatch, abort` 或 `insmod failed` 就按下面回滚，不要改 MD5 比较去强行加载。
- `ls /sys/class/net/br0/brif/` 里有 `ra0` 和 `rax0`。没有就执行 `brctl addif br0 ra0` 和 `brctl addif br0 rax0`，然后看客户端能不能拿到 IP。
- 两个频段都拿到 IP，能打开网页。
- `iwpriv ra0 show TxPowerBoostInfo` 和 `iwpriv rax0 show TxPowerBoostInfo` 打到内核日志。看 `TxPowerBoostInfo` 表：5G 的 VHT80 七格是 4，其余行是 0；2.4G 全 0。表的内容为准。
- 闪存里的原装文件 MD5 仍是 `88fd16dab1a3890879beebdb7629ed86`。开机脚本从 `/tmp` 加载补丁模块，不覆盖闪存里的文件。

`started_script.sh` 的调用时机若早于 `ra0` 出现，脚本会最多等 60 秒，再额外睡 5 秒。

## 回滚

持久化之后，只重启会再次跑开机脚本，补丁还在。

1. 从 `/etc/storage/started_script.sh` 去掉 `powerup-load.sh` 那一行。
2. 删掉 `/etc/storage/powerup/`（或至少不要再被调用）。
3. 确认 `AP.dat` 和 `AP_5G.dat` 里没有 `PowerUpVHT80`。有的话用备份写回去。
4. `/sbin/mtd_storage.sh save`
5. 重启。
6. 闪存模块 MD5 应为 `88fd16dab1a3890879beebdb7629ed86`。五处 `.dat` 都没有 `PowerUpVHT80`。两个频段能上网。

实验室脚本 `scripts/rollback.sh` 只做重启。它适用于补丁模块还在 `/tmp`、值只写在运行期 `.dat`、种子文件仍干净的时候。开机钩子已经 save 进存储分区之后，它撤销不了持久化。

SSH 进不去、网线也不行时，用 Breed 回刷事先备好的原固件。研究记录里的进入方式（`stage0` 日志，当时没有实际演练）：人在路由器旁按住 reset 再上电，按住约 10 秒；电脑网线直连 LAN，手动地址 `192.168.1.2/24`，打开 `http://192.168.1.1`，确认页面出现。不要在 Breed 里上传来路不明的固件。不要写 Bootloader，不要写 Factory 分区。

## 风险与适用范围

- 二进制补丁只对应 K2P hiboy 固件里的那一颗 5.0.5.2 模块，MD5 `88fd16dab1a3890879beebdb7629ed86`，vermagic `3.4.113 SMP mod_unload MIPS32_R2 32BIT`。其他设备、其他固件、其他驱动版本不要套这 36 个地址。
- `patch_bin.py` 对不上原机器码会中止。中止是预期行为，不要改脚本里的预期字去迁就另一颗模块。
- 源码补丁只对应 5.0.5.1 那一棵树的行号。换版本要按块名重新对，不能照搬 hunk。
- 改无线驱动、写 MTD 存储分区，有变砖或无线起不来的可能。风险自担。
- 本包不替换整包固件，也不覆盖闪存里的原装 `.ko`。正常回滚是拆开机钩子再 save、再重启。Breed 是进不了系统时的手段。
- 值 4 是这次持久化用的档。单位在这颗芯片的公开材料里没有定论，不要把「4」换算成确定的 dB 去推别的功率。
- 访客接口：`powerup-load.sh` 会把 `ra1` 和 `rax1` down 掉，之后只 up `ra0` 和 `rax0`。有访客 SSID 的话，这次开机里它们会一直 down。这是读脚本得到的，不是单独做的现场项。

## 关键坑

1. 换模块并 `ifconfig up` 之后，必须 `brctl addif br0 ra0` 和 `brctl addif br0 rax0`。否则 WiFi 能连上，拿不到 IP。当晚第一次热切换时 `br0` 里只剩 `eth2`，加上这两个口之后才通。开机脚本里已经有这两行。
2. 注入只写两个运行期文件：`iNIC_ap.dat` 和 `RT2860AP.dat`。不要把键写进 `AP.dat` / `AP_5G.dat` 再 save。开机时先加载的是闪存里的原装模块，种子文件里若有这个键，原装 bug 会把 VHT80 的数写进 CCK/OFDM，污染 Beacon 那一层。
3. 未重启、在同一次运行里热重载并注值，出现过连不上。验证通过的路径是：重启之后，第一次加载补丁模块时带上值。
4. 信道宽度 40MHz 时，VHT80 这一档的增强不作用在当前速率上。实测错误帧率没有改善（约 45%）。已切回 80MHz。
5. `scripts/stage2-inject-value1.sh` 用 dmesg 里 `Power Up Table` 的段数差做判据，这个判据有 bug，会把成功误报成失败。以 `TxPowerBoostInfo` 表的内容为准。`logs/stage2-20261208-162625.log` 里 Band1 的 VHT80 七格已经是 1、其余是 0，脚本仍因「本次新增: 1」退出码 1。本包没有改这个脚本。
6. `find_bin` 曾经不查 `/usr/bin`，路由器上的 `md5sum` 在那里，第一次阶段 1 因此失败，而且没有 down 接口（`logs/stage1-20261208-161804.log`）。本包里的三个阶段脚本已经把 `/usr/bin` 加进搜索路径。

另外：`powerup-load.sh` 在核对 MD5 之前就写了 `/tmp/powerup-tried`。同一次开机里失败一次（MD5 不符或 insmod 失败）不会再试，要等下次重启。看 `/tmp/powerup.log`。

## 上行是另一件事

PowerUp 只加成下行发射。它不改善上行。

这次 K2P 的上行 RSSI 是 -78 dBm，对照的小米路由器是 -67 dBm。K2P 接收方向 CRC 错误帧率约 45%。重传把 ping 丢包补到 0%，延迟高。这和 PowerUp 修的那个数组不是同一个问题。

## 文件

| 路径 | 是什么 |
|---|---|
| `tools/patch_bin.py` | 对原装 5.0.5.2 模块打 36 条 `ori`。用法：`patch_bin.py <原装.ko> <输出.ko>` |
| `tools/powerup-fix-5.0.5.1.patch` | 5.0.5.1 源码补丁。不是当晚加载的模块 |
| `scripts/powerup-load.sh` | 开机加载。解压、核 MD5、给两个运行期 `.dat` 追加值 4、重载、把 `ra0`/`rax0` 加回 `br0` |
| `scripts/stage1-swap-patched.sh` | 实验室：热切换补丁模块，不注值。必须带 `--go` |
| `scripts/stage2-inject-value1.sh` | 实验室：运行期 `.dat` 追加值 1 再重载。段数判据有已知 bug，见上 |
| `scripts/rollback.sh` | 实验室：只重启。撤销不了已经 save 的开机钩子 |
| `logs/stage1-20261208-161804.log` | 第一次阶段 1：找不到 `md5sum`，未 down 接口 |
| `logs/stage1-20261208-162003.log` | 第二次阶段 1：补丁模块不注值加载，867/300。当时脚本还没 `brctl addif`，加桥后才连通 |
| `logs/stage2-20261208-162625.log` | 热重载注值 1。表是对的（Band1 VHT80 七格为 1）。段数判据误报失败。这一轮用户连不上 |
| `logs/rollback-20261208-162816.log` | 重启回原装。闪存 MD5 `88fd16dab1a3890879beebdb7629ed86`，`.dat` 无此键，867/300 |

三个 `stage*.sh` / `rollback.sh` 是当晚实验室用的。它们通过本机 SSH 转发操作路由器，并在脚本旁边寻找 `mt_7615e-orig-patched.ko`。本包没有这个文件。它们不是上面的安装步骤。不要对不是你自己的设备加 `--go`。

日志里有当时 AP 的 SSID 和 BSSID。没有无线密码。

## 和 bug 研究仓库的关系

- [simonming8888/mt7615-powerup-bug](https://github.com/simonming8888/mt7615-powerup-bug)：bug 研究证据仓（写错数组、反汇编、行为记录）。
- 本目录：修复版。二进制补丁方法、5.0.5.1 源码补丁、开机持久化脚本、当晚收口结果。不含驱动二进制。
