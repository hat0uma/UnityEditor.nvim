using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using UnityEngine;

namespace NeovimEditor
{
    internal sealed class DiscoveryFile : IDisposable
    {
        [Serializable]
        private struct Instance
        {
            public int protocol_version, pid, port;
            public string package_version, token, project_dir;
        }

        [DllImport("libc")] private static extern uint getuid();
        [DllImport("libc", SetLastError = true)] private static extern int chmod(string path, uint mode);
        private static readonly bool Windows = RuntimeInformation.IsOSPlatform(OSPlatform.Windows);
        private readonly string path;

        private static string DirectoryPath()
        {
            var custom = Environment.GetEnvironmentVariable("UNITY_EDITOR_NVIM_RUNTIME_DIR");
            if (!string.IsNullOrEmpty(custom)) return Path.Combine(custom, "instances");
            if (Windows)
                return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "UnityEditorNvim", "instances");
            if (RuntimeInformation.IsOSPlatform(OSPlatform.OSX))
                return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
                    "Library", "Caches", "UnityEditorNvim", "instances");
            var runtime = Environment.GetEnvironmentVariable("XDG_RUNTIME_DIR");
            return string.IsNullOrEmpty(runtime)
                ? Path.Combine("/tmp", $"unity-editor-nvim-{getuid()}", "instances")
                : Path.Combine(runtime, "unity-editor-nvim", "instances");
        }

        private static void Protect(string target, uint mode)
        {
            if (Windows) return;
            if ((File.GetAttributes(target) & FileAttributes.ReparsePoint) != 0 || chmod(target, mode) != 0)
                throw new IOException("Cannot secure Neovim discovery path: " + target);
        }

        public DiscoveryFile(int port, string token)
        {
            var dir = DirectoryPath();
            if (!Windows && string.IsNullOrEmpty(Environment.GetEnvironmentVariable("UNITY_EDITOR_NVIM_RUNTIME_DIR")))
            {
                var parent = Directory.CreateDirectory(Path.GetDirectoryName(dir));
                Protect(parent.FullName, 448); // 0700
            }
            Directory.CreateDirectory(dir);
            Protect(dir, 448);
            int pid;
            using (var process = Process.GetCurrentProcess()) pid = process.Id;
            path = Path.Combine(dir, $"unity-{pid}.json");
            var temp = path + "." + Guid.NewGuid().ToString("N");
            var json = JsonUtility.ToJson(new Instance
            {
                protocol_version = Version.ProtocolVersion, package_version = Version.PackageVersion,
                pid = pid, port = port, token = token,
                project_dir = Directory.GetParent(Application.dataPath).FullName.Replace('\\', '/')
            });
            try
            {
                using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    Protect(temp, 384); // 0600
                    var bytes = Encoding.UTF8.GetBytes(json);
                    stream.Write(bytes, 0, bytes.Length);
                }
                if (File.Exists(path)) File.Replace(temp, path, null);
                else File.Move(temp, path);
            }
            finally { File.Delete(temp); }
        }

        public void Dispose()
        {
            try { File.Delete(path); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
