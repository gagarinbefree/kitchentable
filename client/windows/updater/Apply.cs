using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Security.Cryptography;
using System.Threading;
using System.Windows.Forms;

internal static class Apply
{
    const string App = "kitchentable.exe";
    const string Helper = "KitchenTable.Apply.exe";
    const long MaxExpanded = 512L * 1024 * 1024;

    static void Check(bool valid)
    {
        if (!valid) throw new InvalidDataException();
    }

    static Version VersionOf(string file)
    {
        var info = FileVersionInfo.GetVersionInfo(file);
        Check(info.ProductName == "KitchenTable");
        return new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart);
    }

    // Read the exact stream that was hashed. Never extract absolute paths,
    // device streams, links, or files outside the portable application's layout.
    internal static void Extract(string package, string next, string digest)
    {
        using (var stream = File.OpenRead(package))
        using (var hash = SHA256.Create())
        {
            var actual = BitConverter.ToString(hash.ComputeHash(stream)).Replace("-", "");
            Check(actual.Equals(digest, StringComparison.OrdinalIgnoreCase));
            stream.Position = 0;
            using (var zip = new ZipArchive(stream, ZipArchiveMode.Read))
            {
                long remaining = MaxExpanded;
                Check(zip.Entries.Count <= 4096);
                foreach (var entry in zip.Entries)
                {
                    var path = entry.FullName.Replace('\\', '/');
                    var parts = path.TrimEnd('/').Split('/');
                    Check(parts.All(p => p.Length > 0 && p.TrimEnd(' ', '.') == p &&
                        p.IndexOfAny(Path.GetInvalidFileNameChars()) < 0));
                    Check(parts[0] == "data" || (parts.Length == 1 &&
                        (path == App || path == Helper || path.EndsWith(".dll", StringComparison.OrdinalIgnoreCase))));
                    if (path.EndsWith("/")) continue;
                    Check(entry.Length <= remaining);
                    var file = Path.Combine(next, path);
                    Directory.CreateDirectory(Path.GetDirectoryName(file));
                    using (var input = entry.Open())
                    using (var output = File.Open(file, FileMode.CreateNew, FileAccess.Write))
                    {
                        var buffer = new byte[81920];
                        int n;
                        while ((n = input.Read(buffer, 0, buffer.Length)) > 0)
                        {
                            remaining -= n;
                            Check(remaining >= 0);
                            output.Write(buffer, 0, n);
                        }
                        Check(output.Length == entry.Length);
                    }
                }
            }
        }
        foreach (var name in new[] { App, Helper, "flutter_windows.dll", "data/app.so",
                                    "data/icudtl.dat", "data/flutter_assets/AssetManifest.bin" })
            Check(new FileInfo(Path.Combine(next, name)).Length > 0);
    }

    static void CheckDestination(string root, string relative)
    {
        var path = root;
        foreach (var part in relative.Split('\\'))
        {
            path = Path.Combine(path, part);
            if (Directory.Exists(path) || File.Exists(path))
                Check((File.GetAttributes(path) & FileAttributes.ReparsePoint) == 0);
        }
    }

    // Only touch files supplied by this release. Keep rollback copies on the
    // same volume, swap the EXE last, and roll back if launching it fails.
    internal static void Replace(string root, string stage, Action restart)
    {
        string next = Path.Combine(stage, "new");
        string old = Path.Combine(stage, "old");
        var changed = new Stack<Action>();
        try
        {
            foreach (var source in Directory.GetFiles(next, "*", SearchOption.AllDirectories)
                .OrderBy(f => Path.GetFileName(f) == App))
            {
                var relative = source.Substring(next.Length + 1);
                CheckDestination(root, relative);
                var target = Path.Combine(root, relative);
                var backup = Path.Combine(old, relative);
                Directory.CreateDirectory(Path.GetDirectoryName(target));
                if (File.Exists(target))
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(backup));
                    File.Replace(source, target, backup);
                    changed.Push(() => File.Replace(backup, target, source));
                }
                else
                {
                    File.Move(source, target);
                    changed.Push(() => File.Move(target, source));
                }
            }
            restart();
        }
        catch
        {
            var errors = new List<Exception>();
            foreach (var undo in changed)
            {
                try { undo(); }
                catch (Exception e) { errors.Add(e); }
            }
            if (errors.Count > 0) throw new AggregateException(errors);
            throw;
        }
    }

    static void Launch(string root)
    {
        using (var child = Process.Start(new ProcessStartInfo(Path.Combine(root, App)) {
            UseShellExecute = false, WorkingDirectory = root
        }))
            Check(child != null && !child.WaitForExit(1500));
    }

    static int Main(string[] args)
    {
        var folder = new DirectoryInfo(AppDomain.CurrentDomain.BaseDirectory);
        if (args.Length != 3 || !folder.Name.StartsWith(".kt-update-")) return 1;
        string stage = folder.FullName;
        string root = folder.Parent.FullName;
        string app = Path.Combine(root, App);
        string next = Path.Combine(stage, "new");
        bool closed = false, keepBackup = false, prepared = false;
        try
        {
            using (var parent = Process.GetProcessById(int.Parse(args[0])))
            {
                Check(parent.MainModule.FileName.Equals(app, StringComparison.OrdinalIgnoreCase));
                var current = VersionOf(app);
                var version = Version.Parse(args[1]);
                Check(version > current && !Directory.Exists(next) &&
                      !Directory.Exists(Path.Combine(stage, "old")));
                prepared = true;
                Extract(Path.Combine(stage, "package.zip"), next, args[2]);
                Check(VersionOf(Path.Combine(next, App)) == version);
                File.WriteAllText(Path.Combine(stage, "ready"), "");
                var wait = Stopwatch.StartNew();
                while (!File.Exists(Path.Combine(stage, "install")))
                {
                    if (File.Exists(Path.Combine(stage, "cancel")) || parent.HasExited ||
                        wait.Elapsed.TotalSeconds > 60) return 1;
                    Thread.Sleep(100);
                }
                if (!parent.WaitForExit(30000)) return 1;
                closed = true;
                Check(VersionOf(app) == current);
                Replace(root, stage, () => Launch(root));
            }
            return 0;
        }
        catch (Exception e)
        {
            keepBackup = e is AggregateException;
            if (closed)
            {
                if (!keepBackup) try { Launch(root); } catch { }
                bool english = Environment.GetEnvironmentVariable("KITCHENTABLE_LANGUAGE") == "en";
                MessageBox.Show(english ? (keepBackup
                    ? "Could not restore all files. Download the ZIP again. Copies saved in " + stage
                    : "Could not install the update. Close other KitchenTable windows and try again.")
                    : keepBackup
                    ? "Не удалось восстановить все файлы. Скачайте ZIP заново. Копии сохранены в " + stage
                    : "Не удалось установить обновление. Закройте другие окна KitchenTable и повторите попытку.",
                    "KitchenTable", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            else File.WriteAllText(Path.Combine(stage, "failed"), "");
            return 1;
        }
        finally
        {
            if (prepared) try
            {
                File.Delete(Path.Combine(stage, "package.zip"));
                if (Directory.Exists(next)) Directory.Delete(next, true);
                var old = Path.Combine(stage, "old");
                if (!keepBackup && Directory.Exists(old)) Directory.Delete(old, true);
                File.WriteAllText(Path.Combine(stage, "done"), "");
            }
            catch (IOException) {}
            catch (UnauthorizedAccessException) {}
        }
    }
}
