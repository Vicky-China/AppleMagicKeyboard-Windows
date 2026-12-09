# Apple Magic Keyboard (USB-C, 2024) — Windows 媒体键驱动

让 **2024 款 USB-C 妙控键盘**（`USB\VID_05AC&PID_0320`）在 Windows 上按 Mac 习惯工作：

- **🌐（地球 / Fn）+ F1–F12** → 媒体动作（亮度、任务视图、播放控制、静音、音量）
- **裸按 F1–F12** → 保持标准 F 键，不劫持
- **其它键盘（含笔记本自带键盘）完全不受影响**

本项目是一个 **HID 下层过滤驱动 + 用户态代理** 的最小实现，不依赖任何商业软件。

> ⚠️ 使用自签名内核驱动，需要 `testsigning on` + 关闭 Secure Boot / HVCI。详见「环境要求」。

---

## 为什么需要驱动

妙控键盘的 F 键报文长这样（10 字节，Report ID = 1）：

```
01 00 00 3A 00 00 00 00 00 00     ← 裸按 F1
01 00 00 3A 00 00 00 00 00 02     ← 🌐 + F1      （第 10 字节 bit1 = 地球键按下）
01 00 00 44 00 00 00 00 00 02     ← 🌐 + F11
01 00 00 44 00 00 00 00 00 00     ← 裸按 F11
```

关键点：**地球键没有独立报文**，它只体现在报文第 10 字节（`report[9]`）的 `bit1 (0x02)` 上；
而 F 键的 usage 与裸按完全相同（`0x3A`–`0x45`）。

所以「区分地球键」必须在**内核层读原始报文**——用户态 Raw Input 能读到这个字节，
但**拦不住**已经发给系统的标准 F 键，会同时触发全屏/刷新等原生行为。

这套结论与以下两个项目互相印证（本项目受它们启发）：

- [WinAppleKey](https://github.com/samartzidis/WinAppleKey) — A1644 驱动，`buf[8] & 0x2 = Fn`
- Linux 内核 `hid-apple.c` — 已支持 2024 款（`USB_DEVICE_ID_APPLE_MAGIC_KEYBOARD_2024`），
  同一套「特殊字节 → Fn 状态机 → F 键翻译」思路

---

## 架构

```
妙控键盘 (COL01 键盘集合)
      │  HID 报文 (IRP_MJ_READ)
      ▼
AppleKeyMedia14.sys   ← COL01 的 LowerFilters（本项目的核心）
      │  识别 report[9] & 0x02，命中则吞掉该键并压入事件队列
      │  控制设备：\\.\AppleKeyMediaCtl_AppleKeyMedia14
      ▼
AppleKeyMediaAgent.exe  ← 用户态代理，开机自启
         读事件队列 → SendInput / WMI 亮度控制
```

| 组件 | 作用 |
|---|---|
| `driver/media14.c` | WDM HID 下层过滤器。Fn 模式判据、吞键、事件队列、控制 IOCTL |
| `agent/media-agent.cs` | 读事件、执行媒体动作、单实例互斥、开机自启 |
| `driver/build14.ps1` | 用 `cl.exe`/`link.exe` 编译驱动（无需 WDK 工程） |
| `driver/deploy14.ps1` | 签名 → 安装服务 → 挂 LowerFilters → 部署代理（一键） |
| `driver/fix13.ps1` | 应急回滚：摘掉所有过滤器、删服务、恢复键盘 |
| `driver/restore-testsigning.ps1` | 重新打开 testsigning 并重启 |

### 驱动接口

| 名称 | 值 | 说明 |
|---|---|---|
| `IOCTL_APMEDIA_GET_EVENTS` | `0x222080` | 读事件队列（64 条 × 16 字节） |
| `IOCTL_APMEDIA_SET_MODE` | `0x2220B0` | `0` = 裸按 F 出媒体；`1` = 🌐+F 出媒体（默认） |

事件条目：`{ LONGLONG Time; ULONG Usage; ULONG Flags; }` → 输出头 `[Total][Count]`。

### 按键映射（🌐 + F 行）

| 键 | 动作 | 键 | 动作 |
|---|---|---|---|
| F1 | 亮度 −10% | F7 | 上一曲 |
| F2 | 亮度 +10% | F8 | 播放/暂停 |
| F3 | 任务视图 (Win+Tab) | F9 | 下一曲 |
| F4 | 开始菜单 (Win) | F10 | 静音 |
| F5 | 听写 (Win+H) | F11 | 音量 − |
| F6 | 通知中心 (Win+A) | F12 | 音量 + |

映射表在 `agent/media-agent.cs` 的 `Act()` 里，改完重新编译即可。

---

## 环境要求

- Windows 11 x64（在 build 26300 / 26H2 上验证）
- `testsigning on`
- Secure Boot **关闭**（BIOS）
- HVCI / 内存完整性 **关闭**

```powershell
# 管理员
bcdedit /set testsigning on
# BIOS 里关闭 Secure Boot，然后重启
```

> 只要驱动还在，`testsigning` 就不能关，否则 COL01 会变成
> `CM_PROB_UNSIGNED_DRIVER (Code 52)`，键盘媒体功能消失。

## 构建

需要：Visual Studio Build Tools（`cl.exe` / `link.exe`）、Windows SDK（`signtool.exe`）、管理员权限。

```powershell
# 1. 编译
powershell -ExecutionPolicy Bypass -File .\driver\build14.ps1
# 产物：driver\AppleKeyMedia14.sys（约 10 KB）

# 2. 部署（签名 + 安装 + 挂载 + 启动代理）
#    脚本里 $thumb 是签名证书指纹，需换成你自己的证书
powershell -ExecutionPolicy Bypass -File .\driver\deploy14.ps1
```

> 脚本里的 `D:\keyboard-fix\...` 是作者本机路径，换机器记得改成自己的目录。

`deploy14.ps1` 会：
1. 给 `AppleKeyMedia14.sys` 签名（证书需在 `Cert:\LocalMachine\My`，且有私钥）
2. 复制到 `C:\Windows\System32\drivers\`
3. `sc create AppleKeyMedia14` + 启动
4. 把 `AppleKeyMedia14` 写进 COL01 的 `LowerFilters`（保留已有项）
5. 重启 COL01 设备
6. 写 `agent\device.txt` / `mode.txt`，替换并启动代理

## 卸载 / 回滚

```powershell
# 管理员：摘过滤器 + 停服务 + 删服务，键盘立即恢复原厂行为
powershell -ExecutionPolicy Bypass -File .\driver\fix13.ps1
```

之后可以关 testsigning、开 Secure Boot / HVCI。

## 已验证

- 2026-12-09：🌐+F1–F12 全部触发（`AppleKeyMediaAgent.log` 有完整记录）
- 亮度 100% → 20% → 60% 实测可见
- 音量通过 Core Audio 探针确认 38% → 48%
- 拔插键盘、重启后自动生效（驱动在开机时挂载，不依赖握手）

## 已知限制

- 地球键**只能**通过报文第 10 字节识别，固件不给独立 usage
- 需要关闭 Secure Boot / HVCI（自签名内核驱动）
- 2024 款键盘的 vendor collection（COL03）不参与本方案
- 其它 Apple 型号（A1644 等）报文布局可能不同，需自行调整 `report[9]`

## 目录

```
driver/   驱动源码、编译/部署/回滚脚本
agent/    用户态代理源码
tools/    调试工具（读事件队列、打开 raw 日志）
docs/     调研笔记、参考实现（WinAppleKey、Linux hid-apple）
```

## 许可

MIT。参考实现的版权归各自项目所有（见 `docs/reference-*.c` 头部）。
