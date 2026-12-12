using System.Runtime.InteropServices;
using Avalonia.Controls;

namespace Mochinotch.Win;

static class WindowChrome
{
    const int ExStyle = -20;
    const nint Layered = 0x00080000;
    const nint Transparent = 0x00000020;
    const nint Tool = 0x00000080;
    const nint NoActivate = 0x08000000;
    const nint NoRedirectionBitmap = 0x00200000;
    const uint LwaAlpha = 0x00000002;
    const uint SwpNoSize = 0x0001;
    const uint SwpNoMove = 0x0002;
    const uint SwpNoActivate = 0x0010;
    const uint SwpFrameChanged = 0x0020;
    static readonly nint HwndTopmost = new(-1);

    public static void HideDock()
    {
        if (!OperatingSystem.IsMacOS()) return;
        try
        {
            var app = Msg(GetClass("NSApplication"), Sel("sharedApplication"));
            Msg(app, Sel("setActivationPolicy:"), (nint)1);
        }
        catch
        {
            // 독 아이콘이 남아도 알약은 뜬다.
        }
    }

    public static void Passive(Window window)
    {
        var handle = window.TryGetPlatformHandle()?.Handle ?? 0;
        if (handle == 0) return;
        if (!OperatingSystem.IsWindows()) return;
        SetExStyle(handle, Tool | NoActivate);
        Bare(window);
        ApplyFrame(handle, topmost: true);
    }

    /// <summary>Windows 11이 테두리 없는 창에도 그리는 둥근 모서리와 1px 테두리를 끈다.</summary>
    public static void Bare(Window window)
    {
        var handle = window.TryGetPlatformHandle()?.Handle ?? 0;
        if (handle == 0 || !OperatingSystem.IsWindows()) return;
        var square = 1;
        DwmSetWindowAttribute(handle, 33, ref square, sizeof(int));
        var none = unchecked((int)0xFFFFFFFE);
        DwmSetWindowAttribute(handle, 34, ref none, sizeof(int));
    }

    public static void ClickThrough(Window window)
    {
        var handle = window.TryGetPlatformHandle()?.Handle ?? 0;
        if (handle == 0) return;
        if (OperatingSystem.IsWindows())
        {
            var current = GetWindowLongPtr(handle, ExStyle);
            // DirectComposition 창(WS_EX_NOREDIRECTIONBITMAP)에 WS_EX_LAYERED를 임의로 얹으면
            // 일부 Windows 11/GPU 환경에서 창 전체가 그려지지 않는다.
            // 레거시 창에만 WS_EX_LAYERED를 켜고 불투명도 255를 명시한다.
            var hasNoRedirection = (current & NoRedirectionBitmap) != 0;
            var extra = Transparent | Tool | NoActivate;
            if (!hasNoRedirection) extra |= Layered;
            SetWindowLongPtr(handle, ExStyle, current | extra);
            if (!hasNoRedirection)
                SetLayeredWindowAttributes(handle, 0, 255, LwaAlpha);
            Bare(window);
            ApplyFrame(handle, topmost: true);
        }
        else if (OperatingSystem.IsMacOS())
        {
            IgnoreMouse(handle, true);
        }
    }

    /// <summary>숨겼다가 다시 띄운 창을 포커스 없이 최상단 Z-order로 끌어올린다.</summary>
    public static void RaiseTopmost(Window window)
    {
        var handle = window.TryGetPlatformHandle()?.Handle ?? 0;
        if (handle == 0 || !OperatingSystem.IsWindows()) return;
        SetWindowPos(handle, HwndTopmost, 0, 0, 0, 0, SwpNoMove | SwpNoSize | SwpNoActivate);
    }

    /// <summary>서로 다른 DPI 모니터 간 이동 시에도 정확한 물리 픽셀 영역과 최상단 Z-order를 맞춘다.</summary>
    public static void PlaceTopmost(Window window, Avalonia.PixelRect bounds)
    {
        var handle = window.TryGetPlatformHandle()?.Handle ?? 0;
        if (handle == 0 || !OperatingSystem.IsWindows()) return;
        SetWindowPos(handle, HwndTopmost, bounds.X, bounds.Y, bounds.Width, bounds.Height, SwpNoActivate | SwpFrameChanged);
    }

    static void SetExStyle(nint hwnd, nint extra)
    {
        var current = GetWindowLongPtr(hwnd, ExStyle);
        SetWindowLongPtr(hwnd, ExStyle, current | extra);
    }

    static void ApplyFrame(nint hwnd, bool topmost)
    {
        var flags = SwpNoMove | SwpNoSize | SwpNoActivate | SwpFrameChanged;
        if (topmost)
            SetWindowPos(hwnd, HwndTopmost, 0, 0, 0, 0, flags);
        else
            SetWindowPos(hwnd, 0, 0, 0, 0, 0, flags | 0x0004);
    }

    static void IgnoreMouse(nint handle, bool ignore)
    {
        try
        {
            var viewClass = GetClass("NSView");
            var window = Msg(handle, Sel("isKindOfClass:"), viewClass) != 0
                ? Msg(handle, Sel("window"))
                : handle;
            if (window == 0) return;
            Msg(window, Sel("setIgnoresMouseEvents:"), ignore ? (nint)1 : 0);
        }
        catch
        {
            // 클릭이 한동안 막히면 연출이 끝날 때 창을 숨긴다.
        }
    }

    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(nint hwnd, int attribute, ref int value, int size);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    static extern nint GetWindowLongPtr(nint hwnd, int index);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
    static extern nint SetWindowLongPtr(nint hwnd, int index, nint value);

    [DllImport("user32.dll")]
    static extern bool SetLayeredWindowAttributes(nint hwnd, uint crKey, byte bAlpha, uint dwFlags);

    [DllImport("user32.dll")]
    static extern bool SetWindowPos(nint hwnd, nint hWndInsertAfter, int x, int y, int cx, int cy, uint flags);

    [DllImport("/usr/lib/libobjc.A.dylib", EntryPoint = "objc_getClass")]
    static extern nint GetClass(string name);

    [DllImport("/usr/lib/libobjc.A.dylib", EntryPoint = "sel_registerName")]
    static extern nint Sel(string name);

    [DllImport("/usr/lib/libobjc.A.dylib", EntryPoint = "objc_msgSend")]
    static extern nint Msg(nint receiver, nint selector);

    [DllImport("/usr/lib/libobjc.A.dylib", EntryPoint = "objc_msgSend")]
    static extern nint Msg(nint receiver, nint selector, nint arg);
}
