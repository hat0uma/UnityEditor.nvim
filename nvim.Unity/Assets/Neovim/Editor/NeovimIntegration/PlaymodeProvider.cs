using UnityEditor;

namespace NeovimEditor
{
    public class PlaymodeProvider
    {
        public void EnterPlaymode() => EditorApplication.EnterPlaymode();
        public void ExitPlaymode() => EditorApplication.ExitPlaymode();

        public void TogglePlaymode()
        {
            if (EditorApplication.isPlaying) ExitPlaymode();
            else EnterPlaymode();
        }

        public void TogglePause() => SetPause(!EditorApplication.isPaused);
        public void SetPause(bool paused) => EditorApplication.isPaused = paused;
    }
}
