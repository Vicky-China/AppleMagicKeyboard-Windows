using System;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

class DumpLog11
{
    const uint GENERIC_READ = 0x80000000, GENERIC_WRITE = 0x40000000;
    const uint FILE_SHARE_READ = 1, FILE_SHARE_WRITE = 2, OPEN_EXISTING = 3;
    const uint IOCTL_GET_EVENTS = 0x222080;   // CTL_CODE(FILE_DEVICE_UNKNOWN, 0x820, METHOD_BUFFERED, FILE_ANY_ACCESS)
    const int CAP = 64, ENTRY = 16;

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle h, uint code, IntPtr inBuf, int inLen, byte[] outBuf, int outLen, out int ret, IntPtr ov);

    static void Main(string[] args)
    {
        string dev = @"\\.\AppleKbdProbe11";
        int max = 200;
        foreach (var a in args)
        {
            if (a.StartsWith(@"\\.\") || a.StartsWith(@"\?\") || a.StartsWith(@"\\?\")) dev = a;
            else { int v; if (int.TryParse(a, out v)) max = v; }
        }
        SafeFileHandle h = CreateFileW(dev, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, IntPtr.Zero, OPEN_EXISTING, 0, IntPtr.Zero);
        if (h.IsInvalid) { Console.WriteLine("open FAIL err=" + Marshal.GetLastWin32Error()); return; }

        byte[] buf = new byte[8 + CAP * ENTRY];
        int ret;
        if (!DeviceIoControl(h, IOCTL_GET_EVENTS, IntPtr.Zero, 0, buf, buf.Length, out ret, IntPtr.Zero))
        {
            Console.WriteLine("ioctl FAIL err=" + Marshal.GetLastWin32Error());
            return;
        }
        int total = BitConverter.ToInt32(buf, 0);
        int count = BitConverter.ToInt32(buf, 4);
        Console.WriteLine("total=" + total + " count=" + count);

        int n = Math.Min(count, Math.Min(CAP, max));
        for (int k = 0; k < n; k++)
        {
            int off = 8 + k * ENTRY;
            long time = BitConverter.ToInt64(buf, off);
            uint usage = BitConverter.ToUInt32(buf, off + 8);
            uint flags = BitConverter.ToUInt32(buf, off + 12);
            DateTime t;
            try { t = DateTime.FromFileTime(time); } catch { t = DateTime.MinValue; }
            Console.WriteLine(string.Format("{0}  flags=0x{1:X3}  info={2,3}  key=0x{3:X2}  mods=0x{4:X2}  b9=0x{5:X2}",
                t.ToString("HH:mm:ss.fff"), flags, usage & 0xFF, (usage >> 8) & 0xFF, (usage >> 16) & 0xFF, (usage >> 24) & 0xFF));
        }
        h.Close();
    }
}
