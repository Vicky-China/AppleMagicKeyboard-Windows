# 妙控键盘 Windows 媒体键（最终版）

把 Apple Magic Keyboard（USB\VID_05AC&PID_0320，2024 USB-C 款）在 Windows 上做成 Mac 键位：

- **裸按 F1–F12** → 标准 F 键（不拦）
- **地球(🌐/Fn) + F1–F12** → 媒体功能
- **右上角锁定键** → 锁屏
- 华硕笔记本自带键盘、其他键盘完全不受影响（只匹配这支键盘的键盘集合）

## 文件

| 文件 | 作用 |
|---|---|
| `AppleKeyMedia17.sys` | 内核过滤驱动（已用测试证书签名） |
| `AppleKeyMediaAgent.exe` | 用户态代理：收驱动事件、执行媒体动作 |
| `install.ps1` | 安装/更新（管理员） |
| `uninstall.ps1` | 彻底卸载（管理员） |
| `src/` | 驱动与代理源码 |

## 前置要求

1. **测试签名打开**：`bcdedit /set testsigning on` 然后重启（开机右下角会出现「测试模式」水印，可用 Watermark_Remover 之类的补丁隐藏）
2. **Secure Boot 关闭**（BIOS 里关；开着的话 testsigning 设不进去）
3. **内存完整性/HVCI 关闭**（开着会拒绝测试签名的驱动）

检查当前状态：

```
bcdedit /enum {current} | findstr /i testsigning
```

## 安装

管理员 PowerShell：

```
powershell -NoProfile -ExecutionPolicy Bypass -File D:\keyboard-fix\final\install.ps1
```

它会：清掉旧的过滤项 → 建服务 `AppleKeyMedia17` → 给所有存在的地球键盘集合挂上下层过滤器 → 重启设备 → 写 `D:\keyboard-fix\agent\device.txt` 与 `mode.txt=1` → 建开机自启快捷方式并启动代理。

装完拔插键盘或重启都能自动工作（`start= demand` + 代理自启）。

## 卸载

```
powershell -NoProfile -ExecutionPolicy Bypass -File D:\keyboard-fix\final\uninstall.ps1
```

摘过滤器、删服务、删自启、删驱动镜像，键盘立刻回到原厂行为。

## 键位映射（mode=1，地球+F 行）

| 组合 | 动作 |
|---|---|
| 🌐+F1 / F2 | 亮度 −10 / +10 |
| 🌐+F3 | Win+Tab |
| 🌐+F4 | Win |
| 🌐+F5 | Win+H（语音输入） |
| 🌐+F6 | Win+A（通知中心） |
| 🌐+F7 / F8 / F9 | 上一曲 / 播放暂停 / 下一曲 |
| 🌐+F10 | 静音 |
| 🌐+F11 / F12 | 音量 − / + |
| 锁定键（右上） | 锁屏 |

改模式：`D:\keyboard-fix\agent\mode.txt` 写 `0` 表示「裸按 F 键就是媒体、地球+F 是标准键」，写 `1` 是上面这套。改完重启代理。

## 原理（一句话版）

1. 键盘发 10 字节 HID 报文：`[0]=report id 0x01, [1]=修饰键, [2]=保留, [3..8]=按键, [9]=特殊键字节`
2. 第 10 字节（`[9]`）里：`0x01`=Eject、`0x02`=地球/Fn 按住、`0x08`=锁定键按下
3. 驱动是 COL01（键盘集合）的下层过滤器，只读不改：地球按住时把 F1–F12 的报文吞掉并发事件给代理；锁定键的 `0x08` 置位也发事件
4. 代理用 `keybd_event` 发媒体键码、用 WMI 调亮度、用 `LockWorkStation()` 锁屏

## 故障排查

| 现象 | 原因 | 处理 |
|---|---|---|
| 键盘完全不能打字，设备状态 Error / **Code 52** | 挂了未签名驱动 | 跑 `install.ps1`（它先验签名，失败就停）；急用可先 `uninstall.ps1` |
| 设备 **Code 19**「配置信息不完整」 | 注册表 `LowerFilters` 指向不存在的服务 | 跑 `uninstall.ps1`，再重装 |
| 地球+F 没反应 | 代理没跑 / 模式是 0 | 看 `%TEMP%\AppleKeyMediaAgent.log`，确认 `fn mode = 1` |
| 开机后失效 | 驱动服务没起来 | `sc query AppleKeyMedia17`，应为 RUNNING |

**注意**：清理过滤项必须用 `Get-ItemProperty / Set-ItemProperty`。注册表 provider 的 `PSObject.Properties["LowerFilters"]` 永远返回空，用它写的清理脚本是空转（本项目踩过这个坑，导致旧过滤项越堆越多、最终 Code 19）。

**蓝牙连接**：脚本会同时匹配 USB 与蓝牙两种实例 ID（`VID_05AC` / `VID&0001004C`）。蓝牙下键盘只有 COL01/COL02 两个集合，没有 COL03，逻辑照常工作。

## 证书

测试证书 `CN=AppleKbdProbe9 Test Cert`，指纹 `A99A5CC0925C47F8DB91066510E7A1E50A65C415`，在 `Cert:\LocalMachine\My`。
换机器重新签名：`signtool sign /fd sha256 /sha1 <指纹> /s My /sm AppleKeyMedia17.sys`。
