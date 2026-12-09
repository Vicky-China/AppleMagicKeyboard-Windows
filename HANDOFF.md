# 交接文件 — Apple Magic Keyboard (USB-C 2024) Windows 媒体键项目

> 写给接手这个仓库的 WSL 侧 dsh / 任何后来者。
> 最后更新：2026-12-09 22:00（北京时间，Windows 侧 `lead`）

---

## 1. 一句话状态

**核心目标已完成并实测通过**：2024 款 USB-C 妙控键盘在 Windows 上，
`🌐(Fn) + F1–F12` 触发媒体动作，裸按 F1–F12 保持标准键，笔记本键盘零影响。

实现方式：**自研 WDM HID 下层过滤驱动（`AppleKeyMedia14.sys`）+ 用户态代理（`AppleKeyMediaAgent.exe`）**，
不依赖 Magic Utilities / Boot Camp / KeyMagic。

当前机器（`ROG Strix G16`，Win11 build 26300）上的落地状态：

| 项 | 值 |
|---|---|
| `testsigning` | **on**（必需） |
| Secure Boot | 关（BIOS） |
| HVCI / 内存完整性 | 关 |
| 服务 | `AppleKeyMedia14`（kernel, demand），由 PnP 在 COL01 挂载时自动拉起 |
| COL01 `LowerFilters` | `AppleKeyMedia14` |
| 代理 | `D:\keyboard-fix\agent\AppleKeyMediaAgent.exe`，启动文件夹快捷方式自启 |
| 模式 | `agent\mode.txt = 1`（🌐+F 出媒体） |

> ⚠️ 交接时点（21:57）用户曾把 testsigning 关掉导致 COL01 `Code 52`。
> 修复脚本：`driver\restore-testsigning.ps1`（管理员运行后重启）。

---

## 2. 硬件与设备

- 键盘：`USB\VID_05AC&PID_0320\JMDHXU01T0A0001PF4`（2024 款 USB-C 妙控键盘，带 Touch ID 的版本同 VID/PID）
- 复合设备三个接口：
  - `MI_00` — Boot Keyboard，本机一直 `Code 10 / 0xC000001D`（HID 报表描述符未通过校验），**不要碰**
  - `MI_01` — 键盘主接口，`Service=HidUsb`，正常
  - `MI_01&COL01` — Keyboard 集合（kbdhid 独占）→ **本项目的过滤器挂这里**
  - `MI_01&COL02` — 用户控制集合（consumer page）
  - `MI_01&COL03` — 厂商私有集合（page `0xFF00`）
- 实例后缀每次重启会变（例如 `A&2CEA55D0&0&0000`），**脚本必须动态查找**，
  不能硬编码实例 ID。参考 `deploy14.ps1` 里的 `Find-AppleKeys` / `Find-InstanceKey`。

---

## 3. 核心发现（按时间顺序，带证据）

1. **裸按 F 键**：COL01 发 10 字节报文 `01 00 00 3A..45 00 00 00 00 00 00`，
   Report ID = 1，byte3 = HID usage（F1=0x3A … F12=0x45）。
2. **地球键曾经"不可见"**：所有早期探针只抄前 8 字节，`report[9]` 从未记录。
   实际上 —— **地球键就藏在 `report[9]` 的 bit1**：
   - `report[9] == 0x02` ⇔ 地球/Fn 按住
   - `report[9] == 0x00` ⇔ 没按
   - 证据（probe12 日志，2026-12-09 21:25）：
     ```
     21:25:36.837 key=0x00 b9=0x02    ← 单按 🌐
     21:25:38.549 key=0x44 b9=0x02    ← 🌐 + F11
     21:25:39.877 key=0x44 b9=0x00    ← 裸按 F11
     ```
3. **🌐+Fn 时固件仍发标准 F 键 usage**，不做任何转换；所以"媒体键"必须由驱动/软件做。
4. **COL02 的消费者报文在原生 Windows 下读不出来**：
   用户态 `ReadFile` 恒 `ERROR_INVALID_USER_BUFFER (1784)`，
   `HidD_GetInputReport`/`GetFeature` 报 87/1784；
   内核里自己发 `IOCTL_HID_READ_REPORT` 会蓝屏（见第 7 节）。
5. **第三方内核抓包工具在本机会蓝屏**：USBPcap 触发 `0x18B SECURE_KERNEL_ERROR`，
   自研 HID 嗅探过滤器触发 `0x7E`。**不要再往设备栈里塞抓包驱动。**
6. **Magic Utilities (MU) 的机制**（已卸载，仅作参考）：
   - 它靠 `MagicKeyboard.sys`（MI_01 下层过滤器，WHQL 签名）在每次设备连接时
     通过加密通道下发"进入 Apple 模式"的命令，之后键盘**固件自己**在 COL02 发消费者报文；
   - 拔插键盘后失效，重开 MU 才恢复 → 说明不是固件永久状态；
   - 它的 App↔驱动协议用 BCrypt 加密，静态抄不出报文。
7. **Linux 内核 `hid-apple.c` 已支持 2024 款**（`USB_DEVICE_ID_APPLE_MAGIC_KEYBOARD_2024`），
   其 `magic_keyboard_2021_and_2024_fn_keys[]` 映射表可作为键位参考（`docs/reference-linux-hid-apple.c`）。
8. [WinAppleKey](https://github.com/samartzidis/WinAppleKey)（A1644 驱动）确立了
   "特殊键字节 + FakeFn 状态机"的范式：`buf[8] & 0x2 = Fn`，
   Fn+F1–F12 → F13–F24（`docs/reference-A1644.c`）。

---

## 4. 代码结构与关键常量

```
driver/
  media14.c                最终版驱动（Fn 模式，默认 🌐+F 出媒体）
  media13.c                备选：裸按 F 出媒体
  media-v1-reference.c     最早的可用版本（只处理 F1/F2/F10/F11/F12）
  build14.ps1              cl/link 编译，产物约 10 KB
  deploy14.ps1             签名 + 安装 + 挂载 + 代理部署
  fix13.ps1                应急回滚（摘过滤器、删服务、恢复键盘）
  restore-testsigning.ps1  重新开 testsigning 并重启
  check-state.ps1          一次性打印环境/设备/服务状态（排障用）
  finish13.ps1             清理旧探针服务与 .sys
agent/
  media-agent.cs           用户态代理（单实例互斥、事件循环、SendInput）
tools/
  DumpLog11.cs             读事件队列调试工具（IOCTL 0x222080）
  RawOn.cs                 打开驱动 raw 诊断日志（IOCTL 0x2220A0）
docs/
  NOTES-magic-utilities.md 对 MU 的逆向笔记
  reference-A1644.c        WinAppleKey 报文处理源码
  reference-linux-hid-apple.c  Linux 上游驱动（2024 支持）
```

### 驱动常量

| 宏 | 值 | 备注 |
|---|---|---|
| `IOCTL_APMEDIA_GET_EVENTS` | `CTL_CODE(UNKNOWN, 0x820, BUFFERED, ANY)` = **0x222080** | 读事件 |
| `IOCTL_APMEDIA_SET_MODE` | `... 0x82C ...` = **0x2220B0** | `0` 裸按媒体 / `1` Fn 媒体 |
| `IOCTL_APMEDIA_SET_RAW` | `... 0x828 ...` = **0x2220A0** | 打开/关闭诊断日志 |
| `IOCTL_APMEDIA_SET_CONSUMER` | `... 0x824 ...` = **0x222090** | 消费者集合开关（历史遗留） |
| `FN_BIT` | `0x02` | `report[9] & FN_BIT` |
| 事件结构 | `{ LONGLONG Time; ULONG Usage; ULONG Flags; }` | 16 字节，队列 64 条 |
| 控制设备名 | `\Device\AppleKeyMediaCtl_<服务名>` | `DriverEntry` 从 `RegistryPath` 取服务名生成 |

### 代理约定

- 设备路径：读 `D:\keyboard-fix\agent\device.txt`（首行以 `\\.\` 开头才采用），否则回退 `\\.\AppleKeyMediaCtl6`
- 模式：读 `D:\keyboard-fix\agent\mode.txt`（`0`/`1`），启动时通过 `IOCTL_APMEDIA_SET_MODE` 下发
- 日志：`%TEMP%\AppleKeyMediaAgent.log`（生命周期事件始终写；按键明细需 `--debug`）
- 单实例：`Global\AppleKeyMediaAgent` 互斥体

---

## 5. 构建与部署（在用户机器上）

前提：VS Build Tools + Windows SDK、管理员 PowerShell、`testsigning on`、Secure Boot off。

```powershell
# 编译（D:\keyboard-fix 为本机路径，仓库里按相对路径改）
powershell -ExecutionPolicy Bypass -File .\driver\build14.ps1

# 部署
powershell -ExecutionPolicy Bypass -File .\driver\deploy14.ps1
```

`deploy14.ps1` 的签名证书指纹是写死的（本机 `A99A5CC0925C47F8DB91066510E7A1E50A65C415`，
`CN=AppleKbdProbe9 Test Cert`），其他机器需要：
1. 新建自签证书（`New-SelfSignedCertificate -Type CodeSigningCert ...`）
2. 导入 `Cert:\LocalMachine\Root` 与 `TrustedPublisher`
3. 改 `deploy14.ps1` 里的 `$thumb`

部署完成后验证：

```powershell
.\driver\check-state.ps1
# 期望：COL01 Status OK；LowerFilters = AppleKeyMedia14；
#       AppleKeyMedia14 Running；agent running；fn mode = 1
```

---

## 6. 回滚

```powershell
powershell -ExecutionPolicy Bypass -File .\driver\fix13.ps1
```

作用：摘掉所有 `AppleKeyMedia*` / `AppleKbdProbe*` / `AppleSniff` 过滤项，
删对应服务，停代理，重启键盘设备。结束后键盘回到原厂行为
（裸按 F 是标准 F 键，🌐+F 也是标准 F 键）。

如果只想临时关掉媒体功能：停代理 + `sc stop AppleKeyMedia14` 不够（过滤器还在），
必须摘 `LowerFilters` 再重启设备，或直接跑 `fix13.ps1`。

---

## 7. 踩坑清单（血泪，务必先读）

1. **`testsigning` 一关，驱动立刻 `0xC0000428`**，COL01 变 `Code 52`，
   键盘媒体功能消失（设备本身会显示 Error）。重新 `bcdedit /set testsigning on` + 重启。
2. **`sc create` 用内联字符串会写出带前导空格的 `ImagePath`**：
   `& sc.exe create X binPath= "\SystemRoot\..."` → 注册表里变 `" \SystemRoot\..."`，
   `sc start` 报错 3，PnP 报 `0xC000026C`。**用数组传参**，并显式
   `Set-ItemProperty ImagePath`，再校验 `Length`。
3. **驱动镜像被加载时无法覆盖**：`Copy-Item` 报"文件正由另一进程使用"，
   属正常；哈希一致可跳过，否则必须重启（内核驱动 `sc stop` 常报 1052）。
4. **注册表 Enum 路径大小写敏感**：实例键 `a&2cea55d0&0&0000` 是小写，
   PnP 的 `InstanceId` 是大写 `A&2CEA55D0&0&0000`，直接拼 `Test-Path` 会找不到。
   必须递归枚举 + `-ieq` 匹配，属性读写用 `-LiteralPath`。
5. **HID 过滤器的完成例程必须补 `if (Irp->PendingReturned) IoMarkIrpPending(Irp);`**，
   否则挂起的读 IRP 不标 pending，读链断裂，键盘直接不能打字。
6. **控制设备必须给 `IoCreateDevice` 的扩展长度**（`sizeof(DEVICE_EXTENSION)`），
   且 dispatcher 里对控制设备优先判断后直接完成，不能无条件解引用 `Next` ——
   否则一次 `CreateFile` 就是蓝屏 `0xC0000005`（已踩过，dump 里是 `HidTap.sys`）。
7. **不要往 HID/USB 栈塞抓包驱动**：本机三次蓝屏（`0x7E` 两次、`0x18B` 一次）。
   观察请用纯用户态 Raw Input，或少量的只读探针。
8. **PowerShell 5.1 读 UTF-8 无 BOM 的中文脚本会解析崩溃**：
   交付给用户的 `.ps1` 一律**纯 ASCII**，写完用
   `[System.Management.Automation.Language.Parser]::ParseFile()` + 统计 `>127` 字节自检。
9. **PS 5.1 数组字面量不能有尾逗号**（`MissingExpressionAfterToken`）。
10. **`Start-Process -Verb RunAs` 在本会话被拒**（UAC 弹不出来）：
    所有管理员操作都要把命令交给用户手动执行，或写明"右键以管理员身份运行"。

---

## 8. 当前待办

- [ ] 用户跑 `driver\restore-testsigning.ps1` → 重启 → 跑 `check-state.ps1` 复核
- [ ] 确认重启后 🌐+F1/F11 与裸按 F1 行为符合预期
- [ ] 可选：把 `mode.txt` 做成托盘开关（当前只能手改文件 + 重启代理）
- [ ] 可选：支持更多键（方向键、回车、P/B/S 的 Fn 映射，参考 `hid-apple.c`）
- [ ] 可选：清理 `C:\Windows\System32\drivers` 下历史实验 `.sys`（`finish13.ps1`）

## 9. 合规 / 安全提醒

- 驱动为自签名，**只在 testsigning 环境有效**；发布给他人前应说明风险。
- 客户端机器必须关闭 Secure Boot 与 HVCI，会降低系统防护等级 —— 这是本项目最大的代价。
- 若未来要恢复 Secure Boot / 反作弊游戏，务必先 `fix13.ps1` 回滚驱动。

---

## 10. 参考

- WinAppleKey: https://github.com/samartzidis/WinAppleKey
- Linux `hid-apple.c`: https://github.com/torvalds/linux/blob/master/drivers/hid/hid-apple.c
- 微软自定义内核签名者（**需要全新安装 + 改 PK，不适用本机**）：
  https://learn.microsoft.com/zh-cn/windows/security/application-security/application-control/app-control-for-business/design/custom-kernel-signers
