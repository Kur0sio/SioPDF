$ErrorActionPreference = 'Stop'
$installerUrl = 'https://github.com/Kur0sio/SioPDF/releases/download/v1.3.2/SioPDF-Windows-x64-Setup.exe'
$expectedHash = '978CB0DAFB3CC68538DE56DDC33CD098BCF79A1038AEFB29CA24D4590F86A822'
$directory = Join-Path ([IO.Path]::GetTempPath()) ('SioPDF-' + [guid]::NewGuid().ToString('N'))
$installer = Join-Path $directory 'SioPDF-Windows-x64-Setup.exe'

New-Item -ItemType Directory -Path $directory | Out-Null
try {
    Invoke-WebRequest -UseBasicParsing -TimeoutSec 600 -Uri $installerUrl -OutFile $installer
    if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ne $expectedHash) {
        throw 'SioPDF Setup failed checksum verification.'
    }

    $process = Start-Process -FilePath $installer -Wait -PassThru
    if ($process.ExitCode -ne 0) {
        throw "SioPDF Setup exited with code $($process.ExitCode)."
    }
} finally {
    Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction SilentlyContinue
}
