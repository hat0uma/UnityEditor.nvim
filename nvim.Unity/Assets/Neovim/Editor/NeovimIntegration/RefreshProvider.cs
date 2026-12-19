using System;
using Unity.CodeEditor;
using UnityEditor;

namespace NeovimEditor
{
    public class RefreshProvider
    {
        private const string RefreshKey = "NeovimEditor.RefreshRequested";
        private const string SolutionKey = "NeovimEditor.GenerateSolutionRequested";
        private double refreshDeadline, solutionDeadline;

        public void Refresh() => Schedule(RefreshKey);
        public void GenerateSolution() => Schedule(SolutionKey);

        // Persist both queued and started work. Give the response a frame to leave before reload.
        private void Schedule(string key)
        {
            if (key == RefreshKey)
            {
                int phase = SessionState.GetInt(key, 0);
                if (phase == 1 || phase == 3) return;
                if (phase == 2 && (EditorApplication.isCompiling || EditorApplication.isUpdating))
                {
                    // Run one more refresh before notifying clients.
                    SessionState.SetInt(key, 3);
                    return;
                }
            }
            SessionState.SetInt(key, 1);
            if (key == RefreshKey) refreshDeadline = 0;
            else solutionDeadline = 0;
        }

        public void Update(Func<bool> refreshed, Func<bool> generated)
        {
            Advance(RefreshKey, ref refreshDeadline, refreshed);
            Advance(SolutionKey, ref solutionDeadline, generated);
        }

        private static void Advance(string key, ref double deadline, Func<bool> notify)
        {
            int phase = SessionState.GetInt(key, 0);
            if (phase == 0 || EditorApplication.isCompiling || EditorApplication.isUpdating) return;
            if (phase == 1 || phase == 3)
            {
                deadline = 0;
                SessionState.SetInt(key, 2);
                try
                {
                    if (key == RefreshKey) AssetDatabase.Refresh();
                    else CodeEditor.CurrentEditor.SyncAll();
                }
                catch
                {
                    SessionState.EraseInt(key);
                    throw;
                }
                return;
            }
            var now = EditorApplication.timeSinceStartup;
            if (deadline == 0) deadline = now + 5;
            if (now >= deadline || notify())
            {
                SessionState.EraseInt(key);
                deadline = 0;
            }
        }
    }
}
