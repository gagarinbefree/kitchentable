using System;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;

class ApplyTests
{
    static void Check(bool success)
    {
        if (!success) throw new Exception("Update assertion failed");
    }

    static void Invalid(Action action)
    {
        try { action(); }
        catch (InvalidDataException) { return; }
        throw new Exception("Accepted invalid update");
    }

    static void Main()
    {
        string root = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString())).FullName;
        try
        {
            string zip = Path.Combine(root, "bad.zip");
            using (var stream = File.Create(zip))
            using (var archive = new ZipArchive(stream, ZipArchiveMode.Create))
            using (var writer = new StreamWriter(archive.CreateEntry("data/../../escape").Open()))
                writer.Write("bad");
            string digest;
            using (var hash = SHA256.Create())
                digest = BitConverter.ToString(hash.ComputeHash(File.ReadAllBytes(zip))).Replace("-", "");
            Invalid(() => Apply.Extract(zip, Path.Combine(root, "a"), new string('0', 64)));
            Invalid(() => Apply.Extract(zip, Path.Combine(root, "b"), digest));
            Check(!File.Exists(Path.Combine(root, "escape")));

            string stage = Path.Combine(root, "stage");
            string next = Path.Combine(stage, "new");
            string app = Path.Combine(root, "kitchentable.exe");
            string dll = Path.Combine(root, "flutter_windows.dll");
            string data = Path.Combine(root, "data/app.so");
            foreach (var dir in new[] { root, next })
            {
                Directory.CreateDirectory(Path.Combine(dir, "data"));
                foreach (var name in new[] { "kitchentable.exe", "flutter_windows.dll", "data/app.so" })
                    File.WriteAllText(Path.Combine(dir, name), dir == root ? "old" : "new");
            }
            File.WriteAllText(Path.Combine(root, "my.txt"), "keep");
            bool failed = false;
            using (File.Open(app, FileMode.Open, FileAccess.Read, FileShare.None))
            {
                try { Apply.Replace(root, stage, () => { throw new Exception("Restarted early"); }); }
                catch (IOException) { failed = true; }
            }
            Check(failed && File.ReadAllText(dll) == "old" && File.ReadAllText(data) == "old");
            try { Apply.Replace(root, stage, () => { throw new IOException("Cannot restart"); }); }
            catch (IOException) {}
            Check(File.ReadAllText(app) == "old" && File.ReadAllText(dll) == "old");
            bool started = false;
            Apply.Replace(root, stage, () => { started = true; });
            Check(started && File.ReadAllText(app) == "new" && File.ReadAllText(dll) == "new");
            Check(File.ReadAllText(data) == "new" && File.ReadAllText(Path.Combine(root, "my.txt")) == "keep");
            Console.WriteLine("Windows update tests passed");
        }
        finally { Directory.Delete(root, true); }
    }
}
