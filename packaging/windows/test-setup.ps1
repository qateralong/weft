param(
    [Parameter(Mandatory)][string]$Setup
)

$ErrorActionPreference = 'Stop'
$env:WEFT_LANG = 'en'
$Setup = (Resolve-Path $Setup).Path
$app = Join-Path $env:ProgramFiles 'Weft'
$uninstall = Join-Path $app 'unins000.exe'
$runKey = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'
$work = New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "weft-setup-test-$([guid]::NewGuid())")


$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$dumpbin = & $vswhere -latest -products '*' -find 'VC\Tools\MSVC\**\bin\Hostx64\x64\dumpbin.exe' | Select-Object -First 1
if (-not $dumpbin) { throw 'Could not find the MSVC dependency inspection tool' }

function Invoke-Package([string]$File, [string]$Arguments, [string]$Log) {
    $oldTime = Get-Date
    $process = Start-Process $File -ArgumentList $Arguments -PassThru
    if (-not $process.WaitForExit(120000)) { throw "Installation timed out: $File" }
    Write-Host "$([IO.Path]::GetFileName($File)) completed in $([int]((Get-Date) - $oldTime).TotalSeconds)s"
    if ($process.ExitCode -ne 0) {
        if (Test-Path $Log) { Get-Content $Log -Tail 80 }
        throw "Installer exit code $($process.ExitCode)"
    }
}

function Read-WeftDeviceKey {
    $status = & "$app\weft.exe" status
    if ($LASTEXITCODE -ne 0) { throw 'weftd did not respond' }
    $key = $status | Select-String -Pattern '^Key:\s+([a-z2-7]+)\s*$'
    if (-not $key) { throw 'No device identity reported by weftd' }
    return $key.Matches[0].Groups[1].Value
}

function Assert-WeftInstalled {
    $service = Get-Service weftd
    if ($service.Status -ne 'Running' -or $service.StartType -ne 'Automatic') {
        throw "Expected weftd to be running with automatic startup, got $($service.Status), $($service.StartType)"
    }
    if ((Get-ItemPropertyValue $runKey Weft) -ne ('"' + $app + '\weft-gui.exe" --hidden')) {
        throw 'Missing Weft sign-in startup entry'
    }
    $pathEntries = [Environment]::GetEnvironmentVariable('Path', 'Machine').Split(';')
    if (@($pathEntries | Where-Object { $_ -eq $app }).Count -ne 1) {
        throw 'Expected exactly one Weft entry in the system PATH'
    }
    foreach ($binary in 'weft.exe', 'weftd.exe', 'weft-gui.exe') {
        $imports = & $dumpbin /DEPENDENTS (Join-Path $app $binary)
        if ($LASTEXITCODE -ne 0 -or $imports -match '^\s*(vcruntime|msvcp)[\w_]*\.dll\s*$') {
            throw "$binary must run without an external Visual C++ Redistributable"
        }
    }
    Read-WeftDeviceKey | Out-Null
}

$log = Join-Path $work.FullName 'setup.log'
$installArgs = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LANG=english /LOG=""$log"""
$uninstallLog = Join-Path $work.FullName 'uninstall.log'
$uninstallArgs = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=""$uninstallLog"""
try {
    $msiWasStopped = (Get-Service msiserver).Status -eq 'Stopped'
    Invoke-Package $Setup "$installArgs /LAUNCHWEFT" $log
    Assert-WeftInstalled
    if (-not (Select-String -Path $log -SimpleMatch 'No previous Weft MSI registration. Skipping Windows Installer.' -Quiet)) {
        throw 'A clean install should skip Windows Installer'
    }
    if ($msiWasStopped -and (Get-Service msiserver).Status -ne 'Stopped') {
        throw 'Clean installation started the Windows Installer service'
    }
    if (-not (Select-String -Path $log -Pattern 'Started Weft GUI: .*\\weft-gui\.exe' -Quiet)) {
        throw 'The installer did not start the Weft GUI'
    }
    Get-Process weft-gui -ErrorAction SilentlyContinue | Stop-Process -ErrorAction SilentlyContinue
    Invoke-Package $Setup $installArgs $log
    Assert-WeftInstalled
    Invoke-Package $uninstall $uninstallArgs $uninstallLog
    if (Get-Service weftd -ErrorAction SilentlyContinue) { throw 'Uninstall left the Weft service installed' }
    if (Get-ItemProperty $runKey -Name Weft -ErrorAction SilentlyContinue) { throw 'Uninstall left a startup entry' }
    if ([Environment]::GetEnvironmentVariable('Path', 'Machine').Split(';') -contains $app) {
        throw 'Uninstall left a PATH entry'
    }

    $legacy = Join-Path $work.FullName 'weft-1.1.19-x64.msi'
    $legacyLog = Join-Path $work.FullName 'msi.log'
    Invoke-WebRequest 'https://github.com/qateralong/weft/releases/download/v1.1.19/weft-1.1.19-x64.msi' -OutFile $legacy
    if ((Get-FileHash $legacy -Algorithm SHA256).Hash -ne '62a5868b0ef05e99104e8cbed268a13125cd652f3c551964491486ec9612b0e8') {
        throw 'Legacy Weft MSI checksum mismatch'
    }
    Invoke-Package "$env:WINDIR\System32\msiexec.exe" "/i ""$legacy"" /qn /norestart /l*v ""$legacyLog""" $legacyLog
    $oldKey = Read-WeftDeviceKey
    Invoke-Package $Setup $installArgs $log
    Assert-WeftInstalled
    if ((Read-WeftDeviceKey) -ne $oldKey) { throw 'Upgrade changed the Weft device identity' }
    $oldProduct = Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' |
        Where-Object { $_.DisplayName -eq 'Weft' -and $_.WindowsInstaller -eq 1 }
    if ($oldProduct) { throw 'Upgrade left the old MSI installed' }
    Invoke-Package $uninstall $uninstallArgs $uninstallLog
}
catch {
    foreach ($diagnostic in $log, $uninstallLog, (Join-Path $env:ProgramData 'Weft\weftd.log')) {
        if (Test-Path $diagnostic) { Get-Content $diagnostic -Tail 100 -ErrorAction Continue }
    }
    throw
}
finally {
    Remove-Item $work.FullName -Recurse -Force -ErrorAction SilentlyContinue
}
