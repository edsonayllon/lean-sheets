using System.Reflection;
using System.Runtime.InteropServices;

namespace LeanSheets.Engine;

/// <summary>
/// The C functions LeanSheetsCore exports (Sources/SheetBridge/Exports.swift). Every string or buffer they return
/// belongs to us and goes back through <c>ls_free</c>, never through the CLR's own free (which is CoTaskMemFree on
/// Windows and would corrupt the heap). Strings go both ways as UTF-8: the CLR's default on Windows is ANSI, which
/// would mangle "é" or 東京 in a cell.
/// </summary>
internal static unsafe partial class Native
{
    private const string Library = "LeanSheetsCore";

    static Native()
    {
        // For tests and development: LEANSHEETS_CORE_DIR points at a Swift build folder (.build/debug). In the app
        // the DLL sits next to the exe, where the default search finds it.
        NativeLibrary.SetDllImportResolver(typeof(Native).Assembly, Resolve);
    }

    private static IntPtr Resolve(string name, Assembly assembly, DllImportSearchPath? path)
    {
        if (name != Library) return IntPtr.Zero;
        var folder = Environment.GetEnvironmentVariable("LEANSHEETS_CORE_DIR");
        if (string.IsNullOrEmpty(folder)) return IntPtr.Zero;
        foreach (var file in new[] { "LeanSheetsCore.dll", "libLeanSheetsCore.dylib", "libLeanSheetsCore.so" })
        {
            var full = Path.Combine(folder, file);
            if (File.Exists(full)) return NativeLibrary.Load(full);
        }
        return IntPtr.Zero;
    }

    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial IntPtr ls_open(byte* bytes, long count, string kind, string name);

    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial IntPtr ls_new(string name);

    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial IntPtr ls_call(long handle, string request);

    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial IntPtr ls_save(long handle, string kind, out long count, out IntPtr error);

    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial IntPtr ls_reload(long handle, byte* bytes, long count, string kind, string name, int saved);

    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial IntPtr ls_saved(long handle, string kind, string name);

    [LibraryImport(Library)]
    internal static partial void ls_close(long handle);

    [LibraryImport(Library)]
    internal static partial long ls_assistant_new();

    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial IntPtr ls_assistant(long handle, string request);

    [LibraryImport(Library)]
    internal static partial void ls_assistant_close(long handle);

    [LibraryImport(Library)]
    internal static partial void ls_free(IntPtr pointer);

    [LibraryImport(Library)]
    internal static partial IntPtr ls_version();

    /// <summary>Reads a string the engine returned, and frees it.</summary>
    internal static string Take(IntPtr pointer)
    {
        if (pointer == IntPtr.Zero) return "";
        try
        {
            return Marshal.PtrToStringUTF8(pointer) ?? "";
        }
        finally
        {
            ls_free(pointer);
        }
    }

    /// <summary>Copies a buffer the engine returned, and frees it.</summary>
    internal static byte[] TakeBytes(IntPtr pointer, long count)
    {
        if (pointer == IntPtr.Zero) return [];
        try
        {
            var bytes = new byte[count];
            Marshal.Copy(pointer, bytes, 0, checked((int)count));
            return bytes;
        }
        finally
        {
            ls_free(pointer);
        }
    }
}
