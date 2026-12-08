using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Windows.Forms;

internal static class Setup
{
    [STAThread]
    private static int Main(string[] args)
    {
        bool verify = args.Length == 1 && args[0] == "--verify";
        if (args.Length != 0 && !verify) return 2;

        string work = Path.Combine(Path.GetTempPath(), "HybridVI-" + Guid.NewGuid().ToString("N"));
        string trace = Path.Combine(Path.GetTempPath(), "HybridVI-Setup.log");
        try
        {
            Directory.CreateDirectory(work);
            using (Stream payload = Assembly.GetExecutingAssembly().GetManifestResourceStream("HybridVI.Payload.zip"))
            {
                if (payload == null) throw new InvalidDataException("Pacote do instalador ausente.");
                using (var archive = new ZipArchive(payload, ZipArchiveMode.Read))
                    archive.ExtractToDirectory(work);
            }

            string script = Path.Combine(work, "scripts", "Install-DistritoAmbar.ps1");
            string installed = Path.Combine(work, "installed");
            string preview = Path.Combine(work, "preview.png");
            string options = verify
                ? " -VerifyOnly -Destination " + Quote(installed)
                : " -ChooseFolder";
            options += " -RuntimeSource " + Quote(Path.Combine(work, "scripts", "runtime"));
            RunScript(work, Path.Combine(work, "portable", "pwsh", "pwsh.exe"), script, options, trace);
            if (verify)
            {
                VerifyEngine(installed);
                RunScript(installed, Path.Combine(installed, "portable", "pwsh", "pwsh.exe"),
                    Path.Combine(installed, "Start-DistritoAmbar.ps1"),
                    " -ProfileDirectory " + Quote(Path.Combine(work, "profile")) + " -Preview " + Quote(preview) + " -PreviewTab 1", trace);
                if (!File.Exists(preview) || new FileInfo(preview).Length == 0)
                    throw new InvalidDataException("O launcher não gerou a prévia de verificação.");
            }
            return 0;
        }
        catch (Exception error)
        {
            try { File.AppendAllText(trace, error + Environment.NewLine); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            if (!verify)
                MessageBox.Show(error.Message + Environment.NewLine + trace, "Instalador Hybrid VI",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
        finally
        {
            try { if (Directory.Exists(work)) Directory.Delete(work, true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    private static void VerifyEngine(string installed)
    {
        string engine = Path.Combine(installed, "runtime", "bin", "larp-owned-uav.exe");
        var start = new ProcessStartInfo(engine, "--version")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = Path.GetDirectoryName(engine),
            RedirectStandardOutput = true
        };
        using (Process child = Process.Start(start))
        {
            string version = child.StandardOutput.ReadToEnd().Trim();
            child.WaitForExit();
            if (child.ExitCode != 0 || !version.StartsWith("larp ", StringComparison.Ordinal))
                throw new InvalidDataException("O motor instalado não respondeu à verificação de versão.");
        }
    }

    private static void RunScript(string directory, string shell, string script, string options, string trace)
    {
        var start = new ProcessStartInfo(shell, "-NoLogo -NoProfile -ExecutionPolicy RemoteSigned -STA -File " + Quote(script) + options)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = directory,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        using (Process child = Process.Start(start))
        {
            var stdout = child.StandardOutput.ReadToEndAsync();
            var stderr = child.StandardError.ReadToEndAsync();
            child.WaitForExit();
            File.WriteAllText(trace, stdout.GetAwaiter().GetResult() + stderr.GetAwaiter().GetResult());
            if (child.ExitCode != 0)
                throw new InvalidOperationException("O processo retornou o código " + child.ExitCode + ".");
        }
    }

    private static string Quote(string path)
    {
        return "\"" + path + "\"";
    }
}
