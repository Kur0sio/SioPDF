$ErrorActionPreference = 'Stop'
$target = $env:SIOPDF_REPAIR_TARGET
$incoming = $target + '.repair-' + [guid]::NewGuid().ToString('N')
$backup = $incoming + '.backup'
$expected = $env:SIOPDF_REPAIR_SHA256
$supported = @(
    '108DE4D35204FE32C730CA10BDE47545D4D06EB6C299B12EF88B946A7EDA0AD1',
    'B318A312391C37BC37B9CB54B745358A85A22172FE6A7305F7CF11B7358EA563',
    'DD8D2EA37116A69753056526181C79F29A5C933D92C791B9C4146984652AA993',
    '9D09FFE6D626749160DF60DFBE62074EAE28AB61C93F9C21D41CF835653955E7'
)

try {
    if (Get-Process -Name 'SioPDF', 'Folio PDF' -ErrorAction SilentlyContinue) {
        exit 2
    }

    $current = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
    if ($current -eq $expected) { exit 0 }
    if ($supported -notcontains $current) { exit 3 }

    # Keep the replacement and backup on the same volume as the installed archive.
    [IO.File]::Copy($env:SIOPDF_REPAIR_PAYLOAD, $incoming)
    if ((Get-FileHash -LiteralPath $incoming -Algorithm SHA256).Hash -ne $expected) {
        exit 4
    }
    if (Get-Process -Name 'SioPDF', 'Folio PDF' -ErrorAction SilentlyContinue) {
        exit 2
    }

    [IO.File]::Replace($incoming, $target, $backup)
    exit 0
} catch {
    if ([IO.File]::Exists($backup) -and -not [IO.File]::Exists($target)) {
        [IO.File]::Move($backup, $target)
    }
    Write-Output $_.Exception.Message
    exit 5
} finally {
    Remove-Item -LiteralPath $incoming -Force -ErrorAction SilentlyContinue
}
