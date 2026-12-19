using UnityEditor;

namespace NeovimEditor
{
    public class NeovimScriptEditorPrefs
    {
        private class Key
        {
            private const string Format = "com.hat0uma.ide.neovim.{0}";
            public static string Terminal = string.Format(Format, "Terminal");
            public static string EnableServerForOtherEditors = string.Format(Format, "EnableServerForOtherEditors");
        }

        /// <summary>
        /// Terminal for new Neovim process.
        /// </summary>
        public static string Terminal
        {
            get => EditorPrefs.GetString(Key.Terminal, "");
            set => EditorPrefs.SetString(Key.Terminal, value);
        }

        public static bool EnableServerForOtherEditors
        {
            get => EditorPrefs.GetBool(Key.EnableServerForOtherEditors, true);
            set => EditorPrefs.SetBool(Key.EnableServerForOtherEditors, value);
        }
    }
}
