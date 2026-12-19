using System;
using System.Runtime.InteropServices;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using Unity.CodeEditor;

namespace NeovimEditor
{
    public interface IDiscovery
    {
        CodeEditor.Installation[] PathCallback();
    }

    /// <summary>
    /// This class is responsible for discovering Neovim installations.
    /// </summary>
    public class NeovimDiscovery : IDiscovery
    {
        CodeEditor.Installation[] m_Installations;
        readonly System.Diagnostics.Stopwatch m_Age = new System.Diagnostics.Stopwatch();

        public CodeEditor.Installation[] PathCallback()
        {
            // Unity can query this repeatedly while drawing Preferences.
            if (m_Installations == null || m_Age.Elapsed >= TimeSpan.FromSeconds(5))
            {
                m_Installations = FindInstallationPaths().ToArray();
                m_Age.Restart();
            }
            return (CodeEditor.Installation[])m_Installations.Clone();
        }

        IEnumerable<CodeEditor.Installation> FindInstallationPaths()
        {
            var windows = RuntimeInformation.IsOSPlatform(OSPlatform.Windows);
            var seen = new HashSet<string>(windows ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal);
            var extensions = PathExtensions();
            var executables = new[] { "nvim", "neovide", "nvim-qt", "goneovim", "vima" };

            var candidates = SearchDirectories(windows).Distinct(seen.Comparer)
                .SelectMany(dir => executables.SelectMany(exe => extensions.Select(ext => ExistingPath(dir, exe + ext))));
            if (windows)
            {
                var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if (!string.IsNullOrEmpty(local))
                {
                    var root = Path.Combine(local, "Programs", "Vima");
                    candidates = candidates.Concat(new[] {
                        ExistingPath(root, @"bin\vima.exe"), ExistingPath(root, "Vima.exe")
                    });
                }
            }

            foreach (var fullPath in candidates)
            {
                if (fullPath == null || !seen.Add(fullPath)) continue;
                yield return new CodeEditor.Installation
                {
                    Name = $"{NeovimScriptEditor.InstallationName(fullPath)} ({fullPath})",
                    Path = fullPath
                };
            }
        }

        static IEnumerable<string> SearchDirectories(bool windows)
        {
            var path = Environment.GetEnvironmentVariable("PATH") ?? "";
            if (windows)
            {
                // Unity Hub may have inherited PATH before Vima was installed.
                try
                {
                    path += Path.PathSeparator + Environment.GetEnvironmentVariable("PATH", EnvironmentVariableTarget.User);
                }
                catch (System.Security.SecurityException) { }
                catch (PlatformNotSupportedException) { }
            }
            foreach (var entry in path.Split(Path.PathSeparator))
            {
                var dir = entry.Trim().Trim('"');
                if (!string.IsNullOrWhiteSpace(dir))
                    yield return windows ? Environment.ExpandEnvironmentVariables(dir) : dir;
            }
        }

        static string ExistingPath(string directory, string file)
        {
            try
            {
                var path = Path.Combine(directory, file);
                return File.Exists(path) ? Path.GetFullPath(path) : null;
            }
            catch (ArgumentException) { }
            catch (NotSupportedException) { }
            catch (IOException) { }
            catch (System.Security.SecurityException) { }
            return null;
        }
        public string[] PathExtensions()
        {
            if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
            {
                var extensions = Environment.GetEnvironmentVariable("PATHEXT");
                var entries = !string.IsNullOrEmpty(extensions) ? extensions.Split(Path.PathSeparator) : new string[] { ".exe" };
                return entries.Select(ext => ext.Trim()).Where(ext => ext.Length > 0)
                    .Distinct(StringComparer.OrdinalIgnoreCase).DefaultIfEmpty(".exe").ToArray();
            }
            else
            {
                return new string[] { "" };
            }
        }
    }
}
