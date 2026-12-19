using System;
using System.Text.RegularExpressions;
using Unity.CodeEditor;
using UnityEditor;
using UnityEngine;

namespace NeovimEditor
{
    [InitializeOnLoad]
    public static class NeovimIntegration
    {
        [Serializable]
        private struct State
        {
            public bool is_playing, is_compiling, is_updating;
        }

        [Serializable]
        private struct Welcome
        {
            public int protocol_version;
            public string package_version, unity_version;
            public bool is_playing, is_compiling, is_updating;
        }

        [Serializable]
        private struct OpenFile
        {
            public string file;
            public int line, column;
        }

        [Serializable]
        private struct Params
        {
#pragma warning disable 0649
            public int limit;
            public string[] severities;
#pragma warning restore 0649
        }

        [Serializable]
        private struct Completion
        {
            public bool ok;
            public int error_count, warning_count;
        }

        private static readonly RefreshProvider Refresh = new RefreshProvider();
        private static readonly PlaymodeProvider Playmode = new PlaymodeProvider();
        private static readonly LogHistoryProvider Logs = new LogHistoryProvider();
        private static TcpRpcServer server;
        private static State previous;
        private static double retryAfter;

        static NeovimIntegration()
        {
            EditorApplication.update += Update;
            EditorApplication.quitting += Stop;
            AssemblyReloadEvents.beforeAssemblyReload += Stop;
            AppDomain.CurrentDomain.DomainUnload += (_, __) => Stop();
        }

        private static void Stop()
        {
            System.Threading.Interlocked.Exchange(ref server, null)?.Dispose();
        }

        private static State CurrentState() => new State
        {
            is_playing = EditorApplication.isPlaying,
            is_compiling = EditorApplication.isCompiling,
            is_updating = EditorApplication.isUpdating
        };

        private static void Update()
        {
            if (!NeovimScriptEditorPrefs.EnableServerForOtherEditors && !(CodeEditor.CurrentEditor is NeovimScriptEditor))
            {
                Stop();
                return;
            }
            if (server == null)
            {
                if (EditorApplication.timeSinceStartup < retryAfter) return;
                try { server = new TcpRpcServer(); }
                catch (Exception e)
                {
                    retryAfter = EditorApplication.timeSinceStartup + 5;
                    Debug.LogWarning("[Neovim] Cannot start RPC server: " + e.Message);
                    return;
                }
                previous = CurrentState();
            }
            Refresh.Update(NotifyRefresh, NotifySolution);
            server.Update(Dispatch);
            var state = CurrentState();
            if (previous.is_playing != state.is_playing || previous.is_compiling != state.is_compiling ||
                previous.is_updating != state.is_updating)
            {
                previous = state;
                server.Notify("state_changed", JsonUtility.ToJson(state));
            }
        }

        private static bool NotifySolution() => server.Notify("sln_generated", "{\"ok\":true}");

        private static bool NotifyRefresh()
        {
            if (!server.HasClients) return false;
            Logs.GetCounts(out var errors, out var warnings);
            return server.Notify("refresh_completed", JsonUtility.ToJson(new Completion
            {
                ok = true, error_count = errors, warning_count = warnings
            }));
        }

        public static bool TryOpenFileInConnectedClient(string filePath, int line, int column)
        {
            if (server == null) return false;
            var payload = JsonUtility.ToJson(new OpenFile
            {
                file = System.IO.Path.GetFullPath(filePath).Replace('\\', '/'), line = line, column = column
            });
            if (!server.Notify("open_file", payload, true, out var clientPid, out var focusOnOpen))
                return false;
            if (focusOnOpen && clientPid > 0)
                WindowFocus.TryFocusProcess(clientPid);
            return true;
        }

        private static RpcEnvelope Dispatch(RpcEnvelope request)
        {
            int id = request.id;
            if (request.method == "hello")
            {
                var state = CurrentState();
                return RpcEnvelope.Success(id, JsonUtility.ToJson(new Welcome
                {
                    protocol_version = Version.ProtocolVersion, package_version = Version.PackageVersion,
                    unity_version = Application.unityVersion, is_playing = state.is_playing,
                    is_compiling = state.is_compiling, is_updating = state.is_updating
                }));
            }

            var json = request.payload?.Trim();
            // Neovim encodes an empty Lua table as an empty array.
            if (json == "[]") json = "{}";
            var invalid = RpcEnvelope.Error(id, -32602, "Invalid parameters");
            if (string.IsNullOrEmpty(json) || json[0] != '{') return invalid;
            Params args;
            try { args = JsonUtility.FromJson<Params>(json); }
            catch (ArgumentException) { return invalid; }

            switch (request.method)
            {
                case "refresh": Refresh.Refresh(); break;
                case "generate_sln": Refresh.GenerateSolution(); break;
                case "playmode_enter": Playmode.EnterPlaymode(); break;
                case "playmode_exit": Playmode.ExitPlaymode(); break;
                case "playmode_toggle": Playmode.TogglePlaymode(); break;
                case "playmode_pause":
                    // JsonUtility cannot distinguish an absent bool from an explicit false.
                    if (Regex.IsMatch(json, @"^\{\s*\}$")) Playmode.TogglePause();
                    else
                    {
                        var match = Regex.Match(json, @"^\{\s*""paused""\s*:\s*(true|false)\s*\}$");
                        if (!match.Success) return invalid;
                        Playmode.SetPause(match.Groups[1].Value == "true");
                    }
                    break;
                case "get_logs":
                    var entries = Logs.GetLogHistories(args.limit, args.severities, out var total, out var truncated);
                    return RpcEnvelope.Success(id, JsonUtility.ToJson(new LogsResponse
                    {
                        items = entries.ToArray(), total = total, truncated = truncated
                    }));
                case "clear_logs":
                    Logs.ClearLogs();
                    return RpcEnvelope.Success(id, "{\"cleared\":true}");
                default: return RpcEnvelope.Error(id, -32601, "Unknown method");
            }
            return RpcEnvelope.Success(id, "{\"accepted\":true}");
        }
    }
}
