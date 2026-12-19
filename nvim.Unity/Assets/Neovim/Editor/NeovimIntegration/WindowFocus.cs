using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;

namespace NeovimEditor
{
    /// <summary>
    /// Brings a connected Neovim client's GUI or hosting terminal window to the foreground.
    /// Called from the Unity Editor process (the current foreground owner on double-click),
    /// so Windows allows transferring foreground focus to the target process.
    /// </summary>
    internal static class WindowFocus
    {
        private const uint TH32CS_SNAPPROCESS = 0x00000002;
        private const uint GW_OWNER = 4;
        private const int GWL_EXSTYLE = -20;
        private const int WS_EX_TOOLWINDOW = 0x00000080;
        private const int SW_RESTORE = 9;
        private const int MaxAncestorDepth = 8;

        private static readonly HashSet<string> StopProcesses = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "explorer", "svchost", "services", "wininit", "winlogon", "csrss", "smss", "system", "idle", "unity", "unityhub"
        };

        private delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr lParam);

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct PROCESSENTRY32
        {
            public uint dwSize;
            public uint cntUsage;
            public uint th32ProcessID;
            public IntPtr th32DefaultHeapID;
            public uint th32ModuleID;
            public uint cntThreads;
            public uint th32ParentProcessID;
            public int pcPriClassBase;
            public uint dwFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string szExeFile;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct RECT
        {
            public int Left, Top, Right, Bottom;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool Process32First(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool Process32Next(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CloseHandle(IntPtr hObject);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hwnd);

        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr hwnd);

        [DllImport("user32.dll")]
        private static extern IntPtr GetWindow(IntPtr hwnd, uint uCmd);

        [DllImport("user32.dll", EntryPoint = "GetWindowLong")]
        private static extern int GetWindowLong(IntPtr hwnd, int nIndex);

        [DllImport("user32.dll")]
        private static extern bool GetWindowRect(IntPtr hwnd, out RECT lpRect);

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hwnd, int nCmdShow);

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hwnd);

        [DllImport("user32.dll")]
        private static extern bool AllowSetForegroundWindow(uint dwProcessId);

        public static bool TryFocusProcess(int clientPid)
        {
            if (clientPid <= 0) return false;
            try
            {
                if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
                    return TryFocusWindows((uint)clientPid);
                if (RuntimeInformation.IsOSPlatform(OSPlatform.OSX))
                    return TryFocusMacOS(clientPid);
            }
            catch (Exception) { }
            return false;
        }

        private static bool TryFocusWindows(uint clientPid)
        {
            var processes = SnapshotProcesses();
            uint selfPid;
            using (var current = Process.GetCurrentProcess()) selfPid = (uint)current.Id;

            var visited = new HashSet<uint>();
            uint pid = clientPid;
            for (int depth = 0; depth < MaxAncestorDepth && pid != 0 && pid != selfPid && visited.Add(pid); depth++)
            {
                if (processes.TryGetValue(pid, out var info))
                {
                    var name = Path.GetFileNameWithoutExtension(info.exe ?? "");
                    if (StopProcesses.Contains(name)) return false;
                }

                var hwnd = FindTopLevelWindow(pid);
                if (hwnd != IntPtr.Zero)
                {
                    AllowSetForegroundWindow(pid);
                    if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
                    return SetForegroundWindow(hwnd);
                }

                if (!processes.TryGetValue(pid, out info)) break;
                pid = info.parent;
            }
            return false;
        }

        private static Dictionary<uint, (uint parent, string exe)> SnapshotProcesses()
        {
            var map = new Dictionary<uint, (uint parent, string exe)>();
            var snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
            if (snapshot == IntPtr.Zero || snapshot == new IntPtr(-1)) return map;
            try
            {
                var entry = new PROCESSENTRY32 { dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32)) };
                if (Process32First(snapshot, ref entry))
                {
                    do
                    {
                        map[entry.th32ProcessID] = (entry.th32ParentProcessID, entry.szExeFile);
                    }
                    while (Process32Next(snapshot, ref entry));
                }
            }
            finally
            {
                CloseHandle(snapshot);
            }
            return map;
        }

        private static IntPtr FindTopLevelWindow(uint targetPid)
        {
            IntPtr found = IntPtr.Zero;
            EnumWindows((hwnd, _) =>
            {
                GetWindowThreadProcessId(hwnd, out var winPid);
                if (winPid != targetPid) return true;
                if (!IsWindowVisible(hwnd)) return true;
                if (GetWindow(hwnd, GW_OWNER) != IntPtr.Zero) return true;
                if ((GetWindowLong(hwnd, GWL_EXSTYLE) & WS_EX_TOOLWINDOW) != 0) return true;
                if (!IsIconic(hwnd))
                {
                    if (!GetWindowRect(hwnd, out var rect) || rect.Right <= rect.Left || rect.Bottom <= rect.Top)
                        return true;
                }
                found = hwnd;
                return false;
            }, IntPtr.Zero);
            return found;
        }

        private static bool TryFocusMacOS(int clientPid)
        {
            var pids = new List<int>();
            var visited = new HashSet<int>();
            int pid = clientPid;
            for (int depth = 0; depth < MaxAncestorDepth && pid > 1 && visited.Add(pid); depth++)
            {
                pids.Add(pid);
                pid = ReadUnixParentPid(pid);
            }
            if (pids.Count == 0) return false;

            var pidList = string.Join(", ", pids);
            var script =
                "tell application \"System Events\"\n" +
                $"  repeat with targetPid in {{{pidList}}}\n" +
                "    set matching to (every application process whose unix id is targetPid)\n" +
                "    if (count of matching) > 0 then\n" +
                "      set frontmost of item 1 of matching to true\n" +
                "      return\n" +
                "    end if\n" +
                "  end repeat\n" +
                "end tell";

            var info = new ProcessStartInfo
            {
                FileName = "/usr/bin/osascript",
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
#if NETSTANDARD2_1_OR_GREATER || NETCOREAPP2_1_OR_GREATER
            info.ArgumentList.Add("-e");
            info.ArgumentList.Add(script);
#else
            info.Arguments = "-e \"" + script.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"";
#endif
            using (var proc = Process.Start(info))
            {
                return proc != null && proc.WaitForExit(1000) && proc.ExitCode == 0;
            }
        }

        private static int ReadUnixParentPid(int pid)
        {
            var info = new ProcessStartInfo
            {
                FileName = "/bin/ps",
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
#if NETSTANDARD2_1_OR_GREATER || NETCOREAPP2_1_OR_GREATER
            info.ArgumentList.Add("-o");
            info.ArgumentList.Add("ppid=");
            info.ArgumentList.Add("-p");
            info.ArgumentList.Add(pid.ToString());
#else
            info.Arguments = $"-o ppid= -p {pid}";
#endif
            using (var proc = Process.Start(info))
            {
                if (proc == null) return 0;
                var text = proc.StandardOutput.ReadToEnd();
                proc.WaitForExit(500);
                return int.TryParse(text.Trim(), out var parent) ? parent : 0;
            }
        }
    }
}
