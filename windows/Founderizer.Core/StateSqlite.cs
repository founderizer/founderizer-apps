using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;

namespace Founderizer.Core;

// This assembly runs on Windows and its tests run on all three platforms. Use the OS library, including the
// copy of SQLite that Windows ships in System32. The source generator supplies the marshalling for Native AOT.
internal static partial class StateSqlite
{
    private const string Library = "Founderizer.SystemSqlite";

    static StateSqlite() => NativeLibrary.SetDllImportResolver(typeof(StateSqlite).Assembly, Resolve);

    private static nint Resolve(string name, Assembly assembly, DllImportSearchPath? searchPath)
    {
        if (name != Library) return 0;
        if (OperatingSystem.IsWindows()) return NativeLibrary.Load(Path.Combine(Environment.SystemDirectory, "winsqlite3.dll"));
        if (OperatingSystem.IsMacOS()) return NativeLibrary.Load("/usr/lib/libsqlite3.dylib");
        return NativeLibrary.Load("libsqlite3.so.0", assembly, DllImportSearchPath.SafeDirectories);
    }

    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int sqlite3_open_v2(string path, out nint db, int flags, nint vfs);
    [LibraryImport(Library)] internal static partial int sqlite3_close(nint db);
    [LibraryImport(Library)] internal static partial nint sqlite3_errmsg(nint db);
    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int sqlite3_exec(nint db, string sql, nint callback, nint context, nint errmsg);
    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int sqlite3_prepare_v2(nint db, string sql, int length, out nint statement, nint tail);
    [LibraryImport(Library)] internal static partial int sqlite3_finalize(nint statement);
    [LibraryImport(Library)] internal static partial int sqlite3_reset(nint statement);
    [LibraryImport(Library)] internal static partial int sqlite3_clear_bindings(nint statement);
    [LibraryImport(Library, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial int sqlite3_bind_text(nint statement, int index, string value, int length, nint destroy);
    [LibraryImport(Library)] internal static partial int sqlite3_bind_double(nint statement, int index, double value);
    [LibraryImport(Library)] internal static partial int sqlite3_bind_int64(nint statement, int index, long value);
    [LibraryImport(Library)] internal static partial int sqlite3_step(nint statement);
    [LibraryImport(Library)] internal static partial nint sqlite3_column_text(nint statement, int column);
    [LibraryImport(Library)] internal static partial long sqlite3_column_int64(nint statement, int column);
    [LibraryImport(Library)] internal static partial int sqlite3_stmt_status(nint statement, int op, int reset);
    [LibraryImport(Library)] internal static partial int sqlite3_total_changes(nint db);
}
