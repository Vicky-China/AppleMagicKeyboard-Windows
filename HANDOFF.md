# HANDOFF — 妙控键盘 Windows 媒体键（最终版）

> 交接对象：另一个 dsh / 另一台机器上的我。读完这份就能接着干，不用翻历史。
> 当前状态（2026-12-10）：驱动 `AppleKeyMedia17` 已装、签名 Valid、挂在 COL01、代理运行中、testsigning 开、Secure Boot 关、HVCI 关。地球(🌐)+F 行 = 媒体，裸按 F = 标准键，锁定键 = 锁屏。

## 1. 项目是什么

Apple Magic Keyboard（2024 USB-C 款，`USB\VID_05AC&PID_0320`）在 Windows 上的媒体键驱动。
本机是 ASUS ROG 笔记本，内置键盘必须不受影响 —— 所以只对这支键盘的键盘集合下手（`HID\...COL01`，`Service=kbdhid`）。

## 2. 产物（`D:\keyboard-fix\final\`）

| 文件 | 说明 |
|---|---|
| `AppleKeyMedia17.sys` | WDM 过滤驱动，11,672 字节，测试证书签名 |
| `AppleKeyMediaAgent.exe` | 用户态代理，10,240 字节 |
| `install.ps1` | 安装/更新：验签名 → 建服务 → 挂 COL01 → 写配置 → 自启代理 |
| `uninstall.ps1` | 摘过滤器 → 删服务/镜像 → 删自启，键盘回原厂 |
| `README.md` | 面向使用者的说明（键位表、前置要求、排障） |
| `src/AppleKeyMedia17.c` | 驱动源码 |
| `src/media-agent.cs` | 代理源码（csc 编译） |

运行期配置在 `D:\keyboard-fix\agent\`：`device.txt`（`\\.\AppleKeyMediaCtl_AppleKeyMedia17`）、`mode.txt`（`1`）、`AppleKeyMediaAgent.exe`。

> 原实验目录（probe/usbtap/hidtap/media1x 等）已全部删除，只剩这份。要重做实验别再把过滤器挂到 COL02/COL03 或 USB 层——历史上 4 次蓝屏都是那么来的。

## 3. 协议（已实测，不要再猜）

报文 10 字节：`[0]=0x01(report id) [1]=修饰键 [2]=保留 [3..8]=按键码 [9]=特殊键字节`

`[9]` 的位：

| 位 | 含义 |
|---|---|
| `0x01` | Eject（旧款） |
| `0x02` | 🌐/Fn 按住 |
| `0x08` | 右上角锁定键按下（松开为 0） |

其它事实：
- 裸按 F1–F12 时 `[9]=0x00`，键码 `[3]` = `0x3A`–`0x45`；🌐+F 时同样出键盘报文，只是 `[9]` 带 `0x02`
- 蓝牙连接（`HID\{00001124-...}_VID&0001004C_PID&0320`）只有 COL01/COL02，没有 COL03；报文格式一样，`[9]` 一样有 0x02
- 消费者集合（COL02）**不要碰**：用户态 ReadFile 恒 `err=1784`，内核自建 IRP 会蓝屏

## 4. 驱动结构（`src/AppleKeyMedia17.c`）

- WDM HID **lower filter**，`IoAttachDeviceToDeviceStack` 挂到键盘集合；只读不改报文
- 控制设备名随服务名生成：`\Device\AppleKeyMediaCtl_<svc>` + `\DosDevices\AppleKeyMediaCtl_<svc>`（换服务名不撞车）
- IOCTL（用户态值）：
  - `IOCTL_APMEDIA_GET_EVENTS` = `0x222080`（`CTL_CODE(FILE_DEVICE_UNKNOWN, 0x820, METHOD_BUFFERED, FILE_ANY_ACCESS)`）
  - `IOCTL_APMEDIA_SET_RAW` = `0x2220A0`（function 0x828，打开 raw 事件记录）
  - 输出头 `[ULONG Total][ULONG Count]`，之后每条事件 16 字节 `{LONGLONG Time; ULONG Usage; ULONG Flags}`
- Flags：`0x40`=Ctrl 组合、`0x100`=消费者集合、`0x200`=raw 诊断、`0x400`=键盘集合；**`(Flags >> 16) & 0xFF` = 报文字节 [9]**
- 队列 64 条环形，`KeAcquireSpinLock` 保护；`IRP_MJ_READ` 完成例程里取 MDL/UserBuffer/SystemBuffer（顺序固定），挂起必须 `IoMarkIrpPending`
- 关键：`IoCreateDevice` 的控制设备**必须**用 `sizeof(DEVICE_EXTENSION)`，dispatch 里先判 `dev == ControlDevice` 再碰 `Next`（漏了会 `0xC0000005` 蓝屏，踩过）

## 5. 代理逻辑（`src/media-agent.cs`）

- 启动：`CreateFile(\\.\AppleKeyMediaCtl_<svc>)` 失败重试 30×2s → `SET_RAW(true)` → 循环 `GET_EVENTS`
- `mode.txt`：`1` = 地球+F 媒体 / 裸按 F 标准；`0` = 反过来。改完要重启代理
- 取 `Flags & 0x400`（键盘）的事件，`byte9 = (Flags >> 16) & 0xFF`
  - `byte9 & 0x02` → 地球按住：F1/F2 亮度 −/+10（WMI `WmiMonitorBrightnessMethods.WmiSetBrightness`）、F3 `Win+Tab`、F4 `Win`、F5 `Win+H`、F6 `Win+A`、F7 上一曲 `0xB1`、F8 播放暂停 `0xB3`、F9 下一曲 `0xB0`、F10 静音 `0xAD`、F11 音量− `0xAE`、F12 音量+ `0xAF`
  - `byte9 & 0x08` 上升沿 → `LockWorkStation()`
- 另有 Ctrl+F1..F12 分支（驱动对 `mods=Ctrl` 的报文打 `0x40` 标记），映射同上，属于附带能力
- 媒体/音量用 `keybd_event` 注入；日志 `%TEMP%\AppleKeyMediaAgent.log`（生命周期始终写，按键明细需 `--debug`）
- 单实例互斥 `Global\AppleKeyMediaAgent`；双击运行就重启一个

## 6. 环境要求（缺一不可）

1. `bcdedit /set testsigning on` + 重启（桌面右下角「测试模式」水印；可用 Watermark_Remover 的 SignGuiPatcher 隐藏）
2. **Secure Boot 关闭**（BIOS；开着就设不进 testsigning）
3. **HVCI / 内存完整性关闭**（开着会拒绝测试签名驱动）
4. 签名证书：`CN=AppleKbdProbe9 Test Cert`，指纹 `A99A5CC0925C47F8DB91066510E7A1E50A65C415`，在 `Cert:\LocalMachine\My` + `Root` + `TrustedPublisher`

重签命令：
```
signtool sign /fd sha256 /sha1 A99A5CC0925C47F8DB91066510E7A1E50A65C415 /s My /sm AppleKeyMedia17.sys
```

## 7. 重新编译（脚本已删，命令行如下）

驱动（需要 WDK 10.0.26100 的 cl/link）：
```
cl /c /kernel /GS- /Zl /W4 /D_AMD64_ /D_WIN32_WINNT=0x0A00 /DNTDDI_VERSION=0x0A000000 ^
   /I"%WDK%\Include\10.0.26100.0\km" /I"%WDK%\Include\10.0.26100.0\shared" AppleKeyMedia17.c
link /DRIVER /SUBSYSTEM:NATIVE,6.02 /ENTRY:DriverEntry /NODEFAULTLIB /MERGE:.rdata=.data ^
     AppleKeyMedia17.obj ntoskrnl.lib /OUT:AppleKeyMedia17.sys
```
注意：include 不能同时带 `ucrt` 和 `km\crt`（会 `_locale_t` 重定义）；`IOCTL_HID_READ_REPORT` 要自己 `#define` 成 `0x000B000B`。

代理：
```
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /target:winexe /platform:x64 /optimize+ /r:System.Management.dll media-agent.cs
```

## 8. 踩过的坑（复现前先看）

| 坑 | 现象 | 正解 |
|---|---|---|
| 注册表 `PSObject.Properties['LowerFilters']` | 永远返回 False，清理脚本空转，旧过滤项堆积 | 只用 `Get-ItemProperty -LiteralPath ... -Name LowerFilters` / `Set-ItemProperty` |
| 未签名驱动挂上去 | 设备 Code **52**，键盘停摆 | 先 `Get-AuthenticodeSignature` 必须 `Valid` 再挂 |
| `LowerFilters` 指向不存在的服务 | 设备 Code **19**「配置信息不完整」 | 正确 strip + `pnputil /restart-device`；仍不行就 `/remove-device` + `/scan-devices` |
| `sc create "binPath= ..."` 单串传参 | ImagePath 带前导空格，启动报错误 3 | 用数组分参数，再显式 `Set-ItemProperty ImagePath` |
| 内核里自己往 HID 栈发 IRP | `0x0000007E`（3 次） | 不要做；要观察走只读完成例程 |
| 往 HID 栈塞抓包过滤器 | `0x3B` / `0x18B` 蓝屏 | 同上，不要做 |
| 代理被杀后按键无反应 | 只是没进程 | 重跑 `AppleKeyMediaAgent.exe`（它不在服务里） |
| 用 `sc.exe` 通配 `Get-Service AppleKeyMedia*` | 查不到 | 内核服务用 `sc.exe query <名字>` |

## 9. 已知未完成项

- **蓝牙重连自动挂载**：原先有个 `AppleKeyMedia.AttachWatcher` 计划任务（轮询 PnP 补齐 `LowerFilters`），在修 Code 19 时被删了。USB 口插拔没问题（过滤器挂在设备节点上，重启也保留）；蓝牙从「配对但没连过」到「连上」时，新实例需要手工补一次 `LowerFilters`（跑 `install.ps1` 即可，它会处理所有现存 `kbdhid` 节点）。
- 锁定键只在驱动层验证过 `[9]&0x08`，锁屏动作本身应可用；如果表现为「按一下黑屏但要等几秒」属于 Windows 的锁屏动画，不是 bug。
- 上游若想彻底免 testsigning，得走 EV 证书 + 微软 Attestation/WHQL 签名，个人项目不划算；不要相信「关掉 testsigning 驱动还能加载」的说法（那是 EFI 二进制的事，内核驱动不行）。

## 10. 回滚 / 救急

- 正常卸载：`powershell -ExecutionPolicy Bypass -File D:\keyboard-fix\final\uninstall.ps1`（管理员）
- 键盘完全不能打字：同样跑 `uninstall.ps1`；它摘过滤器并重启节点
- 彻底还原系统：跑完后 `bcdedit /set testsigning off`，重启，再去 BIOS 开 Secure Boot / 回 Windows 开内存完整性