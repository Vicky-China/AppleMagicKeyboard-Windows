using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

class RawOn
{
    const uint GENERIC_READ = 0x80000000, GENERIC_WRITE = 0x40000000;
    const uint FILE_SHARE_READ = 1, FILE_SHARE_WRITE = 2, OPEN_EXISTING = 3;
    const uint IOCTL_SET_RAW = 0x2220A0;   // CTL_CODE(FILE_DEVICE_UNKNOWN, 0x828, METHOD_BUFFERED, FILE_ANY_ACCESS)

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle h, uint code, byte[] inBuf, int inLen, byte[] outBuf, int outLen, out int ret, IntPtr ov);

    static void Main(string[] args)
    {
        string dev = @"\\.\AppleKbdProbe12";
        uint val = 1;
        foreach (var a in args)
        {
            if (a.StartsWith(@"\\.\") || a.StartsWith(@"\?\") || a.StartsWith(@"\\?\")) dev = a;
            else { uint v; if (uint.TryParse(a, out v)) val = v; }
        }
        SafeFileHandle h = CreateFileW(dev, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, IntPtr.Zero, OPEN_EXISTING, 0, IntPtr.Zero);
        if (h.IsInvalid) { Console.WriteLine("open FAIL err=" + Marshal.GetLastWin32Error()); return; }
        byte[] inb = BitConverter.GetBytes(val);
        int ret;
        if (!DeviceIoControl(h, IOCTL_SET_RAW, inb, inb.Length, null, 0, out ret, IntPtr.Zero))
        {
            Console.WriteLine("set raw FAIL err=" + Marshal.GetLastWin32Error());
            return;
        }
        Console.WriteLine("raw log = " + val);
        h.Close();
    }
}
