using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Mochinotch.Win;

public static class ForegroundAgent
{
    public const string WinProcessPrefix = "win:";

    /// <summary>CLI 훅을 실행한 부모 터미널·IDE 프로세스 이름.</summary>
    static readonly HashSet<string> TerminalHosts = new(StringComparer.OrdinalIgnoreCase)
    {
        "WindowsTerminal",
        "Code",
        "Code - Insiders",
        "Cursor",
        "Windsurf",
        "wezterm-gui",
        "alacritty",
        "ghostty",
        "mintty",
        "Tabby",
        "Hyper",
        "ConEmu64",
        "ConEmu",
        "kitty",
        "pwsh",
        "powershell",
        "cmd",
        "idea64",
        "rider64",
        "webstorm64",
        "pycharm64",
    };

    public static string? ParseTargetProcess(string? bundleId)
    {
        if (string.IsNullOrWhiteSpace(bundleId)) return null;
        var trimmed = bundleId.Trim();
        if (trimmed.StartsWith(WinProcessPrefix, StringComparison.OrdinalIgnoreCase))
        {
            var name = trimmed[WinProcessPrefix.Length..].Trim();
            return name.Length > 0 ? name : null;
        }
        return null;
    }

    public static string? CurrentProcessName()
    {
        if (!OperatingSystem.IsWindows()) return null;
        var hwnd = GetForegroundWindow();
        if (hwnd == 0) return null;
        _ = GetWindowThreadProcessId(hwnd, out var pid);
        if (pid == 0) return null;
        try
        {
            using var proc = Process.GetProcessById((int)pid);
            return proc.ProcessName;
        }
        catch
        {
            return null;
        }
    }

    public static AgentTool? ToolOfProcess(string? name) => (name ?? "").ToLowerInvariant() switch
    {
        "cursor" => AgentTool.Cursor,
        "claude" => AgentTool.Claude,
        "codex" => AgentTool.Codex,
        "kiro" => AgentTool.Kiro,
        "antigravity" => AgentTool.Antigravity,
        _ => null,
    };

    public static AgentTool? Current() => ToolOfProcess(CurrentProcessName());

    /// <summary>지금 포커스된 창이 이 알림을 보낸 앱 또는 CLI 터미널인지 판단한다.</summary>
    public static bool Matches(AgentNote note, AgentTool? foregroundTool, string? foregroundProcess)
    {
        if (note.IsUpdate) return false;
        if (!string.IsNullOrEmpty(note.TargetProcess)
            && !string.IsNullOrEmpty(foregroundProcess)
            && string.Equals(note.TargetProcess, foregroundProcess, StringComparison.OrdinalIgnoreCase))
            return true;
        return foregroundTool == note.Tool;
    }

    public static void Focus(AgentNote note)
    {
        if (!OperatingSystem.IsWindows()) return;
        if (!string.IsNullOrEmpty(note.TargetProcess) && FocusByNames([note.TargetProcess]))
            return;
        Focus(note.Tool);
    }

    public static void Focus(AgentTool tool)
    {
        if (!OperatingSystem.IsWindows()) return;
        var names = tool switch
        {
            AgentTool.Cursor => new[] { "Cursor" },
            AgentTool.Claude => new[] { "Claude" },
            AgentTool.Codex => new[] { "Codex" },
            AgentTool.Kiro => new[] { "Kiro" },
            AgentTool.Antigravity => new[] { "Antigravity" },
            _ => Array.Empty<string>(),
        };
        _ = FocusByNames(names);
    }

    /// <summary>CLI 훅을 실행한 프로세스의 조상 중 GUI 창이 있는 터미널·IDE 프로세스를 찾는다.</summary>
    public static string? DetectParentTerminal()
    {
        if (!OperatingSystem.IsWindows()) return null;
        try
        {
            var parents = ReadParentMap();
            var current = (uint)Environment.ProcessId;
            string? fallbackShell = null;
            for (var depth = 0; depth < 16; depth++)
            {
                if (!parents.TryGetValue(current, out var info) || info.ParentPid == 0 || info.ParentPid == current)
                    break;
                current = info.ParentPid;
                if (!parents.TryGetValue(current, out var parent)) break;
                var name = Path.GetFileNameWithoutExtension(parent.Name);
                if (string.IsNullOrEmpty(name)) continue;
                if (TerminalHosts.Contains(name))
                {
                    if (HasMainWindow((int)current))
                        return name;
                    fallbackShell ??= name;
                }
            }
            return fallbackShell;
        }
        catch
        {
            return null;
        }
    }

    static bool HasMainWindow(int pid)
    {
        try
        {
            using var proc = Process.GetProcessById(pid);
            return proc.MainWindowHandle != 0;
        }
        catch
        {
            return false;
        }
    }

    static Dictionary<uint, (uint ParentPid, string Name)> ReadParentMap()
    {
        var map = new Dictionary<uint, (uint, string)>();
        var snapshot = CreateToolhelp32Snapshot(0x00000002, 0);
        if (snapshot == 0 || snapshot == new nint(-1)) return map;
        try
        {
            var entry = new ProcessEntry32 { dwSize = (uint)Marshal.SizeOf<ProcessEntry32>() };
            if (!Process32First(snapshot, ref entry)) return map;
            do
            {
                map[entry.th32ProcessID] = (entry.th32ParentProcessID, entry.szExeFile ?? "");
            } while (Process32Next(snapshot, ref entry));
        }
        finally
        {
            CloseHandle(snapshot);
        }
        return map;
    }

    static bool FocusByNames(IReadOnlyList<string> names)
    {
        foreach (var name in names)
        {
            var procs = Process.GetProcessesByName(name);
            try
            {
                var proc = procs.FirstOrDefault(item => item.MainWindowHandle != 0);
                if (proc == null) continue;
                var hwnd = proc.MainWindowHandle;
                // 최소화돼 있을 때만 복원한다. 최대화된 창에 SW_RESTORE를 부르면 최대화가 풀린다.
                if (IsIconic(hwnd)) ShowWindow(hwnd, 9);
                var foreground = GetForegroundWindow();
                var foregroundThread = foreground != 0 ? GetWindowThreadProcessId(foreground, out _) : 0;
                var targetThread = GetWindowThreadProcessId(hwnd, out _);
                var current = GetCurrentThreadId();
                var attachedForeground = foregroundThread != 0 && foregroundThread != current && AttachThreadInput(current, foregroundThread, true);
                var attachedTarget = targetThread != 0 && targetThread != current && targetThread != foregroundThread && AttachThreadInput(current, targetThread, true);
                SetForegroundWindow(hwnd);
                if (attachedTarget) AttachThreadInput(current, targetThread, false);
                if (attachedForeground) AttachThreadInput(current, foregroundThread, false);
                return true;
            }
            finally
            {
                foreach (var item in procs) item.Dispose();
            }
        }
        return false;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct ProcessEntry32
    {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public nuint th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szExeFile;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern nint CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool Process32First(nint hSnapshot, ref ProcessEntry32 lppe);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool Process32Next(nint hSnapshot, ref ProcessEntry32 lppe);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(nint hObject);

    [DllImport("user32.dll")]
    static extern nint GetForegroundWindow();

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(nint hwnd, out uint processId);

    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(nint hwnd);

    [DllImport("user32.dll")]
    static extern bool ShowWindow(nint hwnd, int command);

    [DllImport("user32.dll")]
    static extern bool IsIconic(nint hwnd);

    [DllImport("user32.dll")]
    static extern bool AttachThreadInput(uint from, uint to, bool attach);

    [DllImport("kernel32.dll")]
    static extern uint GetCurrentThreadId();
}

public static class LoginStart
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string RunName = "Mochinotch";

    public static bool Supported => OperatingSystem.IsWindows();

    public static bool Enabled
    {
        get
        {
            if (!Supported) return false;
            try
            {
                using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(RunKey, writable: false);
                return key?.GetValue(RunName) is string;
            }
            catch
            {
                return false;
            }
        }
    }

    public static void Set(bool enabled, string exe)
    {
        if (!Supported) return;
        using var key = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(RunKey);
        if (enabled) key.SetValue(RunName, "\"" + exe + "\"");
        else key.DeleteValue(RunName, throwOnMissingValue: false);
    }
}
