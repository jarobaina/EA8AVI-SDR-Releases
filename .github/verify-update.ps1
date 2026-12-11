$ErrorActionPreference = 'Stop'
$directory = Join-Path $env:RUNNER_TEMP ('EA8AVI-SDR-install-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $directory | Out-Null
$binary = Join-Path $directory 'EA8AVI-SDR.exe'
$settings = Join-Path $directory 'EA8AVI-SDR.ini'
$expectedSettings = @('0', '127.0.0.1', '15321', '0', '100100000', '100200000', '72|1')
[IO.File]::WriteAllLines($settings, $expectedSettings)
$expected = '0.1.45.0'
$previous = '0.1.44'
$repo = 'jarobaina/EA8AVI-SDR-Releases'
$view = Join-Path $directory 'EA8AVI-SDR.view'
$viewData = @('0', '0', '0', '-110', '-20', '12', 'False', 'False', 'True', '2', '4', 'LSB', '2400')
[IO.File]::WriteAllLines($view, $viewData)
$memories = Join-Path $directory 'EA8AVI-SDR.memories'
[IO.File]::WriteAllLines($memories, @('7100000|LSB', '145500000|NFM'))
$memoryHash = (Get-FileHash -LiteralPath $memories).Hash
$audio = Join-Path $directory 'EA8AVI-SDR.icom-audio'
[IO.File]::WriteAllLines($audio, @('test-icom-usb-input', 'test-pc-speaker-output'))
$audioHash = (Get-FileHash -LiteralPath $audio).Hash
$transverters = Join-Path $directory 'EA8AVI-SDR.transverters'
[IO.File]::WriteAllLines($transverters, @("1,2 GHz`t1`t1152", "2,3 GHz`t1`t2160"))
$transverterHash = (Get-FileHash -LiteralPath $transverters).Hash
$bandMemories = Join-Path $directory 'EA8AVI-SDR.icom-bands'
[IO.File]::WriteAllLines($bandMemories, @("40 m`t7127000`t0`t0`t3`t2100", "20 m`t14074000`t1`t1`t2`t3000"))
$bandMemoryHash = (Get-FileHash -LiteralPath $bandMemories).Hash
$zip = Join-Path $directory 'previous.zip'
curl.exe -fsSL "https://github.com/$repo/releases/download/v$previous/EA8AVI-SDR-win-x64.zip" -o $zip
if ($LASTEXITCODE -ne 0) { throw 'Could not download the public starting ZIP.' }
Expand-Archive -LiteralPath $zip -DestinationPath $directory -Force
if ([reflection.assemblyname]::GetAssemblyName($binary).Version.ToString() -ne "$previous.0") { throw 'Wrong starting executable.' }
$originalHash = (Get-FileHash -LiteralPath $binary -Algorithm SHA256).Hash
$release = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases/latest" -UserAgent EA8AVI-SDR-test
if ($release.tag_name -ne 'v0.1.45') { throw 'Wrong latest public release.' }
$digest = ($release.assets | Where-Object name -eq 'EA8AVI-SDR.exe').digest
if ($digest -notmatch '^sha256:[a-fA-F0-9]{64}$') { throw 'Published asset has no digest.' }
$env:EA8AVI_GITHUB_TOKEN = $null

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class UpdatePrompt
{
    delegate bool Visit(IntPtr window, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(Visit visitor, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, Visit visitor, IntPtr data);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder value, int capacity);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr window, StringBuilder value, int capacity);
    [DllImport("user32.dll")] static extern IntPtr GetDlgItem(IntPtr window, int id);
    [DllImport("user32.dll", SetLastError = true)] static extern bool PostMessage(IntPtr window, uint message, IntPtr parameter, IntPtr control);

    public static bool Confirm(uint process, string version)
    {
        bool confirmed = false;
        EnumWindows(delegate(IntPtr window, IntPtr data)
        {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner != process) return true;
            var name = new StringBuilder(32);
            GetClassName(window, name, name.Capacity);
            if (name.ToString() != "#32770") return true;
            bool matches = false;
            EnumChildWindows(window, delegate(IntPtr child, IntPtr unused)
            {
                var text = new StringBuilder(2048);
                GetWindowText(child, text, text.Capacity);
                string value = text.ToString();
                matches = value.Contains("EA8AVI-SDR " + version) && value.Contains("Descargar e instalar");
                return !matches;
            }, IntPtr.Zero);
            IntPtr yes = GetDlgItem(window, 6);
            if (!matches || yes == IntPtr.Zero) return true;
            confirmed = PostMessage(window, 0x0111, new IntPtr(6), yes);
            return !confirmed;
        }, IntPtr.Zero);
        return confirmed;
    }

    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);

    public static bool HasNotes(uint process)
    {
        bool found = false;
        EnumWindows(delegate(IntPtr window, IntPtr data)
        {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner != process || !IsWindowVisible(window)) return true;
            var caption = new StringBuilder(160);
            GetWindowText(window, caption, caption.Capacity);
            found = caption.ToString() == "Novedades de EA8AVI-SDR 0.1.45";
            return !found;
        }, IntPtr.Zero);
        return found;
    }

    public static bool ShowsVfo(IntPtr window, string frequency)
    {
        bool matches = false;
        EnumChildWindows(window, delegate(IntPtr child, IntPtr unused)
        {
            var title = new StringBuilder(128);
            GetWindowText(child, title, title.Capacity);
            matches = title.ToString() == frequency;
            return !matches;
        }, IntPtr.Zero);
        return matches;
    }
}
'@

$app = Start-Process -FilePath $binary -WorkingDirectory $directory -PassThru
$restart = $null
$second = $null
try {
    $promptDeadline = [datetime]::UtcNow.AddSeconds(35)
    $confirmed = $false
    do {
        $app.Refresh()
        if ($app.HasExited) { throw 'The old executable quit before offering the update.' }
        $confirmed = [UpdatePrompt]::Confirm($app.Id, $expected)
        if (!$confirmed) { Start-Sleep -Milliseconds 180 }
    } until ($confirmed -or [datetime]::UtcNow -ge $promptDeadline)
    if (!$confirmed) { throw "$previous did not offer to install $expected at startup." }
    Write-Host "$previous offered $expected at startup. The test clicked Yes."
    if (!$app.WaitForExit(45000)) { throw "$previous did not close after confirming installation." }

    $restartDeadline = [datetime]::UtcNow.AddSeconds(25)
    do {
        $restart = Get-Process -Name 'EA8AVI-SDR' -ErrorAction SilentlyContinue |
            Where-Object { $_.Id -ne $app.Id -and $_.Path -eq $binary -and $_.MainWindowTitle -eq 'EA8AVI-SDR 0.1.45' } |
            Select-Object -First 1
        if (!$restart) { Start-Sleep -Milliseconds 180 }
    } until ($restart -or [datetime]::UtcNow -ge $restartDeadline)
    if (!$restart) { throw 'The replacement did not restart with a visible main window.' }
    if ([reflection.assemblyname]::GetAssemblyName($binary).Version.ToString() -ne $expected) {
        throw 'The executable that restarted has the wrong version.'
    }
    if ('sha256:' + (Get-FileHash -LiteralPath $binary -Algorithm SHA256).Hash -ne $digest) {
        throw 'The installed executable differs from the public release asset.'
    }
    $backup = Join-Path $directory 'EA8AVI-SDR.previous'
    if ((Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash -ne $originalHash) {
        throw 'The original executable was not preserved as the backup.'
    }
    if (($expectedSettings -join "`n") -cne ((Get-Content -LiteralPath $settings) -join "`n")) {
        throw 'The installation did not preserve the portable settings.'
    }
    if ($viewData -join ',' -cne ((Get-Content -LiteralPath $view) -join ',')) { throw 'The display settings were not preserved.' }
    if ((Get-FileHash -LiteralPath $memories).Hash -ne $memoryHash) { throw 'Saved frequency memories changed.' }
    Write-Host 'Saved frequency memories remained intact.'
    if ((Get-FileHash -LiteralPath $audio).Hash -ne $audioHash) { throw 'Saved IC-705 audio settings changed.' }
    Write-Host 'Saved IC-705 audio settings remained intact.'
    if ((Get-FileHash -LiteralPath $transverters).Hash -ne $transverterHash) { throw 'Saved transverter memories changed.' }
    Write-Host 'Saved transverter memories remained intact.'
    if ((Get-FileHash -LiteralPath $bandMemories).Hash -ne $bandMemoryHash) { throw 'Saved IC-705 band memories changed.' }
    Write-Host 'Saved IC-705 band memories remained intact.'
    if (![UpdatePrompt]::ShowsVfo($restart.MainWindowHandle, '100.100000 MHz')) {
        throw 'The restarted executable did not load the saved receiver VFO.'
    }
    $notesDeadline = [datetime]::UtcNow.AddSeconds(12)
    do {
        $hasNotes = [UpdatePrompt]::HasNotes($restart.Id)
        if (!$hasNotes) { Start-Sleep -Milliseconds 150 }
    } until ($hasNotes -or [datetime]::UtcNow -ge $notesDeadline)
    if (!$hasNotes) { throw 'The updated executable did not show the release notes window.' }
    $notesStamp = Join-Path $directory 'EA8AVI-SDR.novedades'
    if ((Get-Content -LiteralPath $notesStamp) -ne $expected) { throw 'The release notes marker is missing or incorrect.' }
    $null = $restart.CloseMainWindow()
    if (!$restart.WaitForExit(6000)) { throw 'The updated executable did not close normally.' }
    $second = Start-Process -FilePath $binary -WorkingDirectory $directory -PassThru
    $secondDeadline = [datetime]::UtcNow.AddSeconds(6)
    do {
        if ($second.HasExited) { throw 'The second launch terminated.' }
        if ([UpdatePrompt]::HasNotes($second.Id)) { throw 'The release notes were shown twice for the same version.' }
        Start-Sleep -Milliseconds 150
    } until ([datetime]::UtcNow -ge $secondDeadline)
    Write-Host 'The release notes appeared after the update and stayed dismissed on the next launch.'
    Write-Host "Installed $expected, verified its SHA-256, restarted it with the saved VFO, and preserved the $previous backup and all portable settings."
}
finally {
    foreach ($process in @($app, $restart, $second)) {
        if ($process -and !$process.HasExited) {
            $null = $process.CloseMainWindow()
            if (!$process.WaitForExit(3500)) { Stop-Process -InputObject $process }
        }
    }
}

