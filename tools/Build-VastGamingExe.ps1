# Build-VastGamingExe.ps1
# Compile tools\VastGamingSetup.ps1 en dist\VastGamingSetup.exe (ps2exe).
# Le script VM sunshine-vast-vm-setup.sh est injecte en base64 : l exe est autonome.
#
# Usage :
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\Build-VastGamingExe.ps1

[CmdletBinding()]
param(
    [string]$OutputDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$toolsDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$repoRoot = Split-Path -Parent $toolsDir
if (-not $OutputDir) { $OutputDir = Join-Path $repoRoot 'dist' }

$sourcePs1 = Join-Path $toolsDir 'VastGamingSetup.ps1'
$vmSetup = Join-Path $repoRoot 'sunshine-vast-vm-setup.sh'
$modulePath = Join-Path $repoRoot '.tools\ps2exe\pkg\ps2exe.psd1'

foreach ($required in @($sourcePs1, $vmSetup, $modulePath)) {
    if (-not (Test-Path -LiteralPath $required)) { throw "Fichier manquant : $required" }
}

# 1) Script VM en base64 (LF, sans CRLF : il tourne sous bash).
$vmText = (Get-Content -LiteralPath $vmSetup -Raw) -replace "`r`n", "`n"
$vmB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($vmText))

# 2) Injection dans une copie temporaire du script PowerShell.
$psText = Get-Content -LiteralPath $sourcePs1 -Raw
if ($psText -notmatch '@@VM_SETUP_B64@@') { throw 'Placeholder @@VM_SETUP_B64@@ introuvable dans VastGamingSetup.ps1.' }
$psText = $psText.Replace('@@VM_SETUP_B64@@', $vmB64)

$utf8Bom = New-Object System.Text.UTF8Encoding($true)
$staging = Join-Path $env:TEMP 'VastGamingSetup.built.ps1'
[System.IO.File]::WriteAllText($staging, $psText, $utf8Bom)

# 2b) Visuel : icone .ico + splash couleur (PNG reduit, injecte en base64).
Add-Type -AssemblyName System.Drawing
$imagePath = Join-Path $repoRoot 'assets\splash.jpg'
$iconPath = Join-Path $OutputDir 'VastGamingSetup.ico'

function New-IconFromImage {
    param([System.Drawing.Image]$Source, [string]$Path, [int[]]$Sizes)

    $side = [math]::Min($Source.Width, $Source.Height)
    $square = New-Object System.Drawing.Bitmap($side, $side)
    $g = [System.Drawing.Graphics]::FromImage($square)
    $g.Clear([System.Drawing.Color]::Black)
    $g.DrawImage($Source, (New-Object System.Drawing.Rectangle(0, 0, $side, $side)),
        (New-Object System.Drawing.Rectangle([int](($Source.Width - $side) / 2), [int](($Source.Height - $side) / 2), $side, $side)),
        [System.Drawing.GraphicsUnit]::Pixel)
    $g.Dispose()

    $frames = @()
    foreach ($size in $Sizes) {
        $bmp = New-Object System.Drawing.Bitmap($size, $size)
        $gb = [System.Drawing.Graphics]::FromImage($bmp)
        $gb.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $gb.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $gb.DrawImage($square, 0, 0, $size, $size)
        $gb.Dispose()
        $ms = New-Object System.IO.MemoryStream
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $frames += [pscustomobject]@{ Size = $size; Data = $ms.ToArray() }
        $ms.Dispose()
        $bmp.Dispose()
    }
    $square.Dispose()

    $fs = [System.IO.File]::Create($Path)
    $bw = New-Object System.IO.BinaryWriter($fs)
    try {
        $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$frames.Count)
        $offset = 6 + (16 * $frames.Count)
        foreach ($frame in $frames) {
            $dim = if ($frame.Size -ge 256) { 0 } else { $frame.Size }
            $bw.Write([byte]$dim); $bw.Write([byte]$dim)
            $bw.Write([byte]0); $bw.Write([byte]0)
            $bw.Write([uint16]1); $bw.Write([uint16]32)
            $bw.Write([uint32]$frame.Data.Length); $bw.Write([uint32]$offset)
            $offset += $frame.Data.Length
        }
        foreach ($frame in $frames) { $bw.Write($frame.Data) }
    }
    finally { $bw.Dispose(); $fs.Dispose() }
}

function New-SplashPngBase64 {
    param([System.Drawing.Image]$Source, [int]$Width = 240)

    $height = [int][math]::Round($Source.Height * ($Width / $Source.Width))
    $bmp = New-Object System.Drawing.Bitmap($Width, $height)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::Black)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.DrawImage($Source, 0, 0, $Width, $height)
    $g.Dispose()
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $b64 = [Convert]::ToBase64String($ms.ToArray())
    $ms.Dispose()
    return $b64
}

$useIcon = $false
if (Test-Path -LiteralPath $imagePath) {
    $sourceImage = [System.Drawing.Image]::FromFile($imagePath)
    try {
        New-IconFromImage -Source $sourceImage -Path $iconPath -Sizes @(16, 32, 48, 64, 128, 256)
        $splashB64 = New-SplashPngBase64 -Source $sourceImage -Width 240
        $useIcon = $true
    }
    finally { $sourceImage.Dispose() }

    $psText = [System.IO.File]::ReadAllText($staging)
    if ($psText -notmatch '@@BANNER_B64@@') { throw 'Placeholder @@BANNER_B64@@ introuvable.' }
    $psText = $psText.Replace('@@BANNER_B64@@', $splashB64)
    [System.IO.File]::WriteAllText($staging, $psText, $utf8Bom)
    Write-Host ('Visuel : ' + $imagePath + ' -> icone + splash')
}
else {
    Write-Host ('Pas de visuel (' + $imagePath + ' absent) : exe sans icone.') -ForegroundColor Yellow
}

# 3) Verification syntaxique avant compilation.
$tokens = $null
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($staging, [ref]$tokens, [ref]$errors)
if ($errors -and $errors.Count -gt 0) {
    $errors | ForEach-Object { Write-Host ('Ligne ' + $_.Extent.StartLineNumber + ' : ' + $_.Message) -ForegroundColor Red }
    throw 'Syntaxe PowerShell invalide.'
}

# 4) Compilation.
if (-not (Test-Path -LiteralPath $OutputDir)) { New-Item -ItemType Directory -Path $OutputDir | Out-Null }
$exePath = Join-Path $OutputDir 'VastGamingSetup.exe'
$tempExe = Join-Path $OutputDir 'VastGamingSetup.build.exe'
if (Test-Path -LiteralPath $tempExe) { Remove-Item -LiteralPath $tempExe -Force }

Import-Module $modulePath -Force
$compileArgs = @{
    inputFile  = $staging
    outputFile = $tempExe
    x64        = $true
    title      = 'Vast.ai Gaming Setup'
    description = 'Assistant pas a pas : VM Vast.ai + viewer web Selkies ou Sunshine/Moonlight'
    product    = 'Vast.ai Gaming Setup'
    version    = '1.0.0.0'
}
if ($useIcon) { $compileArgs['iconFile'] = $iconPath }
Invoke-PS2EXE @compileArgs

# 5) Remplacement. Si l exe tourne deja, Windows verrouille le fichier :
#    on garde alors une version .new.exe a renommer apres fermeture.
if (-not (Test-Path -LiteralPath $tempExe)) { throw 'Compilation ps2exe terminee sans fichier de sortie.' }
try {
    Move-Item -LiteralPath $tempExe -Destination $exePath -Force
}
catch {
    $altPath = Join-Path $OutputDir 'VastGamingSetup.new.exe'
    if (Test-Path -LiteralPath $altPath) { Remove-Item -LiteralPath $altPath -Force -ErrorAction SilentlyContinue }
    Move-Item -LiteralPath $tempExe -Destination $altPath -Force
    Write-Host ''
    Write-Host ('ATTENTION  ' + $exePath + ' est en cours d execution.') -ForegroundColor Yellow
    Write-Host ('           Nouvelle version : ' + $altPath) -ForegroundColor Yellow
    Write-Host '           Fermer l assistant, puis renommer .new.exe en .exe.' -ForegroundColor Yellow
    Write-Host '           (l ancien fichier se renomme/supprime aussi en .old)' -ForegroundColor Yellow
    $exePath = $altPath
}

$size = [math]::Round((Get-Item -LiteralPath $exePath).Length / 1KB, 0)
Write-Host ''
Write-Host ('OK  ' + $exePath + '  (' + $size + ' Ko)') -ForegroundColor Green
Write-Host '    Tester sans rien louer : .\dist\VastGamingSetup.exe -DryRun -Yes'
