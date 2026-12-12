<#
.SYNOPSIS
  Assistant pas a pas : loue une VM Vast.ai et la configure pour jouer
  (viewer web Selkies, et/ou Sunshine + Moonlight).

.DESCRIPTION
  Etapes : prerequis PC -> cle API Vast -> choix viewer -> choix offre GPU ->
  creation instance -> attente demarrage -> copie + execution du script de
  configuration dans la VM -> affichage des URLs -> arret/destruction.

.EXAMPLE
  VastGamingSetup.exe
  VastGamingSetup.exe -CheckOnly
  VastGamingSetup.exe -DryRun -OfferId 12345678 -Viewer selkies -Yes
#>
[CmdletBinding()]
param(
    [ValidateSet('', 'both', 'selkies', 'sunshine')]
    [string]$Viewer = '',
    [double]$MaxPrice = 0.50,
    [int]$DiskGb = 60,
    [string]$OfferId = '',
    [string]$TemplateHash = '',
    [string]$InstanceId = '',
    [switch]$DryRun,
    [switch]$CheckOnly,
    [switch]$Yes,
    [switch]$NoArt,
    [switch]$ShowSplash
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$script:DryRun = [bool]$DryRun
$script:AutoYes = [bool]$Yes
$script:NoArt = [bool]$NoArt
$script:ViewerMode = $Viewer
$script:VmIp = $null
$script:VmPort = $null
$script:VmUser = 'root'
$script:TemplateHash = $TemplateHash
$script:FallbackTemplateHash = 'bd5df81513efccd9b0751c72326acb9b'
$script:EmbeddedVmSetupB64 = '@@VM_SETUP_B64@@'
$script:BannerB64 = '@@BANNER_B64@@'
$script:ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else {
    try { Split-Path -Parent $MyInvocation.MyCommand.Path } catch { (Get-Location).Path }
}

# --------------------------------------------------------------------------
# UI
# --------------------------------------------------------------------------
function Write-Banner {
    Write-SplashArt
    Write-Host ''
    Write-Host '  ============================================================' -ForegroundColor Cyan
    Write-Host '   VAST.AI GAMING SETUP - configuration pas a pas' -ForegroundColor Cyan
    Write-Host '   Viewer web Selkies ou Sunshine/Moonlight, au choix' -ForegroundColor Cyan
    Write-Host '  ============================================================' -ForegroundColor Cyan
    if ($script:DryRun) { Write-Host '   MODE DRY-RUN : aucune commande payante ne sera lancee' -ForegroundColor Yellow }
}

# --------------------------------------------------------------------------
# Splash : visuel couleur du fond, rendu en demi-blocs ANSI 24 bits.
# --------------------------------------------------------------------------
function Enable-VirtualTerminal {
    try {
        if (-not ('VastConsoleMode' -as [type])) {
            Add-Type -Name 'VastConsoleMode' -Namespace 'Vast' -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)]
public static extern IntPtr GetStdHandle(int nStdHandle);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
'@
        }
        $handle = [Vast.VastConsoleMode]::GetStdHandle(-11)
        $mode = [uint32]0
        if ([Vast.VastConsoleMode]::GetConsoleMode($handle, [ref]$mode)) {
            return [Vast.VastConsoleMode]::SetConsoleMode($handle, ($mode -bor [uint32]4))
        }
    } catch { }
    return $false
}

function Get-ConsoleSize {
    $width = 100
    $height = 30
    try {
        $ui = $Host.UI.RawUI
        if ($ui -and $ui.WindowSize.Width -gt 10) { $width = $ui.WindowSize.Width }
        if ($ui -and $ui.WindowSize.Height -gt 5) { $height = $ui.WindowSize.Height }
    } catch { }
    try {
        if ($width -le 10) { $width = [Console]::WindowWidth }
        if ($height -le 5) { $height = [Console]::WindowHeight }
    } catch { }
    return [pscustomobject]@{ Width = [int]$width; Height = [int]$height }
}

function Get-AverageColor {
    param($Bitmap, [double]$X0, [double]$X1, [double]$Y0, [double]$Y1, [int]$Steps = 3)
    $r = 0.0; $g = 0.0; $b = 0.0; $n = 0
    for ($i = 0; $i -lt $Steps; $i++) {
        $px = [int][math]::Min($Bitmap.Width - 1, [math]::Floor($X0 + ($X1 - $X0) * ($i + 0.5) / $Steps))
        for ($j = 0; $j -lt $Steps; $j++) {
            $py = [int][math]::Min($Bitmap.Height - 1, [math]::Floor($Y0 + ($Y1 - $Y0) * ($j + 0.5) / $Steps))
            $c = $Bitmap.GetPixel($px, $py)
            $r += $c.R; $g += $c.G; $b += $c.B; $n++
        }
    }
    return [System.Drawing.Color]::FromArgb([int]($r / $n), [int]($g / $n), [int]($b / $n))
}

function Write-SplashArt {
    param([int]$Cols = 28, [switch]$Force)

    if ($script:NoArt) { return }
    if (-not $script:BannerB64 -or $script:BannerB64 -match '@@') { return }
    if (-not $Force -and [Console]::IsOutputRedirected) { return }

    try {
        if (-not ('System.Drawing.Bitmap' -as [type])) { Add-Type -AssemblyName System.Drawing }
        $bytes = [Convert]::FromBase64String($script:BannerB64)
        $stream = New-Object System.IO.MemoryStream(, $bytes)
        $bmp = [System.Drawing.Bitmap]::FromStream($stream)

        $console = Get-ConsoleSize
        $ratio = $bmp.Height / [double]$bmp.Width

        # Largeur : 30 colonnes par defaut, reduite pour tenir dans la fenetre.
        $maxRows = [math]::Max(6, $console.Height - 14)
        $maxCols = [math]::Max(10, $console.Width - 10)
        if ($Cols -gt $maxCols) { $Cols = $maxCols }
        $rows = [int][math]::Round($Cols * $ratio / 2.0)
        if ($rows -gt $maxRows) {
            $Cols = [int][math]::Max(10, [math]::Floor($maxRows * 2.0 / $ratio))
            $rows = [int][math]::Round($Cols * $ratio / 2.0)
        }
        if ($rows -lt 1) { $rows = 1 }

        $vt = Enable-VirtualTerminal
        $pad = 2
        $indent = ' ' * $pad
        $shades = ' .:-=+*#%@'
        $cellW = $bmp.Width / [double]$Cols
        $cellH = $bmp.Height / [double](2 * $rows)

        for ($row = 0; $row -lt $rows; $row++) {
            $sb = New-Object System.Text.StringBuilder
            [void]$sb.Append($indent)
            for ($col = 0; $col -lt $Cols; $col++) {
                $x0 = $col * $cellW
                $x1 = $x0 + $cellW
                $yTop = 2 * $row * $cellH
                $yBot = $yTop + $cellH
                $top = Get-AverageColor -Bitmap $bmp -X0 $x0 -X1 $x1 -Y0 $yTop -Y1 ($yTop + $cellH)
                $bot = Get-AverageColor -Bitmap $bmp -X0 $x0 -X1 $x1 -Y0 $yBot -Y1 ($yBot + $cellH)

                if ($vt) {
                    $topDark = ([math]::Max($top.R, [math]::Max($top.G, $top.B)) -lt 18)
                    $botDark = ([math]::Max($bot.R, [math]::Max($bot.G, $bot.B)) -lt 18)
                    if ($topDark -and $botDark) {
                        [void]$sb.Append(' ')
                    }
                    elseif ($topDark) {
                        # Seule la moitie basse est visible : bloc inferieur.
                        [void]$sb.Append(('{0}[38;2;{1};{2};{3}m{4}' -f [char]27, $bot.R, $bot.G, $bot.B, [char]0x2584))
                    }
                    elseif ($botDark) {
                        [void]$sb.Append(('{0}[38;2;{1};{2};{3}m{4}' -f [char]27, $top.R, $top.G, $top.B, [char]0x2580))
                    }
                    else {
                        [void]$sb.Append(('{0}[38;2;{1};{2};{3}m{0}[48;2;{4};{5};{6}m{7}' -f [char]27, $top.R, $top.G, $top.B, $bot.R, $bot.G, $bot.B, [char]0x2580))
                    }
                }
                else {
                    $lum = [int](0.2126 * $top.R + 0.7152 * $top.G + 0.0722 * $top.B)
                    $idx = [int][math]::Min($shades.Length - 1, [math]::Round($lum / 255 * ($shades.Length - 1)))
                    [void]$sb.Append($shades[$idx])
                }
            }
            if ($vt) { [void]$sb.Append(([char]27) + '[0m') }
            Write-Host $sb.ToString()
        }

        $bmp.Dispose()
        $stream.Dispose()
    }
    catch {
        # Un visuel ne doit jamais bloquer l assistant.
    }
}
function Write-Step {
    param([string]$Num, [string]$Title)
    Write-Host ''
    Write-Host ("[" + $Num + "] " + $Title) -ForegroundColor Cyan
}

function Write-Ok { param([string]$Message) Write-Host ("    OK   " + $Message) -ForegroundColor Green }
function Write-Warn2 { param([string]$Message) Write-Host ("    !!   " + $Message) -ForegroundColor Yellow }
function Write-Fail { param([string]$Message) Write-Host ("    XX   " + $Message) -ForegroundColor Red }
function Write-Info { param([string]$Message) Write-Host ("         " + $Message) -ForegroundColor DarkGray }

function Pause-Continue {
    param([string]$Message = 'Appuyer sur Entree pour continuer')
    if ($script:AutoYes -or $script:DryRun) { return }
    Read-Host $Message | Out-Null
}

function Confirm-Action {
    param([string]$Message)
    if ($script:DryRun) { Write-Info ("[dry-run] " + $Message + " -> OUI"); return $true }
    if ($script:AutoYes) { Write-Info ("[auto] " + $Message + " -> OUI"); return $true }
    do { $answer = Read-Host ($Message + ' [OUI/NON]') } while ($answer -notin @('OUI', 'NON'))
    return ($answer -eq 'OUI')
}

function Read-SecretText {
    param([string]$Prompt)
    $secure = Read-Host -Prompt $Prompt -AsSecureString
    if ($secure.Length -eq 0) { throw "$Prompt vide." }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { if ($bstr -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }; $secure.Dispose() }
}

function Read-Choice {
    param([string]$Prompt, [string[]]$Choices)
    do { $value = (Read-Host ($Prompt + ' [' + ($Choices -join '/') + ']')).Trim() }
    while ($Choices -notcontains $value)
    return $value
}

# --------------------------------------------------------------------------
# Execution commandes externes
# --------------------------------------------------------------------------
function Invoke-Cli {
    param(
        [Parameter(Mandatory = $true)][string]$Exe,
        [Parameter(Mandatory = $true)][string[]]$ArgList,
        [switch]$Quiet,
        [switch]$ReadOnly
    )
    $display = $Exe + ' ' + ($ArgList -join ' ')
    if ($script:DryRun -and -not $ReadOnly) {
        Write-Info ('[dry-run] ' + $display)
        return [pscustomobject]@{ Output = ''; Code = 0 }
    }
    if (-not $Quiet) { Write-Info ('> ' + $display) }
    $out = & $Exe @ArgList 2>&1
    $code = $LASTEXITCODE
    return [pscustomobject]@{ Output = ($out | Out-String); Code = $code }
}

function Test-CommandExists {
    param([string]$Name)
    return [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

function ConvertFrom-JsonArray {
    # PS 5.1 : ConvertFrom-Json renvoie un tableau comme UN seul objet.
    # Sans ce deballage, foreach ne voit qu un element (tableau imbrique).
    param([string]$Json)
    $value = $Json | ConvertFrom-Json
    if ($null -eq $value) { return @() }
    if ($value -is [System.Array]) { return $value }
    return @($value)
}

function Get-VmSetupScript {
    if ($script:EmbeddedVmSetupB64 -and $script:EmbeddedVmSetupB64 -notmatch '@@') {
        return [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($script:EmbeddedVmSetupB64))
    }
    $roots = @($script:ScriptRoot, (Split-Path -Parent $script:ScriptRoot), (Get-Location).Path)
    foreach ($root in $roots) {
        if (-not $root) { continue }
        $local = Join-Path $root 'sunshine-vast-vm-setup.sh'
        if (Test-Path -LiteralPath $local) {
            return ((Get-Content -LiteralPath $local -Raw) -replace "`r`n", "`n")
        }
    }
    throw 'Script VM introuvable (sunshine-vast-vm-setup.sh).'
}

# --------------------------------------------------------------------------
# [1] Prerequis PC
# --------------------------------------------------------------------------
function Step-Prerequisites {
    Write-Step '1/8' 'Prerequis du PC local'
    $missing = @()

    if (Test-CommandExists 'vastai') { Write-Ok 'vastai CLI present' } else { $missing += 'vastai' }
    if (Test-CommandExists 'ssh') { Write-Ok 'client OpenSSH present' } else { $missing += 'ssh' }
    if (Test-CommandExists 'scp') { Write-Ok 'scp present' } else { $missing += 'scp' }
    if (Test-CommandExists 'tailscale') { Write-Ok 'Tailscale present (optionnel)' } else { Write-Warn2 'Tailscale absent (optionnel : acces par IP publique Vast)' }

    if ($missing -contains 'ssh' -or $missing -contains 'scp') {
        Write-Fail 'OpenSSH Client manquant : Parametres Windows > Applications > Fonctionnalites > Client OpenSSH.'
        throw 'OpenSSH Client requis.'
    }

    if ($missing -contains 'vastai') {
        Write-Warn2 'vastai CLI manquant.'
        if (-not (Test-CommandExists 'python') -and -not (Test-CommandExists 'py')) {
            Write-Fail 'Python absent : installer Python puis relancer (pip install vastai).'
            throw 'Python requis pour installer vastai.'
        }
        if (Confirm-Action 'Installer vastai via pip ?') {
            $pipArgs = @('-m', 'pip', 'install', '--user', 'vastai')
            $python = if (Test-CommandExists 'python') { 'python' } else { 'py' }
            $result = Invoke-Cli -Exe $python -ArgList $pipArgs
            if ($result.Code -ne 0) { throw 'pip install vastai a echoue.' }
            Write-Ok 'vastai installe (relancer le terminal si la commande reste introuvable).'
        }
        else { throw 'vastai est requis.' }
    }

    if ($script:TemplateHash -eq '') {
        $script:TemplateHash = Resolve-TemplateHash
    }
}

function Resolve-TemplateHash {
    if ($script:TemplateHash -ne '') { return $script:TemplateHash }
    try {
        $result = Invoke-Cli -Exe 'vastai' -ArgList @('search', 'templates', 'image==vastai/kvm', '--raw') -Quiet -ReadOnly
        if ($result.Code -eq 0 -and $result.Output.Trim() -ne '') {
            $templates = ConvertFrom-JsonArray -Json $result.Output

            # Priorite : Ubuntu 22.04 VM (celle validee), puis Ubuntu Desktop (VM),
            # avec GPU visible (gpu_display_active) et verification Vast.ai.
            $scored = foreach ($template in $templates) {
                $extra = [string]$template.extra_filters
                if ($extra -notmatch 'vms_enabled') { continue }
                $score = 0
                if ([string]$template.name -eq 'Ubuntu 22.04 VM') { $score += 100 }
                elseif ([string]$template.name -eq 'Ubuntu Desktop (VM)') { $score += 50 }
                elseif ([string]$template.name -match '(?i)desktop') { $score += 20 }
                if ($extra -match 'gpu_display_active') { $score += 10 }
                if ($extra -match '"verified"') { $score += 5 }
                if ($score -le 0) { continue }
                [pscustomobject]@{ Hash = [string]$template.hash_id; Name = [string]$template.name; Score = $score }
            }

            $best = $scored | Sort-Object Score -Descending | Select-Object -First 1
            if ($best -and $best.Hash) {
                Write-Ok ('Template VM : ' + $best.Name + ' (' + $best.Hash + ')')
                return $best.Hash
            }
        }
    }
    catch { Write-Warn2 ('Recherche template impossible : ' + $_.Exception.Message) }
    Write-Warn2 'Template VM non trouve via CLI : hash de secours utilise (peut etre obsolete).'
    return $script:FallbackTemplateHash
}

# --------------------------------------------------------------------------
# [2] Cle API
# --------------------------------------------------------------------------
function Step-ApiKey {
    Write-Step '2/8' 'Cle API Vast.ai'

    if ($script:DryRun) {
        if ($env:VAST_API_KEY) { Write-Ok 'VAST_API_KEY presente dans la session' }
        else { Write-Info '[dry-run] aucune cle demandee' }
        return
    }

    if ($env:VAST_API_KEY) { Write-Ok 'VAST_API_KEY deja definie dans la session' }
    else {
        Write-Info 'cloud.vast.ai > Account > API Keys. La cle n est ni affichee ni ecrite sur disque.'
        $key = Read-SecretText 'Coller la cle API Vast.ai'
        $env:VAST_API_KEY = $key
        Write-Ok 'Cle chargee en memoire pour cette session seulement'
    }

    $result = Invoke-Cli -Exe 'vastai' -ArgList @('show', 'instances', '-q') -Quiet
    if ($result.Code -ne 0) { throw ('Cle API refusee ou reseau indisponible : ' + $result.Output.Trim()) }
    Write-Ok 'Connexion Vast.ai OK'

    $ids = @($result.Output -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' })
    Write-Ok ('Instances actives : ' + $ids.Count)
    if ($ids.Count -gt 0) {
        Write-Warn2 'Des instances existent deja : verifier le cout avant d en creer une autre.'
    }
}

# --------------------------------------------------------------------------
# [3] Mode viewer
# --------------------------------------------------------------------------
function Step-Viewer {
    Write-Step '3/8' 'Mode de streaming'
    if ($script:ViewerMode -ne '') { Write-Ok ('VIEWER=' + $script:ViewerMode); return }
    if ($script:AutoYes -or $script:DryRun) { $script:ViewerMode = 'both'; Write-Ok 'VIEWER=both (defaut)'; return }

    Write-Host '    1) Selkies WebRTC : navigateur, image + son, rien a installer (recommande)'
    Write-Host '    2) Sunshine + Moonlight : client Moonlight, plus de reglages'
    Write-Host '    3) Les deux'
    $choice = Read-Choice 'Choix' @('1', '2', '3')
    $script:ViewerMode = if ($choice -eq '1') { 'selkies' } elseif ($choice -eq '2') { 'sunshine' } else { 'both' }
    Write-Ok ('VIEWER=' + $script:ViewerMode)
}

# --------------------------------------------------------------------------
# [4] Offre GPU
# --------------------------------------------------------------------------
function Get-Offers {
    $query = 'vms_enabled==True num_gpus==1 verified==True rentable==True ' +
             ('dph_total<={0} disk_space>={1}' -f $MaxPrice.ToString([cultureinfo]::InvariantCulture), $DiskGb)
    $result = Invoke-Cli -Exe 'vastai' -ArgList @('search', 'offers', $query, '--raw') -Quiet
    if ($result.Code -ne 0) { throw ('Recherche offres echouee : ' + $result.Output.Trim()) }
    $offers = ConvertFrom-JsonArray -Json $result.Output
    return @($offers | Sort-Object { [double]$_.dph_total } | Select-Object -First 10)
}

function Step-Offer {
    Write-Step '4/8' 'Choix de l offre GPU'

    if ($OfferId -ne '') { Write-Ok ('Offre imposee : ' + $OfferId); return }

    if ($script:DryRun) { Write-Info '[dry-run] recherche d offres ignoree (utiliser -OfferId pour tester)'; $script:OfferId = '<OFFRE_CHOISIE>'; return }

    Write-Info ('Filtres : VM vms_enabled, 1 GPU, verifie, <= ' + $MaxPrice + ' $/h, disque >= ' + $DiskGb + ' Go')
    $offers = Get-Offers
    if ($offers.Count -eq 0) { throw 'Aucune offre VM sous ce prix. Relancer avec -MaxPrice plus haut.' }

    $index = 1
    foreach ($offer in $offers) {
        $vram = [math]::Round(([double]$offer.gpu_ram / 1024), 1)
        $price = ([double]$offer.dph_total).ToString('0.000', [cultureinfo]::InvariantCulture)
        $disk = [math]::Round([double]$offer.disk_space, 0)
        Write-Host ('    {0}) ID={1} {2} {3} Go disque={4} Go {5} $/h ({6})' -f `
            $index, $offer.id, $offer.gpu_name, $vram, $disk, $price, $offer.geolocation)
        $index++
    }

    $pick = Read-Choice 'Numero d offre' @(1..$offers.Count | ForEach-Object { [string]$_ })
    $offer = $offers[[int]$pick - 1]
    Write-Ok ('Offre choisie : ID=' + $offer.id + ' ' + $offer.gpu_name + ' ' + $offer.dph_total + ' $/h')
    $script:OfferId = [string]$offer.id
    $script:SelectedOffer = $offer
}

# --------------------------------------------------------------------------
# [5] Creation instance
# --------------------------------------------------------------------------
function Step-Create {
    Write-Step '5/8' 'Creation de l instance'

    if ($script:TemplateHash -eq '') { $script:TemplateHash = $script:FallbackTemplateHash }

    Write-Info ('Template VM : ' + $script:TemplateHash)
    Write-Info ('Disque : ' + $DiskGb + ' Go | VIEWER=' + $script:ViewerMode)
    if (-not (Confirm-Action 'Creer l instance (facturation a l heure) ?')) { throw 'Creation annulee par l utilisateur.' }

    if ($script:DryRun) {
        $script:InstanceId = '<INSTANCE_ID>'
        Write-Ok 'Instance simulee (dry-run) : ID=<INSTANCE_ID>'
        return
    }

    $createArgs = @('create', 'instance', $script:OfferId, '--template_hash', $script:TemplateHash,
                    '--disk', [string]$DiskGb, '--ssh', '--raw')
    $result = Invoke-Cli -Exe 'vastai' -ArgList $createArgs
    if ($result.Code -ne 0) { throw ('Creation echouee : ' + $result.Output.Trim()) }

    $contract = $null
    try {
        $json = $result.Output | ConvertFrom-Json
        if ($json.PSObject.Properties.Name -contains 'new_contract') { $contract = [string]$json.new_contract }
        elseif ($json.PSObject.Properties.Name -contains 'id') { $contract = [string]$json.id }
    }
    catch { }

    if (-not $contract) {
        $instances = Get-Instances
        $latest = $instances | Sort-Object id -Descending | Select-Object -First 1
        if ($latest) { $contract = [string]$latest.id }
    }
    if (-not $contract) { throw 'ID instance introuvable apres creation.' }

    $script:InstanceId = $contract
    Write-Ok ('Instance creee : ID=' + $contract)
    Write-Info 'Suivi du demarrage : https://cloud.vast.ai/instances/ (statut loading -> running)'
}

function Get-Instances {
    $result = Invoke-Cli -Exe 'vastai' -ArgList @('show', 'instances', '--raw') -Quiet
    if ($result.Code -ne 0) { throw ('vastai show instances echoue : ' + $result.Output.Trim()) }
    return @(ConvertFrom-JsonArray -Json $result.Output)
}

function Get-Instance {
    param([string]$Id)
    $all = Get-Instances
    return $all | Where-Object { [string]$_.id -eq $Id } | Select-Object -First 1
}

# --------------------------------------------------------------------------
# [6] Attente + acces SSH
# --------------------------------------------------------------------------
function Step-WaitSsh {
    Write-Step '6/8' 'Demarrage de la VM et acces SSH'

    if ($script:DryRun) {
        $script:VmIp = '<IP_VM>'; $script:VmPort = '22'
        Write-Info '[dry-run] attente demarrage ignoree'
        return
    }

    $started = Get-Date
    $nextPrompt = 1200
    $status = 'unknown'

    while ($true) {
        $instance = Get-Instance -Id $script:InstanceId
        $status = if ($instance -and $instance.actual_status) { [string]$instance.actual_status } else { 'pas encore visible' }
        $detail = if ($instance -and $instance.status_msg) { [string]$instance.status_msg } else { '' }
        $elapsed = [int]((Get-Date) - $started).TotalSeconds
        $elapsedText = [int][math]::Floor($elapsed / 60).ToString() + ' min ' + ($elapsed % 60).ToString('00') + ' s'
        if ($detail) { Write-Info ('statut : ' + $status + '  (' + $elapsedText + ') - ' + $detail) }
        else { Write-Info ('statut : ' + $status + '  (' + $elapsedText + ')') }

        if ($status -eq 'running') { break }

        if ($elapsed -ge $nextPrompt) {
            $minutes = [int]($nextPrompt / 60)
            if ($script:AutoYes) {
                throw ('VM pas demarree apres ' + $minutes + ' min (statut : ' + $status + '). L instance existe : relancer avec -InstanceId ' + $script:InstanceId)
            }
            if (-not (Confirm-Action ("Toujours '" + $status + "' apres " + $minutes + ' min. Attendre encore 10 min ?'))) {
                throw ('Attente arretee. L instance existe deja : relancer avec -InstanceId ' + $script:InstanceId)
            }
            $nextPrompt += 600
        }

        Start-Sleep -Seconds 10
    }
    Write-Ok 'VM running'

    $sshUrl = ''
    $result = Invoke-Cli -Exe 'vastai' -ArgList @('ssh-url', $script:InstanceId) -Quiet
    if ($result.Code -eq 0) { $sshUrl = $result.Output.Trim() }

    if ($sshUrl -match '^ssh://(?<user>[^@]+)@(?<host>[^:]+):(?<port>\d+)') {
        $script:VmUser = $Matches['user']
        $script:VmIp = $Matches['host']
        $script:VmPort = $Matches['port']
    }
    elseif ($instance -and $instance.public_ipaddr) {
        $script:VmIp = [string]$instance.public_ipaddr
        $ports = $instance.ports
        if ($ports -and $ports.PSObject.Properties.Name -contains '22/tcp') {
            $script:VmPort = [string]($ports.'22/tcp'[0].HostPort)
        }
    }

    if (-not $script:VmIp -or -not $script:VmPort) { throw 'Acces SSH introuvable (vastai ssh-url vide).' }
    Write-Ok ('SSH : ' + $script:VmUser + '@' + $script:VmIp + ':' + $script:VmPort)
    Write-Info 'Astuce : vastai ssh-url ' + $script:InstanceId
}

function Get-SshArgs {
    param([string]$RemoteCommand)
    return @('-p', $script:VmPort, '-o', 'StrictHostKeyChecking=accept-new',
             '-o', ('UserKnownHostsFile=' + (Join-Path $env:USERPROFILE '.ssh\known_hosts')),
             ($script:VmUser + '@' + $script:VmIp), $RemoteCommand)
}

# --------------------------------------------------------------------------
# [7] Configuration dans la VM
# --------------------------------------------------------------------------
function Step-SetupVm {
    Write-Step '7/8' 'Configuration dans la VM'

    $script:VmSetupSh = Get-VmSetupScript
    if (-not $script:VmSetupSh) { throw 'Script VM vide.' }

    $temp = Join-Path ([System.IO.Path]::GetTempPath()) 'sunshine-vast-vm-setup.sh'
    [System.IO.File]::WriteAllText($temp, ($script:VmSetupSh -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
    Write-Ok ('Script VM prepare : ' + $temp)

    $confirmMessage = if ($script:ViewerMode -eq 'selkies') {
        'Verifier les viewers web dans la VM (aucune installation) ?'
    } else {
        'Copier et executer le script dans la VM (apt, Xorg, Sunshine) ?'
    }
    if (-not (Confirm-Action $confirmMessage)) { throw 'Configuration VM annulee.' }

    $scpArgs = @('-P', $script:VmPort, '-o', 'StrictHostKeyChecking=accept-new',
                 '-o', ('UserKnownHostsFile=' + (Join-Path $env:USERPROFILE '.ssh\known_hosts')),
                 $temp, ($script:VmUser + '@' + $script:VmIp + ':/root/sunshine-vast-vm-setup.sh'))
    $scpDisplay = 'scp ' + ($scpArgs -join ' ')
    if ($script:DryRun) { Write-Info ('[dry-run] ' + $scpDisplay) }
    else {
        Write-Info ('> ' + $scpDisplay)
        & scp @scpArgs
        if ($LASTEXITCODE -ne 0) { throw 'Copie scp echouee.' }
        Write-Ok 'Script copie dans la VM'
    }

    $remote = 'chmod +x /root/sunshine-vast-vm-setup.sh && SKIP_MOONLIGHT_PROMPT=1 VIEWER=' + $script:ViewerMode + ' bash /root/sunshine-vast-vm-setup.sh < /dev/null'
    $sshArgs = Get-SshArgs -RemoteCommand $remote
    if ($script:DryRun) { Write-Info ('[dry-run] ssh ' + ($sshArgs -join ' ')) }
    else {
        Write-Info ('> ssh ' + ($sshArgs -join ' '))
        & ssh @sshArgs
        if ($LASTEXITCODE -ne 0) { Write-Warn2 ('Script VM termine avec code ' + $LASTEXITCODE + ' (verifier la sortie ci-dessus).') }
        else { Write-Ok 'Configuration VM terminee' }
    }
}

# --------------------------------------------------------------------------
# [8] Resultat
# --------------------------------------------------------------------------
function Step-Summary {
    Write-Step '8/8' 'Acces au bureau distant'

    $urls = @{}
    if (-not $script:DryRun) {
        $remote = 'VIEWER_CHECK_ONLY=1 SHOW_PORTAL_TOKEN=1 bash /root/sunshine-vast-vm-setup.sh < /dev/null'
        $sshArgs = Get-SshArgs -RemoteCommand $remote
        Write-Info ('> ssh ' + ($sshArgs -join ' '))
        $output = & ssh @sshArgs 2>&1
        foreach ($line in @($output)) {
            if ($line -match '^(INSTANCE_PORTAL_URL|SELKIES_URL|NOVNC_URL|SUNSHINE_URL)=(.+)$') {
                $urls[$Matches[1]] = $Matches[2].Trim()
            }
        }
    }
    else { Write-Info '[dry-run] detection des URLs ignoree' }

    if ($urls.Count -eq 0) {
        Write-Warn2 'URLs non detectees automatiquement.'
        Write-Info ('Portail Vast : https://cloud.vast.ai/instances/ (bouton Open) ; instance ' + $script:InstanceId)
    }
    else {
        foreach ($key in @('INSTANCE_PORTAL_URL', 'SELKIES_URL', 'NOVNC_URL', 'SUNSHINE_URL')) {
            if ($urls.ContainsKey($key)) {
                Write-Host ''
                Write-Host ('    ' + $key) -ForegroundColor Green
                Write-Host ('    ' + $urls[$key]) -ForegroundColor White
            }
        }
        Write-Host ''
        Write-Info 'Ouvrir INSTANCE_PORTAL_URL > Applications > Launch Application (Selkies WebRTC).'
        Write-Info 'Selkies : image + son du bureau PipeWire (uid 1000).'
    }

    Write-Host ''
    Write-Host ('    Instance : ' + $script:InstanceId) -ForegroundColor Cyan
    Write-Host ('    Arreter : vastai stop instance ' + $script:InstanceId) -ForegroundColor Cyan
    Write-Host ('    Detruire : vastai destroy instance ' + $script:InstanceId) -ForegroundColor Cyan
    Write-Host '    Le stockage reste facture quand l instance est arretee.' -ForegroundColor Yellow

    if ($script:DryRun -or $script:AutoYes) { return }
    if (Confirm-Action 'Arreter l instance maintenant (stop, non destructif) ?') {
        $result = Invoke-Cli -Exe 'vastai' -ArgList @('stop', 'instance', $script:InstanceId)
        if ($result.Code -eq 0) { Write-Ok 'Instance arretee' } else { Write-Warn2 'Stop echoue : voir la console Vast.ai' }
    }
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
try {
    if ($ShowSplash) {
        Write-SplashArt -Force
        Write-Host ''
        Write-Host '  (test du visuel : -NoArt desactive le splash)' -ForegroundColor DarkGray
        exit 0
    }

    Write-Banner

    if ($CheckOnly) {
        Step-Prerequisites
        Write-Host ''
        Write-Ok 'Verifications terminees.'
        exit 0
    }

    Step-Prerequisites
    Step-ApiKey
    Step-Viewer

    if ($InstanceId -ne '') {
        Write-Step '4-5/8' 'Instance existante'
        $script:InstanceId = $InstanceId
        Write-Ok ('Reprise sur l instance ' + $InstanceId + ' (aucune location)')
        Write-Info ('Verifier le statut : https://cloud.vast.ai/instances/')
    }
    else {
        Step-Offer
        Step-Create
    }

    Step-WaitSsh
    Step-SetupVm
    Step-Summary

    Write-Host ''
    Write-Ok 'Termine.'
    Pause-Continue
    exit 0
}
catch {
    Write-Host ''
    Write-Fail $_.Exception.Message
    if ($script:InstanceId) {
        Write-Host ''
        Write-Warn2 ('Instance creee mais configuration incomplete : ' + $script:InstanceId)
        Write-Info ('Arreter : vastai stop instance ' + $script:InstanceId)
        Write-Info ('Detruire : vastai destroy instance ' + $script:InstanceId)
    }
    if (-not $script:AutoYes -and -not $script:DryRun) { Read-Host 'Entree pour fermer' | Out-Null }
    exit 1
}
