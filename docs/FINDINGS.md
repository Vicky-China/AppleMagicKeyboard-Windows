# 技术发现与实验记录

本文记录得出「`report[9] & 0x02` = 地球键」这条结论的过程，以及失败路线的原因，
避免后来者重复踩坑。

---

## 1. 报文样本（COL01，Report ID = 1，共 10 字节）

| 操作 | 报文 |
|---|---|
| 裸按 F1 | `01 00 00 3A 00 00 00 00 00 00` |
| 裸按 F11 | `01 00 00 44 00 00 00 00 00 00` |
| 🌐 单按 | `01 00 00 00 00 00 00 00 00 02` |
| 🌐 + F1 | `01 00 00 3A 00 00 00 00 00 02` |
| 🌐 + F11 | `01 00 00 44 00 00 00 00 00 02` |
| 单按 a | `01 00 00 04 00 00 00 00 00 00` |
| 单按 Enter | `01 00 00 28 00 00 00 00 00 00` |

结论：

- `report[0]` = Report ID (1)
- `report[1]` = 修饰键（标准 HID boot 修饰位）
- `report[2]` = 保留
- `report[3..8]` = 6 键 rollover
- `report[9]` = **特殊键字节**：`bit0 = Eject`、`bit1 = Fn/地球`

> 2024 款是 10 字节（比 A1644 多一个 Report ID）；WinAppleKey 里的 `buf[8]`
> 对应这里的 `report[9]`。

## 2. 如何确认（probe12 + DumpLog11）

- `probe12.c` 是 media.c 的只读改写版：挂 `IRP_MJ_READ` 完成例程，
  把 `info | data[3]<<8 | data[1]<<16 | data[9]<<24` 编码进事件 `Usage`，
  由 `DumpLog11.exe` 解码出 `key / mods / b9`。
- 采集结果（2026-12-09 21:25）：

```
21:25:36.837 read len=10 key=0x00 mods=0x00 b9=0x02   ← 🌐
21:25:38.549 read len=10 key=0x44 mods=0x00 b9=0x02   ← 🌐+F11
21:25:39.877 read len=10 key=0x44 mods=0x00 b9=0x00   ← F11
```

- 关键教训：**只复制前 8 字节的探针永远看不到 Fn**。
  另外多源（MDL / UserBuffer / SystemBuffer）读数必须**错开存放**，
  否则互相覆盖，等于没测。

## 3. 失败/放弃的路线（及原因）

| 路线 | 结果 |
|---|---|
| Boot Camp `KeyMagic` 驱动 | 只支持旧型号；改 inf 强行装后 MI_00 描述符校验失败，F 键媒体发不出去 |
| 自研 HID 嗅探过滤器（AppleSniff） | 蓝屏 `0x7E`（HID 栈里的 buffer 解引用） |
| USBPcap / Wireshark | 蓝屏 `0x18B SECURE_KERNEL_ERROR`，本机不兼容 |
| 内核自建 `IOCTL_HID_READ_REPORT` 读 COL02 | 蓝屏 `0x7E`（probe14） |
| 用户态读 COL02 消费者集合 | `ReadFile` 恒 1784，`HidD_GetInputReport` 恒 87 |
| COL03 厂商集合上抓 HID 写 | 只有枚举查询，零 `SET_FEATURE`/`WRITE_REPORT` |
| Magic Utilities 逆向 | App↔驱动协议用 BCrypt 加密，静态抄不出命令 |
| 微软自定义内核签名者 | 需全新安装 + OOBE 启用 + 自建 PK，本机不适用 |

## 4. Magic Utilities 观察（已卸载，仅供参考）

- 版本 3.1.6.4；`MagicKeyboard.sys`（5.6 MB KMDF，WHQL 签名）挂在 `MI_01` 的 `LowerFilters`。
- 生效时键盘进入"图标优先"固件模式：裸按 F 键在 COL02 发消费者报文
  （亮度 `03 70 00`、音量 `03 EA 00`、静音 `03 E2 00`）；
  按 `fn+esc` 切换后变成「裸按 = 标准 F 键，🌐+F = 媒体」。
- 退出 MU 后仍有效；**拔插键盘后失效**；重开 MU 立刻恢复
  → 模式是每次连接时由驱动下发的，不是固件永久状态。
- 它不通过 COL03 的 HID 接口写数据（枚举抓包可证），
  走的是应用 ↔ 驱动的私有加密通道。

## 5. Linux `hid-apple.c` 的参考价值

- 已支持 `USB_DEVICE_ID_APPLE_MAGIC_KEYBOARD_2024`（PID 0x0320）。
- `fnmode` 参数：0 关闭、1/2/3 等模式；2021/2024 使用
  `magic_keyboard_2021_and_2024_fn_keys[]`（F1–F12 → 亮度/媒体，方向键 → Home/End 等）。
- 实现方式与 WinAppleKey 相同：读特殊字节维持 Fn 状态，再翻译按键；
  可作为扩展映射（方向键、P/B/S）的参考。

## 6. 当前限制

- 需要 `testsigning on` + Secure Boot off + HVCI off。
- 只处理键盘集合（COL01），不碰消费者集合 —— 这是刻意的：
  早期尝试挂 COL02 导致了「🌐+F11 变成放大」等异常行为。
- 事件队列 64 条，代理必须持续读取；代理退出后按键会被吞但无动作（重启代理即恢复）。
