using System.ComponentModel;
using System.Runtime.InteropServices;

namespace Phos.App.Interop;

// The WinRT picker only accepts a list of known start locations. The Win32
// common dialog also accepts the directory selected on the output sheet.
internal static unsafe class ExportSavePicker
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct OpenFileName
    {
        public uint Size;
        public nint Owner, Instance;
        public char* Filter;
        public nint CustomFilter;
        public uint MaxCustomFilter, FilterIndex;
        public char* File;
        public uint MaxFile;
        public nint FileTitle;
        public uint MaxFileTitle;
        public char* InitialDirectory;
        public nint Title;
        public uint Flags;
        public ushort FileOffset, ExtensionOffset;
        public char* DefaultExtension;
        public nint CustomData, Hook, TemplateName, Reserved;
        public uint ReservedValue, FlagsEx;
    }

    [DllImport("comdlg32.dll", ExactSpelling = true)]
    private static extern bool GetSaveFileNameW(ref OpenFileName dialog);

    [DllImport("comdlg32.dll", ExactSpelling = true)]
    private static extern uint CommDlgExtendedError();

    public static string? Pick(nint owner, string directory, string suggestedName, string label, string extension)
    {
        var file = new char[32768];
        suggestedName.AsSpan().CopyTo(file);
        string filter = $"{label} (*{extension})\0*{extension}\0\0";
        fixed (char* path = file, start = directory, types = filter, ext = extension.TrimStart('.'))
        {
            var dialog = new OpenFileName
            {
                Size = (uint)sizeof(OpenFileName), Owner = owner, Filter = types, FilterIndex = 1,
                File = path, MaxFile = (uint)file.Length, InitialDirectory = start, DefaultExtension = ext,
                Flags = 0x00080000 | 0x00000800 | 0x00000008 | 0x00000002 // Explorer | PathMustExist | NoChangeDir | OverwritePrompt
            };
            if (GetSaveFileNameW(ref dialog)) return new string(path);
            uint error = CommDlgExtendedError();
            if (error != 0) throw new Win32Exception((int)error);
            return null;
        }
    }
}
