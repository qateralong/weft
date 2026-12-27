param(
    [Parameter(Mandatory)][string]$Bin,
    [string]$Output = 'dist'
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$binPath = (Resolve-Path $Bin).Path
$outPath = (New-Item -ItemType Directory -Force $Output).FullName
$work = New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "weft-setup-$([guid]::NewGuid())")

try {
    $inno = Join-Path $work.FullName 'innosetup.exe'
    Invoke-WebRequest 'https://github.com/jrsoftware/issrc/releases/download/is-7_1_1/innosetup-7.1.1-x64.exe' -OutFile $inno
    $expectedHash = '8a5a6711c3766a6e5fb74f280ba0e3551e719ce94538d901fdbd1f8f9920b3f0'
    if ((Get-FileHash $inno -Algorithm SHA256).Hash -ne $expectedHash) {
        throw 'Inno Setup compiler checksum mismatch'
    }
    $compilerDir = Join-Path $work.FullName 'compiler'
    $process = Start-Process $inno -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CURRENTUSER /DIR=""$compilerDir""" -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "Inno Setup compiler installation failed ($($process.ExitCode))" }

    $zip = Join-Path $work.FullName 'wintun.zip'
    Invoke-WebRequest 'https://www.wintun.net/builds/wintun-0.14.1.zip' -OutFile $zip
    Expand-Archive $zip -DestinationPath $work.FullName
    Copy-Item (Join-Path $work.FullName 'wintun\bin\amd64\wintun.dll') $binPath -Force

    $version = (Select-String -Path (Join-Path $root 'Cargo.toml') -Pattern '^version = "(.*)"').Matches[0].Groups[1].Value
    & "$compilerDir\ISCC.exe" "/DVersion=$version" "/DBin=$binPath" "/O$outPath" "$PSScriptRoot\weft.iss"
    if ($LASTEXITCODE -ne 0) { throw "Weft installer compilation failed ($LASTEXITCODE)" }
}
finally {
    Remove-Item $work.FullName -Recurse -Force -ErrorAction SilentlyContinue
}
