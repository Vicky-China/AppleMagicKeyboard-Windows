# Apple 妙控键盘 → Mac 风格媒体键（Windows 11）

最终可用方案（2026-12-09 定稿）。只作用于这把 2024 款 USB-C 妙控键盘
（`USB\VID_05AC&PID_0320`），笔记本键盘不受影响。

## 怎么工作的

键盘的 COL01 键盘集合报文是 **10 字节**：

```
[0]=0x01 report id  [1]=修饰键  [2]=保留  [3..8]=按键 usage  [9]=特殊键字节
byte 9: bit 0x01 = Eject, bit 0x02 = 地球键(🌐/Fn) 正被按住
```

这是之前一直漏掉的关键：所有探针都只抄前 8 字节，所以「地球键不存在」的结论是错的。
实测：

```
单按 🌐        key=0x00  b9=0x02
🌐 + F11       key=0x44  b9=0x02
单按 F11       key=0x44  b9=0x00
```

同一个 F11，靠 `b9` 的 bit1 就能区分地球键是否按住。

## 组件

| 组件 | 位置 |
|---|---|
| 驱动源码 | `D:\keyboard-fix\driver\media13.c` |
| 构建脚本 | `D:\keyboard-fix\driver\build13.ps1` |
| 驱动镜像 | `C:\Windows\System32\drivers\AppleKeyMedia13.sys` |
| 服务 | `AppleKeyMedia13`（kernel / demand） |
| 挂载点 | COL01 实例键的 `LowerFilters = AppleKeyMedia13` |
| 部署脚本 | `D:\keyboard-fix\driver\deploy13.ps1`（管理员） |
| 代理源码 | `D:\keyboard-fix\agent\media-agent.cs` |
| 代理程序 | `D:\keyboard-fix\agent\AppleKeyMediaAgent.exe` |
| 代理设备 | `D:\keyboard-fix\agent\device.txt` → `\\.\AppleKeyMediaCtl_AppleKeyMedia13` |
| 代理自启 | `%APPDATA%\...\Startup\AppleKeyMediaAgent.lnk` |
| 代理日志 | `%TEMP%\AppleKeyMediaAgent.log`（`--debug` 才记按键） |
| 部署日志 | `D:\keyboard-fix\driver\deploy13-log.txt` |

驱动逻辑（`ProcessKeyboardReport`）：
- `b9 & 0x02`（地球键按住）或任何真实修饰键 → 原样放行，标准 F 键
- 裸按 F1–F12 → 从报文里清除该 usage，并发一条事件给代理

## 映射

| 按键 | 动作 |
|---|---|
| F1 / F2 | 亮度 −10 / +10 |
| F3 | Win+Tab |
| F4 | Win |
| F5 | Win+H |
| F6 | Win+A |
| F7 / F8 / F9 | 上一曲 / 播放暂停 / 下一曲 |
| F10 | 静音 |
| F11 / F12 | 音量 −/＋ |
| 🌐 + F1–F12 | 标准 F 键（放行） |
| Ctrl/Alt/Shift/Win + F | 放行 |

## 安装 / 卸载

装（管理员）：

```
powershell -NoProfile -ExecutionPolicy Bypass -File D:\keyboard-fix\driver\deploy13.ps1
```

出问题（键盘打不了字 / 设备异常）用笔记本键盘跑（管理员）：

```
powershell -NoProfile -ExecutionPolicy Bypass -File D:\keyboard-fix\driver\fix13.ps1
```

它会摘掉所有我们的过滤器、删服务、停代理、重启苹果设备。
`finish13.ps1` 用于清理旧探针残留（服务和 .sys）。

## 前提与代价

- `bcdedit testsigning` 必须为 **on**，Secure Boot 必须 **关**，HVCI（内存完整性）必须 **关**
  —— 自签驱动进不了这两道门。想开回内存完整性就得放弃这套驱动。
- 设备节点上不要挂别的 HID 过滤器（之前 probe 系列会把键盘搞成
  `CM_PROB_DISABLED_SERVICE`）。
- 内核驱动里不要自己往 HID 栈发 `IOCTL_HID_READ_REPORT`（实测直接 0x7E 蓝屏）。

## 踩过的坑

- `Test-Path`/注册表路径在这台机器上**大小写敏感**：Enum 里的实例键是真小写
  `a&2cea55d0&0&0000`，PnP 给的是大写，直接拼路径会「key NOT FOUND」→ 必须枚举 Enum 用 `-ieq` 比。
- `IOCTL_HID_READ_REPORT` 真实值是 `0x000B000B`，`CTL_CODE(FILE_DEVICE_KEYBOARD, 0x0B, ...)` 算出来是错的 `0x000B002F`。
- 过滤器完成例程漏 `if (Irp->PendingReturned) IoMarkIrpPending(Irp);` 会让键盘读链断掉（不能打字）。
- `sc create` 内联 `"binPath= ..."` 会写出带前导空格的 ImagePath；要用数组分参数 + 显式写 ImagePath。
- 给用户的 .ps1 必须**纯 ASCII**（PS 5.1 默认 GBK 会把中文字符串解析崩）。