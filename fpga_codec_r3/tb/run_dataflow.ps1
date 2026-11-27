param(
    [string]$VivadoBin,
    [ValidatePattern('^[A-Za-z0-9_-]+$')]
    [string]$Image0 = 'img_cameraman',
    [ValidatePattern('^[A-Za-z0-9_-]+$')]
    [string]$Image1 = 'syn_noise',
    [switch]$Uart
)

$ErrorActionPreference = 'Stop'
$board = Split-Path $PSScriptRoot
$root = Split-Path $board
$vectors = Join-Path $root 'vectors/full'
if (-not $VivadoBin) {
    $VivadoBin = Split-Path (Get-Command xvlog.bat -ErrorAction Stop).Source
}
$VivadoBin = (Resolve-Path -LiteralPath $VivadoBin).Path

$images = @($Image0, $Image1)
$build = Join-Path ([IO.Path]::GetTempPath()) ("codec-dataflow-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $build | Out-Null
$pixels = [System.Collections.Generic.List[string]]::new()
for ($slot = 0; $slot -lt $images.Count; $slot++) {
    $imageDir = Join-Path $vectors $images[$slot]
    $bank = [IO.File]::ReadAllLines((Join-Path $imageDir 'image.mem'))
    if ($bank.Length -ne 65536) {
        throw "Image $($images[$slot]) must have exactly 65536 pixel bytes."
    }
    $pixels.AddRange($bank)

    $target = Join-Path $build "expected/image$slot"
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    for ($q = 0; $q -lt 4; $q++) {
        $quality = Join-Path $target "q$q"
        New-Item -ItemType Directory -Path $quality | Out-Null
        foreach ($file in 'n_words.mem', 'words.mem', 'recon.mem') {
            Copy-Item -LiteralPath (Join-Path $imageDir "q$q/$file") -Destination $quality
        }
    }
}
[IO.File]::WriteAllLines((Join-Path $build 'images.mem'), $pixels, [Text.Encoding]::ASCII)

$boardRtl = (Get-ChildItem -Path (Join-Path $board 'rtl/*.v') -File).FullName
$codecRtl = (Get-ChildItem -Path (Join-Path $root 'rtl_fixed/*.sv') -File).FullName
$top = if ($Uart) { 'tb_codec_uart_pl' } else { 'tb_codec_dataflow' }
$bench = Join-Path $PSScriptRoot "$top.sv"
$pass = "$($top.ToUpperInvariant()): PASS"
Write-Host "Image 0 = $Image0, image 1 = $Image1"
Write-Host "Simulation logs: $build"

Push-Location $build
try {
    & (Join-Path $VivadoBin 'xvlog.bat') -sv -i (Join-Path $board 'rtl') @boardRtl @codecRtl $bench
    if ($LASTEXITCODE) { throw "xvlog failed with exit code $LASTEXITCODE" }
    & (Join-Path $VivadoBin 'xelab.bat') --timescale 1ns/1ps "work.$top" -s dataflow
    if ($LASTEXITCODE) { throw "xelab failed with exit code $LASTEXITCODE" }
    & (Join-Path $VivadoBin 'xsim.bat') dataflow -runall -onerror quit
    if ($LASTEXITCODE -or -not (Select-String -LiteralPath xsim.log -SimpleMatch $pass)) {
        throw "Dataflow regression failed. See $build/xsim.log."
    }
}
finally {
    Pop-Location
}
