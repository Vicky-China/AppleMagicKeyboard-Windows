#include <ntddk.h>


/*
 * Apple Magic Keyboard media-key filter (HID lower filter, COL01 keyboard collection)
 *
 * The keyboard sends plain HID keyboard usages for the F row (0x3A..0x45).
 * We strip those usages out of the returned input report, so the standard F1..F12
 * never reach kbdclass, and queue an event that a user-mode agent turns into a
 * media / brightness action.
 *
 * Only the device this filter is attached to is affected (the Apple keyboard),
 * because it is installed as a LowerFilter of that one HID device instance.
 *
 *   ntddkbd.h / hidport.h are not needed: we work on the raw HID report bytes.
 */

#define POOL_TAG 'mKdA'

#define DEVICE_NAME  L"\\Device\\AppleKeyMediaCtl6"
#define SYMLINK_NAME L"\\DosDevices\\AppleKeyMediaCtl6"

#define IOCTL_APMEDIA_GET_EVENTS CTL_CODE(FILE_DEVICE_UNKNOWN, 0x820, METHOD_BUFFERED, FILE_ANY_ACCESS)

/* Input: ULONG count followed by that many 16-bit consumer usages to swallow. */
#define IOCTL_APMEDIA_SET_CONSUMER CTL_CODE(FILE_DEVICE_UNKNOWN, 0x824, METHOD_BUFFERED, FILE_ANY_ACCESS)
#define IOCTL_APMEDIA_SET_RAW CTL_CODE(FILE_DEVICE_UNKNOWN, 0x828, METHOD_BUFFERED, FILE_ANY_ACCESS)
#define IOCTL_APMEDIA_SET_MODE CTL_CODE(FILE_DEVICE_UNKNOWN, 0x82C, METHOD_BUFFERED, FILE_ANY_ACCESS)

#define EVENT_FLAG_CONSUMER 0x100   /* set when Usage came from the consumer collection */
#define MAX_CONSUMER_SWALLOW 16

#define EVENT_CAPACITY 64

#define HID_USAGE_F1  0x3A
#define HID_USAGE_F2  0x3B
#define HID_USAGE_F3  0x3C
#define HID_USAGE_F5  0x3E
#define HID_USAGE_F6  0x3F
#define HID_USAGE_F7  0x40
#define HID_USAGE_F8  0x41
#define HID_USAGE_F9  0x42
#define HID_USAGE_F10 0x43
#define HID_USAGE_F11 0x44
#define HID_USAGE_F12 0x45

/* HID keyboard modifier byte bits */
#define MOD_CTRL_LEFT  0x01
#define MOD_SHIFT_LEFT 0x02
#define MOD_ALT_LEFT   0x04
#define MOD_GUI_LEFT   0x08
#define MOD_CTRL_RIGHT 0x10
#define MOD_SHIFT_RIGHT 0x20
#define MOD_ALT_RIGHT  0x40
#define MOD_GUI_RIGHT  0x80

typedef struct _EVENT_ENTRY {
    LONGLONG Time;
    ULONG Usage;
    ULONG Flags;
} EVENT_ENTRY, *PEVENT_ENTRY;

typedef struct _EVENT_QUEUE {
    KSPIN_LOCK Lock;
    volatile LONG Head;   /* total produced */
    volatile LONG Tail;   /* total consumed   */
    EVENT_ENTRY Entries[EVENT_CAPACITY];
} EVENT_QUEUE, *PEVENT_QUEUE;

typedef struct _FILTER_DEVICE_EXTENSION {
    PDEVICE_OBJECT Self;
    PDEVICE_OBJECT NextDevice;
    ULONG LastUsage;
    ULONG LastConsumerUsage;
    BOOLEAN IsKeyboard;      /* TRUE: keyboard collection (report 01 | mods | 00 | usage...) */
} FILTER_DEVICE_EXTENSION, *PFILTER_DEVICE_EXTENSION;

typedef struct _CONTROL_DEVICE_EXTENSION {
    EVENT_QUEUE Queue;
} CONTROL_DEVICE_EXTENSION, *PCONTROL_DEVICE_EXTENSION;

static PDEVICE_OBJECT g_ControlDevice = NULL;
static WCHAR g_DevNameBuf[160];
static WCHAR g_SymNameBuf[160];
static EVENT_QUEUE *g_Queue = NULL;

/* Consumer usages the agent wants swallowed (set at runtime from user mode). */
static KSPIN_LOCK g_CfgLock;
static USHORT g_Swallow[MAX_CONSUMER_SWALLOW];
static ULONG g_SwallowCount = 0;
static volatile LONG g_RawLog = 0;   /* diagnostic: queue every report length */
static volatile LONG g_FnMode = 1;   /* 0 = bare F row is media, 1 = Fn + F row is media */

NTSTATUS FilterAddDevice(PDRIVER_OBJECT DriverObject, PDEVICE_OBJECT PhysicalDeviceObject);
NTSTATUS FilterDefault(PDEVICE_OBJECT DeviceObject, PIRP Irp);
NTSTATUS FilterCreateClose(PDEVICE_OBJECT DeviceObject, PIRP Irp);
NTSTATUS FilterDispatchDeviceControl(PDEVICE_OBJECT DeviceObject, PIRP Irp);
NTSTATUS FilterDispatchInternalDeviceControl(PDEVICE_OBJECT DeviceObject, PIRP Irp);
NTSTATUS FilterDispatchPnp(PDEVICE_OBJECT DeviceObject, PIRP Irp);
NTSTATUS FilterDispatchPower(PDEVICE_OBJECT DeviceObject, PIRP Irp);
NTSTATUS FilterReadCompletion(PDEVICE_OBJECT DeviceObject, PIRP Irp, PVOID Context);
NTSTATUS ControlDeviceControl(PDEVICE_OBJECT DeviceObject, PIRP Irp);
VOID FilterUnload(PDRIVER_OBJECT DriverObject);

static PVOID GetNext(PDEVICE_OBJECT DeviceObject)
{
    return ((PFILTER_DEVICE_EXTENSION)DeviceObject->DeviceExtension)->NextDevice;
}

static VOID QueueEvent(ULONG Usage, ULONG Flags)
{
    LONG head, slot;
    PEVENT_ENTRY e;

    if (g_Queue == NULL)
        return;

    KeAcquireSpinLockAtDpcLevel(&g_Queue->Lock);
    head = InterlockedIncrement(&g_Queue->Head) - 1;
    slot = head % EVENT_CAPACITY;
    e = &g_Queue->Entries[slot];
    KeQuerySystemTimePrecise((PLARGE_INTEGER)&e->Time);
    e->Usage = Usage;
    e->Flags = Flags;
    KeReleaseSpinLockFromDpcLevel(&g_Queue->Lock);
}

static BOOLEAN IsSwallowedConsumer(USHORT usage)
{
    ULONG i;
    BOOLEAN found = FALSE;

    KeAcquireSpinLockAtDpcLevel(&g_CfgLock);
    for (i = 0; i < g_SwallowCount; i++) {
        if (g_Swallow[i] == usage) {
            found = TRUE;
            break;
        }
    }
    KeReleaseSpinLockFromDpcLevel(&g_CfgLock);
    return found;
}

/*
 * Simple wide-string builder used for the per-service control device name.
 */
static VOID BuildName(PWCHAR buf, PCWSTR prefix, PCWSTR suffix)
{
    SIZE_T i = 0, j = 0;

    while ((buf[i] = prefix[i]) != L'\0')
        i++;
    while ((buf[i + j] = suffix[j]) != L'\0')
        j++;
}

/*
 * Keyboard collection report (10 bytes):
 *   [0]=0x01 report id, [1]=modifier byte, [2]=reserved, [3..8]=key usages,
 *   [9]=special-key byte: bit 0x01 = Eject, bit 0x02 = Fn (globe) held.
 *
 * Bare F1..F12 are turned into media actions (Mac style). Holding Fn (globe)
 * or any real modifier lets the standard function key through unchanged.
 */
#define FN_BIT 0x02

static BOOLEAN IsFnHeld(PUCHAR report, ULONG length)
{
    return (length >= 10 && (report[9] & FN_BIT) != 0);
}

static VOID ProcessKeyboardReport(PFILTER_DEVICE_EXTENSION ext, PUCHAR report, ULONG length)
{
    ULONG i;
    UCHAR mods;
    BOOLEAN fn = FALSE;
    BOOLEAN trigger;
    BOOLEAN sawKey = FALSE;

    if (length < 4)
        return;

    mods = report[1];
    fn = IsFnHeld(report, length);

    for (i = 3; i < length; i++) {
        UCHAR usage = report[i];

        if (usage == 0)
            continue;
        sawKey = TRUE;

        if (usage < HID_USAGE_F1 || usage > HID_USAGE_F12)
            continue;

        /* trigger: mode 0 = bare F row is media, mode 1 = Fn + F row is media. */
        trigger = (g_FnMode != 0) ? fn : (!fn);
        if (!trigger || mods != 0)
            continue;

        if (ext->LastUsage != usage) {
            QueueEvent(usage, 0);
            ext->LastUsage = usage;
        }
        report[i] = 0;
    }

    if (!sawKey)
        ext->LastUsage = 0;
}
/*
 * Consumer collection report: optional report id (odd length) followed by
 * 16-bit little-endian usage pairs. Every usage is queued (agent decides what
 * to do), and the ones configured through IOCTL_APMEDIA_SET_CONSUMER are
 * removed from the report so Windows does not act on them too.
 */
static VOID ProcessConsumerReport(PFILTER_DEVICE_EXTENSION ext, PUCHAR report, ULONG length)
{
    ULONG offset = (length % 2 == 1) ? 1 : 0;
    ULONG i;
    BOOLEAN sawUsage = FALSE;

    for (i = offset; i + 1 < length; i += 2) {
        USHORT usage = (USHORT)(report[i] | (report[i + 1] << 8));

        if (usage == 0)
            continue;
        sawUsage = TRUE;

        if (ext->LastConsumerUsage == usage)
            continue;
        ext->LastConsumerUsage = usage;

        QueueEvent(usage, EVENT_FLAG_CONSUMER);

        if (IsSwallowedConsumer(usage)) {
            report[i] = 0;
            report[i + 1] = 0;
        }
    }

    if (!sawUsage)
        ext->LastConsumerUsage = 0;
}

static VOID ProcessReport(PFILTER_DEVICE_EXTENSION ext, PUCHAR report, ULONG length)
{
    if (report == NULL || length < 2)
        return;

    /* Keyboard reports are 8..10 bytes; consumer reports are 2..3 (or 5..9). */
    if (length >= 8)
        ProcessKeyboardReport(ext, report, length);
    else
        ProcessConsumerReport(ext, report, length);
}

/* The HID child device advertises its collection type in its compatible ids. */
static int WideEqualNoCase(const WCHAR *a, const WCHAR *b)
{
    while (*a != L'\0' && *b != L'\0') {
        WCHAR ca = *a, cb = *b;
        if (ca >= L'A' && ca <= L'Z') ca = (WCHAR)(ca - L'A' + L'a');
        if (cb >= L'A' && cb <= L'Z') cb = (WCHAR)(cb - L'A' + L'a');
        if (ca != cb)
            return 0;
        a++;
        b++;
    }
    return (*a == L'\0' && *b == L'\0');
}

static BOOLEAN DeviceIsKeyboardCollection(PDEVICE_OBJECT PhysicalDeviceObject)
{
    WCHAR buf[1024];
    ULONG len = 0;
    NTSTATUS status;
    PWCHAR p;
    WCHAR needle[] = L"HID_DEVICE_SYSTEM_KEYBOARD";

    status = IoGetDeviceProperty(PhysicalDeviceObject, DevicePropertyCompatibleIDs,
        sizeof(buf), buf, &len);
    if (!NT_SUCCESS(status))
        return TRUE;    /* unknown -> keep the old keyboard behaviour */

    for (p = buf; *p != L'\0'; p += 1) {
        size_t n = 0;
        while (p[n] != L'\0')
            n++;
        if (WideEqualNoCase(p, needle))
            return TRUE;
        p += n;
    }
    return FALSE;
}

NTSTATUS FilterAddDevice(PDRIVER_OBJECT DriverObject, PDEVICE_OBJECT PhysicalDeviceObject)
{
    PDEVICE_OBJECT fdo = NULL;
    PFILTER_DEVICE_EXTENSION ext;
    NTSTATUS status;

    status = IoCreateDevice(DriverObject, sizeof(FILTER_DEVICE_EXTENSION), NULL,
        FILE_DEVICE_UNKNOWN, FILE_DEVICE_SECURE_OPEN, FALSE, &fdo);
    if (!NT_SUCCESS(status))
        return status;

    ext = (PFILTER_DEVICE_EXTENSION)fdo->DeviceExtension;
    ext->Self = fdo;
    ext->LastUsage = 0;
    ext->LastConsumerUsage = 0;
    ext->IsKeyboard = DeviceIsKeyboardCollection(PhysicalDeviceObject);
    ext->NextDevice = IoAttachDeviceToDeviceStack(fdo, PhysicalDeviceObject);
    if (ext->NextDevice == NULL) {
        IoDeleteDevice(fdo);
        return STATUS_UNSUCCESSFUL;
    }

    fdo->Flags |= DO_BUFFERED_IO;
    fdo->Flags &= ~DO_DEVICE_INITIALIZING;

    return STATUS_SUCCESS;
}

NTSTATUS FilterDefault(PDEVICE_OBJECT DeviceObject, PIRP Irp)
{
    PIO_STACK_LOCATION sp;

    if (DeviceObject == g_ControlDevice) {
        Irp->IoStatus.Status = STATUS_INVALID_DEVICE_REQUEST;
        Irp->IoStatus.Information = 0;
        IoCompleteRequest(Irp, IO_NO_INCREMENT);
        return STATUS_INVALID_DEVICE_REQUEST;
    }

    sp = IoGetCurrentIrpStackLocation(Irp);
    if (sp->MajorFunction == IRP_MJ_READ) {
        IoCopyCurrentIrpStackLocationToNext(Irp);
        IoSetCompletionRoutine(Irp, FilterReadCompletion, DeviceObject, TRUE, TRUE, TRUE);
        return IoCallDriver((PDEVICE_OBJECT)GetNext(DeviceObject), Irp);
    }

    IoSkipCurrentIrpStackLocation(Irp);
    return IoCallDriver((PDEVICE_OBJECT)GetNext(DeviceObject), Irp);
}

NTSTATUS FilterCreateClose(PDEVICE_OBJECT DeviceObject, PIRP Irp)
{
    if (DeviceObject == g_ControlDevice) {
        Irp->IoStatus.Status = STATUS_SUCCESS;
        Irp->IoStatus.Information = 0;
        IoCompleteRequest(Irp, IO_NO_INCREMENT);
        return STATUS_SUCCESS;
    }
    IoSkipCurrentIrpStackLocation(Irp);
    return IoCallDriver((PDEVICE_OBJECT)GetNext(DeviceObject), Irp);
}

NTSTATUS FilterDispatchDeviceControl(PDEVICE_OBJECT DeviceObject, PIRP Irp)
{
    if (DeviceObject == g_ControlDevice)
        return ControlDeviceControl(DeviceObject, Irp);

    IoSkipCurrentIrpStackLocation(Irp);
    return IoCallDriver((PDEVICE_OBJECT)GetNext(DeviceObject), Irp);
}

NTSTATUS FilterDispatchInternalDeviceControl(PDEVICE_OBJECT DeviceObject, PIRP Irp)
{
    if (DeviceObject == g_ControlDevice)
        return FilterDefault(DeviceObject, Irp);

    IoSkipCurrentIrpStackLocation(Irp);
    return IoCallDriver((PDEVICE_OBJECT)GetNext(DeviceObject), Irp);
}

NTSTATUS FilterReadCompletion(PDEVICE_OBJECT DeviceObject, PIRP Irp, PVOID Context)
{
    PFILTER_DEVICE_EXTENSION ext = (PFILTER_DEVICE_EXTENSION)Context;
    ULONG info = (ULONG)Irp->IoStatus.Information;
    PVOID data = NULL;

    if (NT_SUCCESS(Irp->IoStatus.Status) && info >= 2) {
        if (Irp->MdlAddress != NULL)
            data = MmGetSystemAddressForMdlSafe(Irp->MdlAddress, NormalPagePriority);
        if (data == NULL && Irp->UserBuffer != NULL && MmIsAddressValid(Irp->UserBuffer))
            data = Irp->UserBuffer;
        if (data == NULL && Irp->AssociatedIrp.SystemBuffer != NULL &&
            MmIsAddressValid(Irp->AssociatedIrp.SystemBuffer))
            data = Irp->AssociatedIrp.SystemBuffer;

        if (data != NULL && ext != NULL) {
            if (g_RawLog != 0) {
                ULONG b9 = (info >= 10) ? (ULONG)((PUCHAR)data)[9] : 0UL;
                QueueEvent(info | ((ULONG)((PUCHAR)data)[1] << 16) | ((ULONG)((PUCHAR)data)[3] << 24),
                            0x200 | (ext->IsKeyboard ? 0x400 : 0) | (b9 << 16));
            }
            ProcessReport(ext, (PUCHAR)data, info);
        }
    }

    UNREFERENCED_PARAMETER(DeviceObject);
    return STATUS_SUCCESS;
}

NTSTATUS FilterDispatchPnp(PDEVICE_OBJECT DeviceObject, PIRP Irp)
{
    PIO_STACK_LOCATION irpSp;

    if (DeviceObject == g_ControlDevice)
        return FilterDefault(DeviceObject, Irp);

    irpSp = IoGetCurrentIrpStackLocation(Irp);
    if (irpSp->MinorFunction == IRP_MN_REMOVE_DEVICE) {
        PFILTER_DEVICE_EXTENSION ext = (PFILTER_DEVICE_EXTENSION)DeviceObject->DeviceExtension;
        PDEVICE_OBJECT next = (PDEVICE_OBJECT)ext->NextDevice;
        NTSTATUS status;

        IoSkipCurrentIrpStackLocation(Irp);
        status = IoCallDriver(next, Irp);
        IoDetachDevice(next);
        IoDeleteDevice(DeviceObject);
        return status;
    }

    IoSkipCurrentIrpStackLocation(Irp);
    return IoCallDriver((PDEVICE_OBJECT)GetNext(DeviceObject), Irp);
}

NTSTATUS FilterDispatchPower(PDEVICE_OBJECT DeviceObject, PIRP Irp)
{
    if (DeviceObject == g_ControlDevice)
        return FilterDefault(DeviceObject, Irp);

    IoSkipCurrentIrpStackLocation(Irp);
    return IoCallDriver((PDEVICE_OBJECT)GetNext(DeviceObject), Irp);
}

NTSTATUS ControlDeviceControl(PDEVICE_OBJECT DeviceObject, PIRP Irp)
{
    PIO_STACK_LOCATION irpSp = IoGetCurrentIrpStackLocation(Irp);
    ULONG code = irpSp->Parameters.DeviceIoControl.IoControlCode;
    NTSTATUS status = STATUS_INVALID_DEVICE_REQUEST;
    ULONG info = 0;

    UNREFERENCED_PARAMETER(DeviceObject);

    if (code == IOCTL_APMEDIA_GET_EVENTS) {
        ULONG outLen = irpSp->Parameters.DeviceIoControl.OutputBufferLength;
        ULONG header = 2 * sizeof(ULONG);
        ULONG maxEvents = (outLen > header) ? (outLen - header) / sizeof(EVENT_ENTRY) : 0;
        PUCHAR out = (PUCHAR)Irp->AssociatedIrp.SystemBuffer;
        LONG head, tail, count, i;

        if (outLen < header) {
            status = STATUS_BUFFER_TOO_SMALL;
        } else {
            KeAcquireSpinLockAtDpcLevel(&g_Queue->Lock);
            head = g_Queue->Head;
            tail = g_Queue->Tail;
            count = head - tail;
            if (count < 0)
                count = 0;
            if ((ULONG)count > maxEvents)
                count = (LONG)maxEvents;

            ((PULONG)out)[0] = (ULONG)head;
            ((PULONG)out)[1] = (ULONG)count;

            for (i = 0; i < count; i++) {
                PEVENT_ENTRY src = &g_Queue->Entries[(tail + i) % EVENT_CAPACITY];
                PEVENT_ENTRY dst = &((PEVENT_ENTRY)(out + header))[i];
                *dst = *src;
            }
            g_Queue->Tail = tail + count;
            KeReleaseSpinLockFromDpcLevel(&g_Queue->Lock);

            info = header + (ULONG)count * sizeof(EVENT_ENTRY);
            status = STATUS_SUCCESS;
        }
    } else if (code == IOCTL_APMEDIA_SET_RAW) {
        ULONG inLen = irpSp->Parameters.DeviceIoControl.InputBufferLength;

        if (inLen < sizeof(ULONG)) {
            status = STATUS_BUFFER_TOO_SMALL;
        } else {
            InterlockedExchange(&g_RawLog, (LONG)(*(PULONG)Irp->AssociatedIrp.SystemBuffer));
            status = STATUS_SUCCESS;
        }
    } else if (code == IOCTL_APMEDIA_SET_MODE) {
        ULONG inLen = irpSp->Parameters.DeviceIoControl.InputBufferLength;

        if (inLen < sizeof(ULONG)) {
            status = STATUS_BUFFER_TOO_SMALL;
        } else {
            InterlockedExchange(&g_FnMode, (LONG)(*(PULONG)Irp->AssociatedIrp.SystemBuffer));
            status = STATUS_SUCCESS;
        }
    } else if (code == IOCTL_APMEDIA_SET_CONSUMER) {
        ULONG inLen = irpSp->Parameters.DeviceIoControl.InputBufferLength;
        PUCHAR in = (PUCHAR)Irp->AssociatedIrp.SystemBuffer;

        if (in == NULL || inLen < sizeof(ULONG)) {
            status = STATUS_BUFFER_TOO_SMALL;
        } else {
            ULONG count = *(PULONG)in;
            ULONG i;

            if (count > MAX_CONSUMER_SWALLOW ||
                inLen < sizeof(ULONG) + count * sizeof(USHORT)) {
                status = STATUS_INVALID_PARAMETER;
            } else {
                KeAcquireSpinLockAtDpcLevel(&g_CfgLock);
                g_SwallowCount = count;
                for (i = 0; i < count; i++) {
                    USHORT u;
                    RtlCopyMemory(&u, in + sizeof(ULONG) + i * sizeof(USHORT), sizeof(USHORT));
                    g_Swallow[i] = u;
                }
                KeReleaseSpinLockFromDpcLevel(&g_CfgLock);
                status = STATUS_SUCCESS;
            }
        }
    }

    Irp->IoStatus.Status = status;
    Irp->IoStatus.Information = info;
    IoCompleteRequest(Irp, IO_NO_INCREMENT);
    return status;
}

VOID FilterUnload(PDRIVER_OBJECT DriverObject)
{
    UNICODE_STRING symName;

    UNREFERENCED_PARAMETER(DriverObject);

    RtlInitUnicodeString(&symName, g_SymNameBuf);
    IoDeleteSymbolicLink(&symName);
    if (g_ControlDevice != NULL) {
        IoDeleteDevice(g_ControlDevice);
        g_ControlDevice = NULL;
    }
    g_Queue = NULL;
}

NTSTATUS DriverEntry(PDRIVER_OBJECT DriverObject, PUNICODE_STRING RegistryPath)
{
    NTSTATUS status;
    PDEVICE_OBJECT control = NULL;
    UNICODE_STRING devName, symName;
    ULONG i;

    UNREFERENCED_PARAMETER(RegistryPath);

    KeInitializeSpinLock(&g_CfgLock);
    g_SwallowCount = 0;

    /* Derive the control-device name from the service name, so a newer build can
       load next to an older one that is still resident. */
    {
        PCWSTR p = RegistryPath->Buffer;
        PCWSTR lastSep = p;
        WCHAR svc[64];
        SIZE_T k = 0;

        while (*p != L'\0') {
            if (*p == L'\\')
                lastSep = p + 1;
            p++;
        }
        while (lastSep[k] != L'\0' && k < 63) {
            svc[k] = lastSep[k];
            k++;
        }
        svc[k] = L'\0';

        BuildName(g_DevNameBuf, L"\\Device\\AppleKeyMediaCtl_", svc);
        BuildName(g_SymNameBuf, L"\\DosDevices\\AppleKeyMediaCtl_", svc);
    }

    for (i = 0; i <= IRP_MJ_MAXIMUM_FUNCTION; i++)
        DriverObject->MajorFunction[i] = FilterDefault;

    DriverObject->MajorFunction[IRP_MJ_CREATE] = FilterCreateClose;
    DriverObject->MajorFunction[IRP_MJ_CLOSE] = FilterCreateClose;
    DriverObject->MajorFunction[IRP_MJ_DEVICE_CONTROL] = FilterDispatchDeviceControl;
    DriverObject->MajorFunction[IRP_MJ_INTERNAL_DEVICE_CONTROL] = FilterDispatchInternalDeviceControl;
    DriverObject->MajorFunction[IRP_MJ_PNP] = FilterDispatchPnp;
    DriverObject->MajorFunction[IRP_MJ_POWER] = FilterDispatchPower;
    DriverObject->DriverExtension->AddDevice = FilterAddDevice;
    DriverObject->DriverUnload = FilterUnload;

    RtlInitUnicodeString(&devName, g_DevNameBuf);
    RtlInitUnicodeString(&symName, g_SymNameBuf);

    status = IoCreateDevice(DriverObject, sizeof(CONTROL_DEVICE_EXTENSION), &devName,
        FILE_DEVICE_UNKNOWN, 0, FALSE, &control);
    if (!NT_SUCCESS(status))
        return status;

    g_ControlDevice = control;
    g_Queue = &((PCONTROL_DEVICE_EXTENSION)control->DeviceExtension)->Queue;
    KeInitializeSpinLock(&g_Queue->Lock);
    g_Queue->Head = 0;
    g_Queue->Tail = 0;

    status = IoCreateSymbolicLink(&symName, &devName);
    if (!NT_SUCCESS(status)) {
        IoDeleteDevice(control);
        g_ControlDevice = NULL;
        g_Queue = NULL;
        return status;
    }

    return STATUS_SUCCESS;
}






