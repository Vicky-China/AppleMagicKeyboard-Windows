using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Management;
using System.Runtime.InteropServices;
using System.Threading;

// Apple Magic Keyboard media agent.
// The filter driver strips F1..F12 out of the HID report (Apple keyboard only) and
// queues one event per key press. This agent turns them into media/brightness actions.

static class AppleKeyMediaAgent
{
    const string DevicePath = @"\\.\AppleKeyMediaCtl6";
    const uint IOCTL_GET_EVENTS = 0x222080;   // CTL_CODE(FILE_DEVICE_UNKNOWN, 0x820, METHOD_BUFFERED, FILE_ANY_ACCESS)
    const uint IOCTL_SET_CONSUMER = 0x222090; // CTL_CODE(FILE_DEVICE_UNKNOWN, 0x824, METHOD_BUFFERED, FILE_ANY_ACCESS)
    const uint IOCTL_SET_RAW = 0x2220A0;      // CTL_CODE(FILE_DEVICE_UNKNOWN, 0x828, METHOD_BUFFERED, FILE_ANY_ACCESS)
    const uint IOCTL_SET_MODE = 0x2220B0;     // CTL_CODE(FILE_DEVICE_UNKNOWN, 0x82C, METHOD_BUFFERED, FILE_ANY_ACCESS)
    const int EventFlagConsumer = 0x100;
    const int EventCapacity = 64;
    const int EventSize = 16;                 // LONGLONG Time + ULONG Usage + ULONG Flags
    const int BufferSize = 8 + EventCapacity * EventSize;

    const int VK_LWIN = 0x5B;
    const int VK_TAB = 0x09;
    const int VK_H = 0x48;
    const int VK_A = 0x41;
    const int VK_MEDIA_NEXT_TRACK = 0xB0;
    const int VK_MEDIA_PREV_TRACK = 0xB1;
    const int VK_MEDIA_PLAY_PAUSE = 0xB3;
    const int VK_VOLUME_MUTE = 0xAD;
    const int VK_VOLUME_DOWN = 0xAE;
    const int VK_VOLUME_UP = 0xAF;
    const uint KEYEVENTF_KEYUP = 2;

    [DllImport("user32.dll")]
    static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(IntPtr h, uint code, IntPtr inBuf, uint inLen, byte[] outBuf, uint outLen, out uint ret, IntPtr ov);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(IntPtr h, uint code, byte[] inBuf, uint inLen, byte[] outBuf, uint outLen, out uint ret, IntPtr ov);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr h);

    static bool s_debug;
    static bool s_raw;
    static bool s_lockDown;
    static string s_logPath;

    static void Log(string msg)
    {
        // Always record lifecycle events; per-key chatter stays behind s_debug.
        try { File.AppendAllText(s_logPath, DateTime.Now.ToString("HH:mm:ss.fff") + " " + msg + "\r\n"); }
        catch { }
    }

    static void Tap(byte vk)
    {
        keybd_event(vk, 0, 0, UIntPtr.Zero);
        keybd_event(vk, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
    }

    static void Chord(byte mod, byte vk)
    {
        keybd_event(mod, 0, 0, UIntPtr.Zero);
        Thread.Sleep(15);
        Tap(vk);
        Thread.Sleep(15);
        keybd_event(mod, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
    }

    static int GetBrightness()
    {
        try
        {
            using (var s = new ManagementObjectSearcher("root\\WMI", "SELECT CurrentBrightness FROM WmiMonitorBrightness"))
            using (var col = s.Get())
                foreach (ManagementObject o in col)
                    return Convert.ToInt32(o["CurrentBrightness"]);
        }
        catch (Exception ex) { Log("brightness read: " + ex.Message); }
        return -1;
    }

    static void SetBrightness(int value)
    {
        if (value < 0) value = 0;
        if (value > 100) value = 100;
        try
        {
            using (var s = new ManagementObjectSearcher("root\\WMI", "SELECT * FROM WmiMonitorBrightnessMethods"))
            using (var col = s.Get())
                foreach (ManagementObject o in col)
                    o.InvokeMethod("WmiSetBrightness", new object[] { 1, (byte)value });
            Log("brightness -> " + value);
        }
        catch (Exception ex) { Log("brightness set: " + ex.Message); }
    }

    static void AdjustBrightness(int delta)
    {
        int cur = GetBrightness();
        if (cur < 0) { Log("brightness not supported"); return; }
        SetBrightness(cur + delta);
    }

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool LockWorkStation();

    static void LockScreen()
    {
        if (!LockWorkStation()) Log("lock failed err=" + Marshal.GetLastWin32Error());
    }

    static void Act(int usage, int flags)
    {
        if (usage == 0x1000) { LockScreen(); return; }   // Touch ID / lock key

        bool ctrl = (flags & 0x40) != 0;

        if (!ctrl)
        {
            // Bare press: full Mac-style media row.
            switch (usage)
            {
                case 0x3A: AdjustBrightness(-10); break;   // F1 brightness-
                case 0x3B: AdjustBrightness(10); break;    // F2 brightness+
                case 0x3C: Chord(0x5B, 0x09); break;       // F3 Win+Tab
                case 0x3D: Tap(0x5B); break;               // F4 Win
                case 0x3E: Chord(0x5B, 0x48); break;       // F5 Win+H
                case 0x3F: Chord(0x5B, 0x41); break;       // F6 Win+A
                case 0x40: Tap(0xB1); break;               // F7 prev
                case 0x41: Tap(0xB3); break;               // F8 play/pause
                case 0x42: Tap(0xB0); break;               // F9 next
                case 0x43: Tap(0xAD); break;               // F10 mute
                case 0x44: Tap(0xAE); break;               // F11 vol-
                case 0x45: Tap(0xAF); break;               // F12 vol+
            }
        }
        else
        {
            // Ctrl+F1..F12: full media row.
            switch (usage)
            {
                case 0x3A: AdjustBrightness(-10); break;   // Ctrl+F1
                case 0x3B: AdjustBrightness(10); break;    // Ctrl+F2
                case 0x3C: Chord(0x5B, 0x09); break;       // Ctrl+F3 Win+Tab
                case 0x3D: Tap(0x5B); break;               // Ctrl+F4 Win
                case 0x3E: Chord(0x5B, 0x48); break;       // Ctrl+F5 Win+H
                case 0x3F: Chord(0x5B, 0x41); break;       // Ctrl+F6 Win+A
                case 0x40: Tap(0xB1); break;               // Ctrl+F7 prev
                case 0x41: Tap(0xB3); break;               // Ctrl+F8 play/pause
                case 0x42: Tap(0xB0); break;               // Ctrl+F9 next
                case 0x43: Tap(0xAD); break;               // Ctrl+F10 mute
                case 0x44: Tap(0xAE); break;               // Ctrl+F11 vol-
                case 0x45: Tap(0xAF); break;               // Ctrl+F12 vol+
            }
        }

        if (s_debug) Log("usage 0x" + usage.ToString("X2") + " flags=0x" + flags.ToString("X2") + (ctrl ? " ctrl" : " bare"));
    }

    // Usages seen on the consumer collection (Fn combinations). Filled in once measured.
    static void ActConsumer(int usage)
    {
        switch (usage)
        {
            default:
                if (s_debug) Log("consumer 0x" + usage.ToString("X3"));
                break;
        }
    }

    static void SetConsumerSwallow(IntPtr h, ushort[] usages)
    {
        var inBuf = new byte[4 + usages.Length * 2];
        BitConverter.GetBytes((uint)usages.Length).CopyTo(inBuf, 0);
        for (int i = 0; i < usages.Length; i++)
            BitConverter.GetBytes(usages[i]).CopyTo(inBuf, 4 + i * 2);
        uint got;
        if (!DeviceIoControl(h, IOCTL_SET_CONSUMER, inBuf, (uint)inBuf.Length, null, 0, out got, IntPtr.Zero))
            Log("set consumer failed err=" + Marshal.GetLastWin32Error());
        else if (s_debug)
            Log("swallow list: " + usages.Length);
    }

    static void SetFnMode(IntPtr h)
    {
        int mode = 1;
        try
        {
            string cfg = @"D:\keyboard-fix\agent\mode.txt";
            if (File.Exists(cfg))
            {
                string line = File.ReadAllText(cfg).Trim();
                if (line.StartsWith("0")) mode = 0;
                else if (line.StartsWith("1")) mode = 1;
            }
        }
        catch { }
        var inBuf = BitConverter.GetBytes((uint)mode);
        uint got;
        if (!DeviceIoControl(h, IOCTL_SET_MODE, inBuf, 4, null, 0, out got, IntPtr.Zero))
            Log("set mode failed err=" + Marshal.GetLastWin32Error());
        else
            Log("fn mode = " + mode + (mode == 1 ? " (media on Fn)" : " (media on bare F)"));
    }

    static void SetRaw(IntPtr h, bool on)
    {
        var inBuf = BitConverter.GetBytes(on ? 1u : 0u);
        uint got;
        if (!DeviceIoControl(h, IOCTL_SET_RAW, inBuf, 4, null, 0, out got, IntPtr.Zero))
            Log("set raw failed err=" + Marshal.GetLastWin32Error());
        else if (s_raw)
            Log("raw logging " + (on ? "on" : "off"));
    }

    static int Main(string[] args)
    {
        s_debug = args.Length > 0 && args[0] == "--debug";
        s_raw = s_debug || (args.Length > 0 && args[0] == "--raw");
        s_logPath = Path.Combine(Path.GetTempPath(), "AppleKeyMediaAgent.log");

        bool created;
        using (var mutex = new Mutex(true, @"Global\AppleKeyMediaAgent", out created))
        {
            if (!created) return 0;

            string path = DevicePath;
            try
            {
                string cfg = @"D:\keyboard-fix\agent\device.txt";
                if (File.Exists(cfg))
                {
                    string line = File.ReadAllText(cfg).Trim();
                    if (line.StartsWith(@"\\.\")) path = line;
                }
            }
            catch { }
            // The filter device is created when the driver loads, which races with logon.
            // Retry for a minute instead of dying silently.
            IntPtr h = new IntPtr(-1);
            for (int attempt = 0; attempt < 30; attempt++)
            {
                h = CreateFileW(path, 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
                if (h != new IntPtr(-1)) break;
                if (attempt == 0) Log("open pending err=" + Marshal.GetLastWin32Error());
                Thread.Sleep(2000);
            }
            if (h == new IntPtr(-1))
            {
                Log("open failed err=" + Marshal.GetLastWin32Error());
                return 1;
            }

            Log("agent started");
            SetConsumerSwallow(h, new ushort[0]);
            SetFnMode(h);
            SetRaw(h, true);   // raw events carry the special-key byte (lock key)
            var buf = new byte[BufferSize];
            uint got;

            while (true)
            {
                try
                {
                    if (!DeviceIoControl(h, IOCTL_GET_EVENTS, IntPtr.Zero, 0, buf, (uint)buf.Length, out got, IntPtr.Zero))
                    {
                        Thread.Sleep(30);
                        continue;
                    }

                    uint total = BitConverter.ToUInt32(buf, 0);
                    uint count = BitConverter.ToUInt32(buf, 4);
                    if (count > EventCapacity) count = EventCapacity;

                    for (uint i = 0; i < count; i++)
                    {
                        int off = 8 + (int)i * EventSize;
                        int usage = BitConverter.ToInt32(buf, off + 8);
                        int flags = BitConverter.ToInt32(buf, off + 12);
                        if ((flags & 0x200) != 0)
                        {
                            if ((flags & 0x400) != 0) {
                                bool lockDown = ((((uint)flags >> 16) & 0xFF) & 0x08) != 0;
                                if (lockDown && !s_lockDown) LockScreen();
                                s_lockDown = lockDown;
                            }
                            if (s_raw) Log("read len=" + (usage & 0xFF) + " b9=0x" + (((uint)flags >> 16) & 0xFF).ToString("X2") + " mods=0x" + (((usage >> 16) & 0xFF).ToString("X2")) + " col=" + (((flags & 0x400) != 0) ? "kbd" : "cons"));
                            continue;
                        }
                        if ((flags & EventFlagConsumer) != 0)
                            ActConsumer(usage);
                        else
                            Act(usage, flags);
                    }

                    if (count == 0) Thread.Sleep(15);
                }
                catch (Exception ex)
                {
                    Log("loop: " + ex.Message);
                    Thread.Sleep(1000);
                }
            }
        }
    }
}








