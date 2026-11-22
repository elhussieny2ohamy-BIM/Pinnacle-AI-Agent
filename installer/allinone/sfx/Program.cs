// ---------------------------------------------------------------------------
// Pinnacle AI Agent - self-extracting bootstrapper
// ---------------------------------------------------------------------------
// This stub is prepended to a 7-Zip archive by installer\build-allinone.ps1:
//
//   [ stub.exe ][ payload.7z ][ Int64 archive length ]
//
// At run time it copies the embedded archive to a temporary file, extracts it
// with the bundled 7-Zip console (also embedded as a resource) into
// %LOCALAPPDATA%\PINNACLE\AllInOne, and then runs install.ps1 from there.
//
// Build (done automatically by build-allinone.ps1):
//   csc /target:exe /platform:anycpu /out:sfx-stub.exe
//       /resource:7za.exe,SevenZip installer\allinone\sfx\Program.cs
// ---------------------------------------------------------------------------
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;

internal static class Program
{
    private const string AppName = "Pinnacle AI Agent";

    private static int Main(string[] args)
    {
        bool quiet = false;
        foreach (string arg in args)
        {
            if (string.Equals(arg, "-quiet", StringComparison.OrdinalIgnoreCase)) quiet = true;
        }

        try
        {
            string root = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "PINNACLE",
                "AllInOne");
            Directory.CreateDirectory(root);

            string temp = Path.Combine(Path.GetTempPath(), "pinnacle-sfx-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(temp);

            string sevenZip = Path.Combine(temp, "7za.exe");
            using (Stream resource = Assembly.GetExecutingAssembly().GetManifestResourceStream("SevenZip"))
            {
                if (resource == null) throw new InvalidOperationException("The embedded 7-Zip extractor is missing.");
                using (FileStream file = File.Create(sevenZip)) { resource.CopyTo(file); }
            }

            string self = Assembly.GetExecutingAssembly().Location;
            long archiveLength;
            using (FileStream input = File.OpenRead(self))
            {
                input.Seek(-8, SeekOrigin.End);
                byte[] trailer = new byte[8];
                ReadExactly(input, trailer, 8);
                archiveLength = BitConverter.ToInt64(trailer, 0);
            }

            long fileLength = new FileInfo(self).Length;
            long archiveStart = fileLength - 8 - archiveLength;
            if (archiveLength <= 0 || archiveStart <= 0)
                throw new InvalidDataException("The installer payload is damaged (bad archive trailer).");

            string archive = Path.Combine(temp, "payload.7z");
            Console.WriteLine();
            Console.WriteLine("  " + AppName);
            Console.WriteLine("  --------------------------------------------------------------");
            Console.WriteLine("  Unpacking the offline payload to:");
            Console.WriteLine("    " + root);
            Console.WriteLine();

            using (FileStream input = File.OpenRead(self))
            using (FileStream output = File.Create(archive))
            {
                input.Seek(archiveStart, SeekOrigin.Begin);
                CopyBytes(input, output, archiveLength);
            }

            int exit = Run(sevenZip, "x \"" + archive + "\" -o\"" + root + "\" -y -aoa -bd -bso1 -bsp1", false);
            if (exit != 0) throw new InvalidOperationException("7-Zip extraction failed with exit code " + exit + ".");

            TryDelete(archive);
            TryDelete(sevenZip);
            TryDeleteDirectory(temp);

            Console.WriteLine();
            Console.WriteLine("  Payload unpacked. Running the installer ...");
            Console.WriteLine();

            string installer = Path.Combine(root, "install.ps1");
            if (!File.Exists(installer)) throw new FileNotFoundException("install.ps1 was not found after extraction.", installer);

            int code = Run("powershell.exe",
                "-NoProfile -ExecutionPolicy Bypass -File \"" + installer + "\"", false);

            if (code != 0)
            {
                Console.WriteLine();
                Console.WriteLine("  The installer finished with exit code " + code + ".");
                Console.WriteLine("  See %TEMP%\\pinnacle-ai-agent-install.log for details.");
            }

            if (!quiet) Pause();
            return code;
        }
        catch (Exception ex)
        {
            Console.WriteLine();
            Console.WriteLine("  ERROR: " + ex.Message);
            Console.WriteLine();
            Console.WriteLine("  If this keeps happening, extract the archive manually with 7-Zip");
            Console.WriteLine("  and run install.ps1 from the extracted folder.");
            if (!quiet) Pause();
            return 1;
        }
    }

    private static int Run(string exe, string arguments, bool shell)
    {
        ProcessStartInfo info = new ProcessStartInfo(exe, arguments);
        info.UseShellExecute = shell;
        if (!shell) info.CreateNoWindow = false;
        using (Process process = Process.Start(info))
        {
            process.WaitForExit();
            return process.ExitCode;
        }
    }

    private static void ReadExactly(Stream stream, byte[] buffer, int count)
    {
        int offset = 0;
        while (offset < count)
        {
            int read = stream.Read(buffer, offset, count - offset);
            if (read <= 0) throw new EndOfStreamException();
            offset += read;
        }
    }

    private static void CopyBytes(Stream input, Stream output, long count)
    {
        byte[] buffer = new byte[1024 * 1024];
        long remaining = count;
        while (remaining > 0)
        {
            int read = input.Read(buffer, 0, (int)Math.Min(buffer.Length, remaining));
            if (read <= 0) throw new EndOfStreamException();
            output.Write(buffer, 0, read);
            remaining -= read;
        }
    }

    private static void Pause()
    {
        Console.WriteLine();
        Console.Write("  Press Enter to close this window... ");
        try { Console.ReadLine(); } catch { }
    }

    private static void TryDelete(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); } catch { }
    }

    private static void TryDeleteDirectory(string path)
    {
        try { if (Directory.Exists(path)) Directory.Delete(path, true); } catch { }
    }
}
