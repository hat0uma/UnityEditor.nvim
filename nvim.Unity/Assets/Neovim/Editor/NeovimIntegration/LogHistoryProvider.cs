using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using UnityEngine;

namespace NeovimEditor
{
    /// <summary>
    /// Log entry
    /// </summary>
    [Serializable]
    public struct LogEntry
    {
        public string file;
        public int line;
        public int column;
        public string message;
        public string details;
        public string severity;
    }

    /// <summary>
    /// Logs response containing list of log entries.
    /// </summary>
    [Serializable]
    public struct LogsResponse
    {
        public LogEntry[] items;
        public int total;
        public bool truncated;
    }


    /// <summary>
    /// Provider for retrieving log history from Unity Editor's Console.
    /// </summary>
    public class LogHistoryProvider
    {
        private static string _projectRoot;
        private static string ProjectRoot => _projectRoot ??= Directory.GetParent(Application.dataPath).FullName;

        // Reusable LogEntry wrapper
        private readonly UnityEditor_LogEntry _logEntry;

        public LogHistoryProvider()
        {
            if (UnityEditor_LogEntry.IsAvailable)
            {
                _logEntry = new UnityEditor_LogEntry();
            }
        }

        public List<LogEntry> GetLogHistories(int limit, string[] severities, out int total, out bool truncated)
        {
            var result = new List<LogEntry>();
            total = 0;
            truncated = false;
            if (_logEntry == null) return result;
            if (limit <= 0) limit = 500;
            var filter = severities == null || severities.Length == 0 ? null :
                new HashSet<string>(severities, StringComparer.OrdinalIgnoreCase);
            // Reserve space for the response envelope, metadata and array punctuation.
            int remaining = TcpRpcServer.MaxPayload - 1024;
            UnityEditor_LogEntry.StartGettingEntries();
            try
            {
                for (int i = UnityEditor_LogEntry.GetCount() - 1; i >= 0; i--)
                {
                    if (!_logEntry.GetEntryInternal(i)) continue;
                    var severity = ParseMode(_logEntry.Mode);
                    if (filter != null && !filter.Contains(severity)) continue;
                    total++;
                    if (result.Count >= limit || remaining <= 0) continue;
                    var entry = new LogEntry
                    {
                        file = ToAbsolutePath(_logEntry.File),
                        line = _logEntry.Line,
                        column = _logEntry.Column,
                        message = UnityEditor_LogEntry.GetRenderedLine(i),
                        details = _logEntry.Message,
                        severity = severity
                    };
                    // The payload itself is a JSON string, so count its escaped bytes.
                    var json = JsonUtility.ToJson(entry);
                    remaining -= System.Text.Encoding.UTF8.GetByteCount(json) + 1;
                    foreach (char c in json)
                        if (c == '"' || c == '\\') remaining--;
                    if (remaining >= 0) result.Add(entry);
                }
            }
            finally { UnityEditor_LogEntry.EndGettingEntries(); }
            result.Reverse();
            truncated = total > result.Count;
            return result;
        }

        public void ClearLogs() => UnityEditor_LogEntry.Clear();

        public void GetCounts(out int errorCount, out int warningCount)
        {
            errorCount = warningCount = 0;
            if (UnityEditor_LogEntry.TryGetCounts(out errorCount, out warningCount) || _logEntry == null) return;
            UnityEditor_LogEntry.StartGettingEntries();
            try
            {
                int count = UnityEditor_LogEntry.GetCount();
                for (int i = 0; i < count; i++)
                {
                    if (!_logEntry.GetEntryInternal(i)) continue;
                    switch (ParseMode(_logEntry.Mode))
                    {
                        case "error": errorCount++; break;
                        case "warning": warningCount++; break;
                    }
                }
            }
            finally { UnityEditor_LogEntry.EndGettingEntries(); }
        }

        private static string ToAbsolutePath(string relativePath)
        {
            if (string.IsNullOrEmpty(relativePath))
            {
                return "";
            }
            if (Path.IsPathRooted(relativePath))
            {
                return relativePath;
            }
            return Path.GetFullPath(Path.Combine(ProjectRoot, relativePath));
        }

        private static string ParseMode(int mode)
        {
            if (UnityEditor_LogEntry.IsError(mode))
            {
                return "error";
            }

            if (UnityEditor_LogEntry.IsWarning(mode))
            {
                return "warning";
            }

            return "info";
        }
    }

    /// <summary>
    /// Reflection wrapper for UnityEditor.LogEntry and UnityEditor.LogEntries internal APIs.
    /// See: https://github.com/Unity-Technologies/UnityCsReference/blob/master/Editor/Mono/LogEntries.bindings.cs
    /// </summary>
    public class UnityEditor_LogEntry
    {
        // Reflection Types
        private static readonly Type LogEntryType = typeof(UnityEditor.Editor).Assembly.GetType("UnityEditor.LogEntry");
        private static readonly Type LogEntriesType = typeof(UnityEditor.Editor).Assembly.GetType("UnityEditor.LogEntries");
        private static readonly Type LogMessageFlagsExtensionsType = typeof(UnityEditor.Editor).Assembly.GetType("UnityEditor.LogMessageFlagsExtensions");

        // Console flag for timestamp display
        public const int SHOWTIMESTAMP_FLAG = 1 << 10;

        // Reflection Methods for LogEntries static class
        private static readonly MethodInfo _startGettingEntries;
        private static readonly MethodInfo _endGettingEntries;
        private static readonly MethodInfo _getCount;
        private static readonly MethodInfo _getEntryInternal;
        private static readonly MethodInfo _getLinesAndModeFromEntryInternal;
        private static readonly PropertyInfo _consoleFlagsProp;
        private static readonly MethodInfo _setConsoleFlag;

        // Reflection Methods for LogMessageFlagsExtensions static class
        private static readonly MethodInfo _isWarning;
        private static readonly MethodInfo _isError;

        // Reflection Fields for LogEntry instance
        private static readonly FieldInfo _fileField;
        private static readonly FieldInfo _lineField;
        private static readonly FieldInfo _columnField;
        private static readonly FieldInfo _messageField;
        private static readonly FieldInfo _modeField;

        // Reusable instance for GetEntryInternal
        private readonly object _instance;

        public static bool IsAvailable => _startGettingEntries != null && _endGettingEntries != null && _getEntryInternal != null && _getCount != null;

        static UnityEditor_LogEntry()
        {
            if (LogEntryType == null || LogEntriesType == null)
            {
                return;
            }

            // LogEntries static methods
            _startGettingEntries = LogEntriesType.GetMethod("StartGettingEntries", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
            _endGettingEntries = LogEntriesType.GetMethod("EndGettingEntries", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
            _getCount = LogEntriesType.GetMethod("GetCount", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
            _getEntryInternal = LogEntriesType.GetMethod("GetEntryInternal", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
            _getLinesAndModeFromEntryInternal = LogEntriesType.GetMethod("GetLinesAndModeFromEntryInternal", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
            _consoleFlagsProp = LogEntriesType.GetProperty("consoleFlags", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
            _setConsoleFlag = LogEntriesType.GetMethod("SetConsoleFlag", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);

            // LogEntry instance fields
            var flags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
            _fileField = LogEntryType.GetField("file", flags);
            _lineField = LogEntryType.GetField("line", flags);
            _columnField = LogEntryType.GetField("column", flags);
            _messageField = LogEntryType.GetField("message", flags);
            _modeField = LogEntryType.GetField("mode", flags);

            // LogMessageFlagsExtensions static methods
            if (LogMessageFlagsExtensionsType == null) return;
            _isError = LogMessageFlagsExtensionsType.GetMethod("IsError", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
            _isWarning = LogMessageFlagsExtensionsType.GetMethod("IsWarning", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
        }

        public UnityEditor_LogEntry()
        {
            if (LogEntryType != null)
            {
                _instance = Activator.CreateInstance(LogEntryType);
            }
        }

        // Properties to access LogEntry fields
        public string File => (string)_fileField?.GetValue(_instance) ?? "";
        public int Line => (int?)_lineField?.GetValue(_instance) ?? 0;
        public int Column => (int?)_columnField?.GetValue(_instance) ?? 0;
        public string Message => (string)_messageField?.GetValue(_instance) ?? "";
        public int Mode => Convert.ToInt32(_modeField?.GetValue(_instance));

        // Static methods wrapping LogEntries
        public static int ConsoleFlags
        {
            get => (int?)_consoleFlagsProp?.GetValue(null) ?? 0;
            set => _consoleFlagsProp?.SetValue(null, value);
        }

        public static void SetConsoleFlag(int bit, bool value)
        {
            _setConsoleFlag?.Invoke(null, new object[] { bit, value });
        }

        public static void StartGettingEntries()
        {
            _startGettingEntries?.Invoke(null, null);
        }

        public static void EndGettingEntries()
        {
            _endGettingEntries?.Invoke(null, null);
        }

        public static int GetCount()
        {
            return (int?)_getCount?.Invoke(null, null) ?? 0;
        }

        /// <summary>
        /// Get entry at specified index and populate this instance's fields.
        /// </summary>
        public bool GetEntryInternal(int index)
        {
            if (_getEntryInternal == null || _instance == null)
            {
                return false;
            }

            return _getEntryInternal.Invoke(null, new object[] { index, _instance }) as bool? == true;
        }

        /// <summary>
        /// Get the rendered line string for an entry.
        /// </summary>
        public static string GetRenderedLine(int index)
        {
            if (_getLinesAndModeFromEntryInternal == null)
            {
                return "";
            }

            // Arguments:
            // 1 - int index
            // 2 - int numberOfLines
            // 3 - ref int mask
            // 4 - [in, out] ref string outString
            var parameters = new object[] { index, 1, 0, "" };
            _getLinesAndModeFromEntryInternal.Invoke(null, parameters);
            return (string)parameters[3];
        }

        public static bool TryGetCounts(out int errors, out int warnings)
        {
            errors = 0;
            warnings = 0;
            var method = LogEntriesType?.GetMethod("GetCountsByType", BindingFlags.Public |
                BindingFlags.NonPublic | BindingFlags.Static);
            if (method == null) return false;
            try
            {
                var counts = new object[] { 0, 0, 0 };
                method.Invoke(null, counts);
                errors = counts[0] as int? ?? 0;
                warnings = counts[1] as int? ?? 0;
                return true;
            }
            catch (Exception)
            {
                return false;
            }
        }

        public static void Clear()
        {
            var clear = LogEntriesType?.GetMethod("Clear", BindingFlags.Public | BindingFlags.NonPublic |
                BindingFlags.Static, null, Type.EmptyTypes, null);
            if (clear == null) throw new MissingMethodException("UnityEditor.LogEntries.Clear");
            clear.Invoke(null, null);
        }

        private static bool Matches(MethodInfo method, int mode, int fallbackMask)
        {
            if (method == null) return (mode & fallbackMask) != 0;
            var type = method.GetParameters()[0].ParameterType;
            object value = type.IsEnum ? Enum.ToObject(type, mode) : (object)mode;
            return method.Invoke(null, new[] { value }) as bool? == true;
        }

        // Older editors expose LogMessageFlags without the extension methods.
        public static bool IsWarning(int mode) => Matches(_isWarning, mode, (1 << 7) | (1 << 9) | (1 << 12));
        public static bool IsError(int mode) => Matches(_isError, mode,
            1 | (1 << 1) | (1 << 4) | (1 << 6) | (1 << 8) | (1 << 11) | (1 << 13) | (1 << 17) | (1 << 21));
    }
}
