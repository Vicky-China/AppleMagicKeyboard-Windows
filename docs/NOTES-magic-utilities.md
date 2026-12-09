# Magic Utilities - 记录（2026-12-09）

## 文件
- 安装包：`C:\Users\Vicky Rog9\Downloads\MagicUtilities-Setup-3.1.6.4.exe`
- 大小 83,137,384 字节；下载时间 2026-12-09 01:05:48
- 版本 3.1.6.4（2026-10-26 构建），厂商 Magic Utilities Pty Ltd
- 打包方式 Inno Setup，PE x64，带数字签名（CERTIFICATE 目录存在，12,280 字节）
- 目前**未安装**（卸载列表里没有 Magic Utilities 条目）

## 它是什么
Windows 上的 Apple 外设工具（付费，试用版），给妙控键盘/鼠标/触控板补 macOS 行为：
电量显示、滚动手势、中键、滚动加速、**功能键（F1-F12 媒体/亮度）映射**等。
关键判断：它是**纯用户态程序**（键盘钩子 + SendInput + WMI 亮度），安装包里没有 .sys/.inf/.cat
（已用 7z 解出 Inno 载荷 `[0]` 扫描，未发现驱动文件名）。

## 用户意图
远想知道它能不能解决**地球键（Fn）**的问题。

## 我们已有的实测基线（判断依据）
- 妙控键盘（USB\VID_05AC&PID_0320，COL01 实例 HID\VID_05AC&PID_0320&MI_01&COL01\A&1D2024E0&0&0000）
  裸按 F1-F12 只发标准 HID 键盘 usage 0x3A-0x45，报文 10 字节 `01 | mods | 00 | usage | 0...`
- 地球键单独按：**零报文**；地球+F1 与裸 F1 字节完全相同（`01 00 00 3A`），
  地球+F11 与裸 F11 相同（`01 00 00 44`），修饰字节恒 0
- MI_01 父设备层（00:50-00:51 探测）同样看不到地球键，无 report id 2/5 报文
- COL03 厂商集合：inLen=65 但零报告；COL02 用户态读被拒（err=1784 ERROR_INVALID_USER_BUFFER）
- 结论：地球键在固件层就被吃掉，**用户态程序不可能拿到它**。Magic Utilities 顶多重复
  「裸按 F 键 → 媒体」这条路，地球键对它同样不可见

## 装之前要注意
1. MI_01 上目前还挂着我们的只读探测器 `AppleMagKbdFilter6`（服务同名），
   建议先跑 `D:\keyboard-fix\driver\probe-mi01-restore.ps1`（管理员）摘掉，避免干扰它枚举设备
2. 它是全局 F 键映射的典型实现 → **可能连 ASUS 笔记本键盘一起改**（我们之前用 AHK 就踩过这个坑）
3. 先记一份现有状态，方便回滚：设备过滤器、我们装的服务、自启项

## 观察清单（装完逐条记录）
- [ ] 它是否安装内核驱动（`Get-Service` / `driverquery` / System32\drivers 新增 .sys）
- [ ] 裸按 F11：系统音量是否变（判断它是否走用户态映射）
- [ ] 地球+F11：是否与裸按 F11 表现不同（若不同 → 它用了我们没测到的通道，值得深挖）
- [ ] 单独按地球：有没有任何 UI 反馈/指示灯
- [ ] ASUS 笔记本键盘的 F 键是否被一起改
- [ ] 卸载是否干净（Inno 卸载器 + 服务/驱动残留）

## 卸载
设置 → 应用 → Magic Utilities 卸载；或 `C:\Program Files\Magic Utilities\unins000.exe`（装后确认路径）

## 我们的资产（如要回到驱动方案）
- `D:\keyboard-fix\driver\media11.c` + `build-media11.ps1` + `deploy-media11.ps1`（裸按 F1/F2/F10/F11/F12 → 媒体）
- `D:\keyboard-fix\agent\AppleKeyMediaAgent.exe` + `media-agent.cs`
- 回滚：摘 COL01 `LowerFilters`、`sc stop/delete AppleKeyMedia11`
- 测试证书 `CN=AppleMagKbdFilter Test Cert`（指纹 D5DC973005595942839846C0877B24971842260B）
## 实测更新（2026-12-09 01:15-01:19）

- Magic Utilities 装了内核过滤驱动：`C:\Program Files\MagicUtilities\DriverKeyboard\MagicKeyboard.sys`（5,666,712 字节，
  WHQL 签名，驱动版本 11/05/2024 3.1.5.3），inf 是 `MagicKeyboard.inf`（安装成 `C:\Windows\INF\oem134.inf`），
  服务 `MagicKeyboard`（kernel, DEMAND_START）RUNNING，挂在
  `USB\VID_05AC&PID_0320&MI_01\9&4A431FD&1&0001` 的 `LowerFilters` 上；
  同时把 `MI_00`（原 Code 10 的 Boot Keyboard）接管成 "Magic Keyboard 2024 - USB Auxiliary Device"（状态 Stopped）
- 用户态：`MagicKeyboardUtilities.exe`（16.5 MB）+ 服务 `MagicUtilitiesService`
  （`MagicUtilities_Service.exe --run`，自启），日志 `C:\ProgramData\MagicUtilities\MagicUtilitiesService.log`
- 设置存 `HKCU\Software\MagicUtilities\MagicKeyboard`（App / Devices），相关值：`mkFn=0x9`、`dsMkFnNumpadEnter=1`、
  `dsMknFnKeyMapping=0`、`dsFnEmojis=0`、`mkJpLeftFn/mkJpRightFn=6`
- **关键机制**：装上后键盘 F 行进入「图标优先（媒体）」固件模式，裸按 F11 → COL02 上出现消费者报文
  `03 EA 00`（report id 3、usage 0xEA 音量减）并触发 `vk=0xAE(VolDown)`；地球+F11 反而发标准键盘报文
  `vk=0x7A(F11)`。也就是说：**真正区分地球键的是键盘固件模式**，不是驱动过滤报文
- 官方文案（zh-CN.po 原文）：`Toggles fn-Lock (same as fn + esc)` = 「切换fn锁定键（功能等同于fn + esc组合键）」；
  两种模式：`Lock fn key = Icon function. For real F-key, press fn + F-key.`（锁定=图标功能，真 F 键按 fn+F 键）
  与 `Use F-key. For icon function, press fn + F-key.`（用 F 键，图标功能按 fn+F 键）
- 用户反馈：默认装好后是「裸按=媒体、地球+F=标准」，与他要的相反；按锁定键能翻转（他试过，会顺带触发 Windows 设置）

### 对我们自己实现的含义
- 消费者报文是标准 usage（0xE9/0xEA/0xE2 音量，0x6F/0x70 亮度等），格式 `03 <usageLo> <usageHi>`（3 字节）
- 只要键盘处在「图标优先」模式，我们的 COL02 过滤器就能直接读到这些报文并映射，
  地球+F 则天然是标准 F 键——不需要 `Fn` 可见性
- 缺的一环只是「切换固件模式」的厂商命令（Magic Utilities 驱动做的），或者用户手动按 fn+esc

## 脱钩实验结论（2026-12-09 01:27-01:30）

- 把 `MagicKeyboard` 与 `MagicUtilitiesService` 都设 DISABLED 后重启（01:27:41 启动）：
  妙控键盘媒体键全部失效（裸按 F键=标准键、地球+F键无动作）
- 无驱动状态下按 `fn+esc` 切模式再按地球+F11：**仍然没有媒体动作** → fn-lock 不足以让键盘发消费者报文
- 结论：**每次开机都需要 Magic Utilities 的驱动做一次「苹果协议握手」**（大概率是把 MI_00 那个
  HID 描述符校验失败的接口救活，键盘随后才会在 COL02 上发消费者报文）。此行为无法靠固件状态跨重启保留
- 恢复方式：`sc.exe config MagicKeyboard start= demand` + `sc.exe config MagicUtilitiesService start= auto`，重启
- 若要走「自己实现」路线，需要复刻握手：用 USBPcap 抓开机时驱动与键盘的 USB 通信（含厂商 feature/output 报文），
  再在自研驱动里重放。工程量大，且自签驱动仍需 testsigning + 关 HVCI（它的是 WHQL 签名，不需要）

## 目前可用的两条最终方案
1. **保留 Magic Utilities**（试用/购买）：功能完整，含地球键、电池、手势；WHQL 驱动，不用动 Secure Boot / HVCI
2. **自研过滤驱动方案**（已有 media11 可部署）：裸按 F1/F2/F10/F11/F12 媒体，但要开 testsigning + 关 HVCI，且无法区分地球键

## 逆向计划（用户 2026-12-09 01:31 选 B）
1. 恢复服务并重启，确认基线可用
2. 在 MI_01 上挂自研「嗅探过滤器」（记录 IOCTL_HID_SET_REPORT / SET_FEATURE / WRITE_REPORT / GET_REPORT
   及其数据），重启 MagicKeyboard 驱动或重启键盘设备，触发它的握手动作
3. 若嗅探不到（说明它走自己的 USB 通道，绕过 HID 栈），改用 USBPcap 抓 USB 控制传输
4. 找到「进入苹果协议」的厂商报文后，先试用户态 `HidD_SetFeature` / `HidD_SetOutputReport` 复现；
   成功则写个开机自启的小服务发送该报文，不再需要 Magic Utilities 的驱动
5. 失败则回到自研内核驱动重放（注意：自签驱动需 testsigning + 关 HVCI）

## 2026-12-09 01:38 BSOD 事故（0x7E）
- 运行 `sniff-deploy.ps1`（挂 AppleSniff 为 MI_01/COL02 的 UpperFilters）期间蓝屏：
  SYSTEM_THREAD_EXCEPTION_NOT_HANDLED 0x7E, c0000005, 参数 0xfffff80372ba2cad
- 崩溃后状态：MI_01/COL02 的 UpperFilters 为空；AppleSniff 服务键不存在；`AppleSniff.sys` 遗留在
  C:\Windows\System32\drivers（16288 字节，01:37:42）；`sniff-deploy-log.txt` 变成 147 个 0 字节
- MagicKeyboard 仍 RUNNING，MI_01 LowerFilters=MagicKeyboard，所有 05AC 设备 OK —— 基线未坏
- 结论：不要在 HID 栈里塞自制过滤器做嗅探（尤其带 buffer 解引用的）；崩溃点无法定位到具体函数
  （MEMORY.DMP/Minidump 读取需要管理员 ACL，kd.exe 在
  C:\Program Files (x86)\Windows Kits\10\Debuggers\x64\kd.exe）
- 后续若继续逆向：改用 USBPcap（Wireshark）抓 USB 控制传输，或先做 MagicKeyboard.sys 静态分析
  （已确认其为自研驱动：含 MAGIC_DEVICE_CONTEXT / THidCtrlWorkItemContext 符号，5.6MB）
