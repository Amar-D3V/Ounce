// The C entry point of OunceTools: runs nx_extract or dmsh_xlate in-process, as their executables would run, for the Ounce tool bridge (ounce/bridge, applet
// "libtool"). A run gets the command's working directory and environment, its standard output and error are collected and handed back, and the tool's static state
// is put back as it was before the first run, so runs follow one another in one process. Runs are serialized: the working directory, the environment and the
// console are the process's.
// The exception, when the command's environment has OUNCE_PARALLEL_TOOLS=1 (the app's experimental setting): dmsh_xlate runs alongside other dmsh_xlate runs, as its
// executables do on the Mac. Its Main has no static state and reads nothing of the environment that matters to the build (DMSH_STACK only adds stack traces), so such
// a run sets no environment and changes no working directory (it is serialized as above when its working directory is not the process's), and its console output
// goes to the run's own buffers through a writer that picks them by thread.
using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics.CodeAnalysis;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;

namespace Ounce;

static unsafe class Exports
{
    static readonly object s_lock = new();
    static readonly Dictionary<Type, List<(FieldInfo field, object value)>> s_initial = new();

    /// <summary>Runs one tool. tool: "nx_extract" or "dmsh_xlate" (UTF-8). argv: argc UTF-8 strings (the tool's arguments, without its name). cwd: the working
    /// directory, or null. envp: null, or a null-terminated list of KEY=VALUE (UTF-8) set for the run. *out_ptr / *err_ptr receive the standard output and error
    /// (free each with ounce_dotnet_free). Returns the exit code; 127 for an unknown tool, 70 when the tool throws.</summary>
    [UnmanagedCallersOnly(EntryPoint = "ounce_dotnet_run")]
    public static int Run(byte* tool, byte** argv, int argc, byte* cwd, byte** envp, byte** out_ptr, nint* out_len, byte** err_ptr, nint* err_len)
    {
        string name = Marshal.PtrToStringUTF8((nint)tool) ?? "";
        var args = new string[argc];
        for (int i = 0; i < argc; i++) args[i] = Marshal.PtrToStringUTF8((nint)argv[i]) ?? "";
        string dir = cwd == null ? null : Marshal.PtrToStringUTF8((nint)cwd);
        var env = new List<(string, string)>();
        if (envp != null)
            for (int i = 0; envp[i] != null; i++)
            {
                string kv = Marshal.PtrToStringUTF8((nint)envp[i]) ?? "";
                int eq = kv.IndexOf('=');
                if (eq > 0) env.Add((kv[..eq], kv[(eq + 1)..]));
            }

        int code;
        var stdout = new MemoryStream();
        var stderr = new MemoryStream();
        if (name == "dmsh_xlate" && env.Contains(("OUNCE_PARALLEL_TOOLS", "1")) && SameDirectory(dir))
        {
            code = RunAlongside(args, stdout, stderr);
            Hand(stdout, out_ptr, out_len);
            Hand(stderr, err_ptr, err_len);
            return code;
        }
        lock (s_lock)
        {
            TextWriter oldOut = Console.Out, oldErr = Console.Error;
            string oldDir = Environment.CurrentDirectory;
            var oldEnv = new List<(string, string)>();
            var o = new StreamWriter(stdout, new UTF8Encoding(false)) { AutoFlush = true };
            var e = new StreamWriter(stderr, new UTF8Encoding(false)) { AutoFlush = true };
            try
            {
                foreach (var (k, v) in env) { oldEnv.Add((k, Environment.GetEnvironmentVariable(k))); Environment.SetEnvironmentVariable(k, v); }
                if (!string.IsNullOrEmpty(dir)) Environment.CurrentDirectory = dir;
                Console.SetOut(o);
                Console.SetError(e);
                code = name switch
                {
                    "nx_extract" => Invoke(typeof(P), args),
                    "dmsh_xlate" => Invoke(typeof(SwshXlate), args),
                    _ => Unknown(name, e),
                };
            }
            catch (Exception ex)
            {
                var inner = ex is TargetInvocationException t && t.InnerException != null ? t.InnerException : ex;
                e.WriteLine($"{name}: unhandled {inner.GetType().FullName}: {inner.Message}");
                e.WriteLine(inner.StackTrace);
                code = 70;
            }
            finally
            {
                o.Flush(); e.Flush();
                Console.SetOut(oldOut);
                Console.SetError(oldErr);
                try { Environment.CurrentDirectory = oldDir; } catch (IOException) { }
                for (int i = oldEnv.Count - 1; i >= 0; i--) Environment.SetEnvironmentVariable(oldEnv[i].Item1, oldEnv[i].Item2);
            }
        }
        Hand(stdout, out_ptr, out_len);
        Hand(stderr, err_ptr, err_len);
        return code;
    }

    static bool SameDirectory(string dir)
    {
        if (string.IsNullOrEmpty(dir)) return true;
        try { return Path.GetFullPath(dir).TrimEnd('/') == Path.GetFullPath(Environment.CurrentDirectory).TrimEnd('/'); }
        catch (Exception) { return false; }
    }

    /// <summary>A console writer while parallel runs are possible: a thread's writes go to the writer its run set, any other thread's to the console's own.</summary>
    sealed class ByThread : TextWriter
    {
        readonly System.Threading.ThreadLocal<TextWriter> _mine = new();
        readonly TextWriter _fallback;
        public ByThread(TextWriter fallback) => _fallback = fallback;
        public TextWriter Use(TextWriter w) { var old = _mine.Value; _mine.Value = w; return old; }
        TextWriter W => _mine.Value ?? _fallback;
        public override Encoding Encoding => Encoding.UTF8;
        public override void Write(char value) => W.Write(value);
        public override void Write(string value) => W.Write(value);
        public override void Write(char[] buffer, int index, int count) => W.Write(buffer, index, count);
        public override void Write(ReadOnlySpan<char> buffer) => W.Write(buffer);
        public override void WriteLine(string value) => W.WriteLine(value);
        public override void Flush() => W.Flush();
    }
    static ByThread s_out, s_err;
    static TextWriter s_outInstalled, s_errInstalled;   // what Console.Out / Console.Error are once the by-thread writers are set (Console wraps them)

    static int RunAlongside(string[] args, MemoryStream stdout, MemoryStream stderr)
    {
        lock (s_lock)   // the console's writers become the by-thread ones, unless they are already (a serialized run puts back what it found)
        {
            if (s_out == null || !ReferenceEquals(Console.Out, s_outInstalled) || !ReferenceEquals(Console.Error, s_errInstalled))
            {
                s_out = new ByThread(Console.Out); s_err = new ByThread(Console.Error);
                Console.SetOut(s_out); Console.SetError(s_err);
                s_outInstalled = Console.Out; s_errInstalled = Console.Error;
            }
        }
        ByThread bo = s_out, be = s_err;
        var o = new StreamWriter(stdout, new UTF8Encoding(false)) { AutoFlush = true };
        var e = new StreamWriter(stderr, new UTF8Encoding(false)) { AutoFlush = true };
        TextWriter oldO = bo.Use(o), oldE = be.Use(e);
        try
        {
            object r = XlateMain().Invoke(null, new object[] { args });
            return r is int c ? c : 0;
        }
        catch (Exception ex)
        {
            var inner = ex is TargetInvocationException t && t.InnerException != null ? t.InnerException : ex;
            e.WriteLine($"dmsh_xlate: unhandled {inner.GetType().FullName}: {inner.Message}");
            e.WriteLine(inner.StackTrace);
            return 70;
        }
        finally
        {
            o.Flush(); e.Flush();
            bo.Use(oldO); be.Use(oldE);
        }
    }

    static MethodInfo s_xlateMain;
    static MethodInfo XlateMain() => s_xlateMain ??= MainOf(typeof(SwshXlate));

    static MethodInfo MainOf([DynamicallyAccessedMembers(Kept)] Type program) =>
        program.GetMethod("Main", BindingFlags.Static | BindingFlags.NonPublic | BindingFlags.Public, null, new[] { typeof(string[]) }, null)
        ?? throw new MissingMethodException(program.Name, "Main");

    [UnmanagedCallersOnly(EntryPoint = "ounce_dotnet_free")]
    public static void Free(byte* p) => NativeMemory.Free(p);

    static int Unknown(string name, TextWriter e)
    {
        e.WriteLine($"OunceTools: no tool {name} (nx_extract, dmsh_xlate)");
        return 127;
    }

    static void Hand(MemoryStream s, byte** ptr, nint* len)
    {
        var data = s.GetBuffer();
        int n = (int)s.Length;
        byte* p = (byte*)NativeMemory.Alloc((nuint)Math.Max(n, 1));
        if (n > 0) Marshal.Copy(data, 0, (nint)p, n);
        *ptr = p;
        *len = n;
    }

    /// <summary>The tool class's Main(string[]), with its static fields as they were before its first run: plain values are put back, and the collections
    /// it fills (nx_extract's list of damaged files) are emptied.</summary>
    const DynamicallyAccessedMemberTypes Kept = DynamicallyAccessedMemberTypes.PublicFields | DynamicallyAccessedMemberTypes.NonPublicFields
        | DynamicallyAccessedMemberTypes.PublicMethods | DynamicallyAccessedMemberTypes.NonPublicMethods;

    static int Invoke([DynamicallyAccessedMembers(Kept)] Type program, string[] args)
    {
        const BindingFlags Static = BindingFlags.Static | BindingFlags.NonPublic | BindingFlags.Public;
        if (!s_initial.TryGetValue(program, out var initial))
        {
            initial = new List<(FieldInfo, object)>();
            foreach (var f in program.GetFields(Static))
                if (!f.IsLiteral) initial.Add((f, f.GetValue(null)));
            s_initial[program] = initial;
        }
        else
        {
            foreach (var (f, v) in initial)
            {
                if (f.IsInitOnly) { if (v is IList list && !list.IsReadOnly && !list.IsFixedSize) list.Clear(); else if (v is IDictionary d && !d.IsReadOnly) d.Clear(); }
                else f.SetValue(null, v);
            }
        }
        var main = program.GetMethod("Main", Static, null, new[] { typeof(string[]) }, null)
            ?? throw new MissingMethodException(program.Name, "Main");
        object r = main.Invoke(null, new object[] { args });
        return r is int code ? code : 0;
    }
}
