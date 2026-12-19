using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Text;
using Unity.CodeEditor;

namespace NeovimEditor
{
    public class NeovimCommand
    {
        public static Process OpenNewInstance(string filePath, int line, int column)
        {
            var isGui = NeovimScriptEditor.IsGuiNeovimInstallation(CodeEditor.CurrentEditorPath);
            var args = isGui ? new List<string>() : SplitTerminal(NeovimScriptEditorPrefs.Terminal);
            var info = new ProcessStartInfo { UseShellExecute = false, CreateNoWindow = args.Count > 0 || isGui };
            args.Add(CodeEditor.CurrentEditorPath);
            info.FileName = args[0];
            args.RemoveAt(0);
            if (isGui) args.Add("--");
            args.Add($"+call cursor({Math.Max(1, line)},{Math.Max(1, column)})");
            args.Add("--");
            args.Add(filePath);
#if NETSTANDARD2_1_OR_GREATER || NETCOREAPP2_1_OR_GREATER
            foreach (var arg in args)
                info.ArgumentList.Add(arg);
#else
            info.Arguments = string.Join(" ", args.Select(QuoteArgument));
#endif
            return Process.Start(info);
        }

        private static List<string> SplitTerminal(string command)
        {
            var args = new List<string>();
            var word = new StringBuilder();
            char quote = '\0';
            bool started = false;
            foreach (var c in command ?? "")
            {
                if (quote != '\0')
                {
                    if (c == quote) quote = '\0';
                    else word.Append(c);
                }
                else if (char.IsWhiteSpace(c))
                {
                    if (started) args.Add(word.ToString());
                    word.Clear();
                    started = false;
                    continue;
                }
                else if (c == '"' || c == '\'') quote = c;
                else word.Append(c);
                started = true;
            }
            if (quote != '\0') throw new FormatException("Unclosed quote in terminal command.");
            if (started) args.Add(word.ToString());
            return args;
        }

        // Double backslashes before embedded quotes and before the closing quote.
        private static string QuoteArgument(string arg)
        {
            var result = new StringBuilder("\"");
            int slashes = 0;
            foreach (var c in arg)
            {
                if (c == '\\')
                {
                    slashes++;
                    continue;
                }
                result.Append('\\', c == '"' ? slashes * 2 + 1 : slashes);
                result.Append(c);
                slashes = 0;
            }
            return result.Append('\\', slashes * 2).Append('"').ToString();
        }
    }
}
