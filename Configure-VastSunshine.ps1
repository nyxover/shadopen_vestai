[CmdletBinding()]
param(
    [string]$RcloneConfigPath,
    [switch]$SkipRclone,
    [switch]$SkipStorage,
    [switch]$CheckOnly,
    [switch]$FillMissing,
    [string]$Mode
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:DefaultCloudGamingImage = 'ghcr.io/randbendhum/cloud-gaming-vm:latest'
$script:FallbackSunshineImage = 'ghcr.io/games-on-whales/sunshine:edge'

# Prepare la session PowerShell actuelle. Aucun secret n'est ecrit dans ce fichier,
# affiche a l'ecran, ou passe sur une ligne de commande. Aucune instance n'est creee.

function Test-ValuePresent {
    param([string]$Name)
    $value = [Environment]::GetEnvironmentVariable($Name)
    return -not [string]::IsNullOrWhiteSpace($value)
}

function Write-Presence {
    param([string]$Name)
    if (Test-ValuePresent $Name) { Write-Output "$Name=OK" } else { Write-Output "$Name=UNSET" }
}

function Reject-Placeholder {
    param([string]$Name, [string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { throw "$Name est vide." }
    if ($Value.Trim() -eq '...' -or $Value.Trim() -match '^<.*>$') {
        throw "$Name contient un placeholder ; indique une vraie valeur hors chat."
    }
}

function Read-RequiredSecret {
    param([Parameter(Mandatory = $true)][string]$Name)
    $secure = Read-Host -Prompt $Name -AsSecureString
    if ($secure.Length -eq 0) { throw "$Name est vide." }

    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        Reject-Placeholder -Name $Name -Value $plain
        return $plain
    }
    finally {
        if ($bstr -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
        $secure.Dispose()
    }
}

function Read-OptionalSecret {
    param([Parameter(Mandatory = $true)][string]$Name)
    $secure = Read-Host -Prompt $Name -AsSecureString
    if ($secure.Length -eq 0) { return '' }

    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        if (-not [string]::IsNullOrWhiteSpace($plain)) { Reject-Placeholder -Name $Name -Value $plain }
        return $plain
    }
    finally {
        if ($bstr -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
        $secure.Dispose()
    }
}

function Read-RequiredText {
    param([Parameter(Mandatory = $true)][string]$Name)
    $value = Read-Host -Prompt $Name
    Reject-Placeholder -Name $Name -Value $value
    return $value.Trim()
}

function Read-Choice {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string[]]$Choices
    )
    do {
        $value = Read-Host -Prompt ($Name + ' [' + ($Choices -join ' | ') + ']')
        $value = $value.Trim()
    } while ([string]::IsNullOrWhiteSpace($value) -or $Choices -notcontains $value)
    return @($Choices | Where-Object { $_ -eq $value } | Select-Object -First 1)[0]
}

function Write-SecretSources {
    Write-Output ''
    Write-Output '==================== SOURCES / URLS ===================='
    Write-Output 'VAST_API_KEY: https://cloud.vast.ai/ -> Account -> API Keys ; alternative console https://console.vast.ai/ . Ne pas coller dans le chat.'
    Write-Output 'TAILSCALE_AUTH_KEY: https://login.tailscale.com/admin/settings/keys -> Generate auth key... . Reusable + Ephemeral si tests ephemeres. Ne pas afficher la cle.'
    Write-Output 'RCLONE_CONFIG_B64: pas de URL secrete unique ; fichier %APPDATA%\rclone\rclone.conf ; `rclone config`. Base64 genere en memoire depuis rclone.conf.'
    Write-Output 'RCLONE_CONFIG_PATH: chemin local vers rclone.conf ; souvent %APPDATA%\rclone\rclone.conf ; ou laisser detection.'
    Write-Output 'Rclone Google Drive OAuth: https://console.cloud.google.com/apis/credentials + Google Drive API ; OAuth Client type Desktop ; Client ID + Client Secret ; `rclone config`.'
    Write-Output 'Rclone S3: identifiants S3 provider + bucket ; console provider S3, pas Tailscale.'
    Write-Output 'Rclone cloud: identifiants cloud provider ; `rclone config` ; `rclone listremotes`.'
    Write-Output 'RCLONE_REMOTE: `rclone listremotes` ; format remote:chemin ; defaut gdrive:cloud-gaming.'
    Write-Output 'SUNSHINE_USER / SUNSHINE_PASS: pas de URL provider ; choisir identifiants admin forts. Sunshine web https://<tailscale-ip>:47990 ; PIN Moonlight Sunshine separe.'
    Write-Output 'CONTAINER_API_KEY / CONTAINER_ID: instance Vast https://console.vast.ai/instances/ ; injectes par Vast ou renvoyes a la creation ; ne pas afficher.'
    Write-Output 'CONTAINER_ID: ID instance Vast `new_contract` / instance ID ; `vastai show instances`.'
    Write-Output 'DOCKER_IMAGE: auto ; original cloud-gaming-vm ; fallback Option B Games-on-Whales/Sunshine ; secrets hors chat.'
}

function Get-VastCreateHelpText {
    if (-not (Get-Command vastai -ErrorAction SilentlyContinue)) { return '' }
    try {
        $output = & vastai create instance --help 2>$null
        return ($output | Out-String)
    }
    catch { return '' }
}

function Test-VastaiCreateOption {
    param([Parameter(Mandatory = $true)][string]$OptionName)
    $helpText = Get-VastCreateHelpText
    if ([string]::IsNullOrWhiteSpace($helpText)) { return $false }
    return $helpText -match [regex]::Escape($OptionName)
}

function Test-VastaiCanInjectContainerPrerequisites {
    $hasCapabilityInjection = (Test-VastaiCreateOption '--cap-add') -or (Test-VastaiCreateOption '--privileged')
    $hasDeviceInjection = Test-VastaiCreateOption '--device'
    $hasOnstart = (Test-VastaiCreateOption '--onstart') -or (Test-VastaiCreateOption '--onstart-cmd')
    # GPU passthrough est souvent fourni par l'offre Vast.ai elle-meme.
    # On verifie ici si la CLI peut au minimum injecter caps + /dev/net/tun + onstart.
    return ($hasCapabilityInjection -and $hasDeviceInjection -and $hasOnstart)
}

function Resolve-CloudGamingImage {
    param([string]$CurrentImage = '')

    if (Test-ValuePresent 'CLOUD_GAMING_KEEP_ORIGINAL_IMAGE') {
        $keepOriginal = [Environment]::GetEnvironmentVariable('CLOUD_GAMING_KEEP_ORIGINAL_IMAGE')
        if ($keepOriginal -eq '1' -or $keepOriginal -eq 'OK') { return $script:DefaultCloudGamingImage }
    }

    if (-not [string]::IsNullOrWhiteSpace($CurrentImage) -and $CurrentImage -ne $script:DefaultCloudGamingImage) {
        return $CurrentImage
    }

    if (Test-VastaiCanInjectContainerPrerequisites) { return $script:DefaultCloudGamingImage }
    return $script:FallbackSunshineImage
}

function Set-CloudGamingImage {
    $currentImage = if (Test-ValuePresent 'DOCKER_IMAGE') { [Environment]::GetEnvironmentVariable('DOCKER_IMAGE') } else { '' }
    $resolvedImage = Resolve-CloudGamingImage -CurrentImage $currentImage
    $env:DOCKER_IMAGE = $resolvedImage
    return $resolvedImage
}

function New-VastCreateInstanceCommand {
    param(
        [string]$OfferId = '<ID_RESCANNE>',
        [string]$Image = ''
    )

    if ([string]::IsNullOrWhiteSpace($Image)) { $Image = Resolve-CloudGamingImage }
    if ([string]::IsNullOrWhiteSpace($OfferId)) { $OfferId = '<ID_RESCANNE>' }
    $offerArgument = "'" + $OfferId.Replace("'", "''") + "'"

    $parts = @(
        'vastai create instance', $offerArgument,
        '--image', $Image,
        '--disk', '60',
        '--ssh',
        '--env "-e TAILSCALE_AUTH_KEY=$env:TAILSCALE_AUTH_KEY"',
        '--env "-e SUNSHINE_USER=$env:SUNSHINE_USER"',
        '--env "-e SUNSHINE_PASS=$env:SUNSHINE_PASS"',
        '--env "-e SETUP_MODE=1"',
        '--env "-e AUTO_RUN_ONSTART=0"',
        '--env "-e NVIDIA_VISIBLE_DEVICES=all"',
        '--env "-e NVIDIA_DRIVER_CAPABILITIES=all"',
        '--env "-e DISPLAY=:0"'
    )
    return ($parts -join ' ')
}

function Show-CloudGamingImageChecks {
    Write-Output '-------------------- CONTENEUR / IMAGE --------------------'

    $currentImage = if (Test-ValuePresent 'DOCKER_IMAGE') { [Environment]::GetEnvironmentVariable('DOCKER_IMAGE') } else { '' }
    $resolvedImage = Resolve-CloudGamingImage -CurrentImage $currentImage

    Write-Output ("DOCKER_IMAGE_RESOLVED=" + $resolvedImage)
    Write-Output ("OriginalImage=" + $script:DefaultCloudGamingImage)
    Write-Output ("OptionB_FallbackImage=" + $script:FallbackSunshineImage)

    if ($resolvedImage -eq $script:FallbackSunshineImage) {
        Write-Output 'ImageCheck=OPTION_B ; image Sunshine headless/Xvfb/NVIDIA prete recherchee.'
    }
    elseif ($resolvedImage -eq $script:DefaultCloudGamingImage) {
        Write-Output 'ImageCheck=ORIGINAL ; prerequis conteneur doivent etre verifies dans instance.'
    }
    else {
        Write-Output 'ImageCheck=CUSTOM ; image custom ; verifier Sunshine + Xvfb + NVIDIA + privileges.'
    }

    if (Test-VastaiCreateOption '--env') { Write-Output 'VastCLI_Env=OK' } else { Write-Output 'VastCLI_Env=UNSET' }
    if (Test-VastaiCreateOption '--onstart-cmd') { Write-Output 'VastCLI_OnstartCmd=OK' } else { Write-Output 'VastCLI_OnstartCmd=UNSET' }
    if (Test-VastaiCreateOption '--cap-add') { Write-Output 'VastCLI_CapAdd=OK' } else { Write-Output 'VastCLI_CapAdd=UNSET' }
    if (Test-VastaiCreateOption '--privileged') { Write-Output 'VastCLI_Privileged=OK' } else { Write-Output 'VastCLI_Privileged=UNSET' }
    if (Test-VastaiCreateOption '--device') { Write-Output 'VastCLI_Device=OK' } else { Write-Output 'VastCLI_Device=UNSET' }
    if (Test-VastaiCreateOption '--gpus') { Write-Output 'VastCLI_Gpus=OK' } else { Write-Output 'VastCLI_Gpus=UNSET' }
    if (Test-VastaiCreateOption '--template_hash') { Write-Output 'VastCLI_TemplateHash=OK' } else { Write-Output 'VastCLI_TemplateHash=UNSET' }

    Write-Output 'Requis conteneur: GPU passthrough /dev/nvidia* ; NVIDIA_VISIBLE_DEVICES=all ; NVIDIA_DRIVER_CAPABILITIES=all.'
    Write-Output 'Requis conteneur: Xvfb + DISPLAY=:0 ou image Sunshine headless deja prete.'
    Write-Output 'Requis conteneur: CAP_SYS_ADMIN + CAP_NET_ADMIN.'
    Write-Output 'Requis conteneur: /dev/net/tun pour Tailscale userspace OU tailscaled kernel TUN.'
    Write-Output 'Si privileges impossibles via CLI Vast.ai, Option B image ready + template Vast avec privileges ou autre instance.'
    Write-Output ''
    Write-Output '[TEST DANS CONTENEUR]'
    Write-Output '  command -v Xvfb >/dev/null 2>&1 && echo Xvfb=OK || echo Xvfb=UNSET'
    Write-Output '  test -n "$DISPLAY" && echo DISPLAY=OK || echo DISPLAY=UNSET'
    Write-Output '  test -w /dev/net/tun && echo TUN=OK || echo TUN=UNSET'
    Write-Output '  ls /dev/nvidia* >/dev/null 2>&1 && echo NVIDIA=OK || echo NVIDIA=UNSET'
    Write-Output '  capsh --print 2>/dev/null | grep -Ei "cap_sys_admin|cap_net_admin" || echo CAPS=UNSET'
}

function Test-VastLogin {
    if (-not (Get-Command vastai -ErrorAction SilentlyContinue)) { return $false }
    try {
        & vastai show instances -q *>$null
        return ($LASTEXITCODE -eq 0)
    }
    catch { return $false }
}

function Test-TailscaleConnected {
    $tailscale = Find-Tailscale
    if (-not $tailscale) { return $false }
    try {
        & $tailscale status *>$null
        return ($LASTEXITCODE -eq 0)
    }
    catch { return $false }
}

function Connect-Tailscale {
    $tailscale = Find-Tailscale
    if (-not $tailscale) { return }
    if (-not (Test-ValuePresent 'TAILSCALE_AUTH_KEY')) { return }
    try {
        & $tailscale up --authkey=$env:TAILSCALE_AUTH_KEY --accept-routes=false *>$null
    }
    catch { Write-Output 'TailscaleConnected=UNSET ; erreur auth masquee.' }
}

function Test-StorageReady {
    $protocolOk = @('SMB','NFS','SSHFS','Rclone','cloud','copy') -contains $env:STORAGE_PROTOCOL
    $modeOk = @('read-only','read-write') -contains $env:STORAGE_MODE
    $otherPcReady = $env:STORAGE_OTHER_PC_READY -eq 'OK'
    return ($protocolOk -and (Test-ValuePresent 'STORAGE_FOLDER') -and $modeOk -and $otherPcReady)
}

function Set-RcloneConfigFromFile {
    param([string]$Path)
    Reject-Placeholder -Name 'RcloneConfigPath' -Value $Path
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Fichier introuvable : $Path" }
    $resolved = (Resolve-Path -LiteralPath $Path).ProviderPath
    $env:RCLONE_CONFIG_PATH = $resolved
    $bytes = [System.IO.File]::ReadAllBytes($resolved)
    if ($bytes.Length -eq 0) { throw 'rclone.conf est vide.' }
    try { $env:RCLONE_CONFIG_B64 = [Convert]::ToBase64String($bytes) }
    finally { [Array]::Clear($bytes, 0, $bytes.Length) }
}

function Show-ModeChoice {
    Write-Output ''
    Write-Output '==================== CHOIX MODE ===================='
    Write-Output '[1] FULL RUN'
    Write-Output '    Sunshine + Moonlight + Tailscale + stockage + Rclone + secrets'
    Write-Output '    + `SETUP_MODE=1` + confirmation ID + auto-destroy'
    Write-Output '[2] TEST REDUIT'
    Write-Output '    Sunshine-core + H264 NVENC + Xorg + NVIDIA'
    Write-Output '    `AUTO_RUN_ONSTART=0`, `cap=0.50`, `disk=60`, matching offre'
    Write-Output ''
    Write-Output 'Parametre : -Mode 1 | -Mode 2'
    Write-Output 'Reporter   : -SkipRclone  | -SkipStorage'
    Write-Output '===================================================='
}

function Write-UnsetRemediation {
    Write-Output ''
    Write-Output '==================== DEBUG UNSET ===================='

    if (-not (Test-ValuePresent 'VAST_API_KEY') -or -not (Test-VastLogin)) {
        Write-Output 'VAST_API_KEY/VAST_LOGIN=UNSET'
        Write-Output 'Vast key URL: https://cloud.vast.ai/ -> Account -> API Keys ; alternative https://console.vast.ai/'
        Write-Output 'Set $env:VAST_API_KEY hors chat ; `vastai show instances -q` pour re-test.'
    }

    if (-not (Test-ValuePresent 'TAILSCALE_AUTH_KEY')) {
        Write-Output 'TAILSCALE_AUTH_KEY=UNSET'
        Write-Output 'Tailscale key URL: https://login.tailscale.com/admin/settings/keys -> Generate auth key...'
    }

    if (-not (Find-Tailscale)) {
        Write-Output 'TailscaleCLI=UNSET'
        Write-Output 'Correction Windows: winget install Tailscale.Tailscale'
        Write-Output 'Install URL: https://tailscale.com/download/windows'
        Write-Output 'Doc/keys URL: https://tailscale.com/kb/ ; key https://login.tailscale.com/admin/settings/keys'
        Write-Output 'Apres install, nouveau PowerShell ; `tailscale status`.'
    }

    if (-not (Test-TailscaleConnected)) {
        Write-Output 'TailscaleConnected=UNSET'
        Write-Output 'Corrections: `tailscale status`'
        Write-Output 'Key URL: https://login.tailscale.com/admin/settings/keys - TAILSCALE_AUTH_KEY reusable/ephemeral si test.'
        Write-Output 'Machines/ACL URL: https://login.tailscale.com/admin/machines - approuver machine, verifier ACL/tag, expiration key.'
        Write-Output 'Re-run -FillMissing ; script tente `tailscale up`, output masque ; ou `tailscale up`, ne print pas lien auth.'
        Write-Output 'Deja authentifie + refuse : `tailscale logout`, `tailscale up`, `tailscale status`.'
        Write-Output 'Sans kernel TUN sur instance distante, projet Wolf / cloud-gaming-on-demand tente `--tun=userspace-networking` ; local `tailscale up` standard.'
    }

    if (-not $SkipRclone) {
        $missingRclone = @()
        if (-not (Test-ValuePresent 'RCLONE_CONFIG_PATH') -and -not (Test-ValuePresent 'RCLONE_CONFIG_B64')) { $missingRclone += 'RCLONE_CONFIG_PATH/RCLONE_CONFIG_B64' }
        if (-not (Test-ValuePresent 'RCLONE_REMOTE')) { $missingRclone += 'RCLONE_REMOTE' }
        if (-not (Find-Rclone)) { $missingRclone += 'RcloneCLI' }

        if ($missingRclone.Count -gt 0) {
            Write-Output ('RCLONE_*=UNSET : ' + ($missingRclone -join ', '))
            Write-Output 'Skip RCLONE_* ? `-SkipRclone` ; avec -FillMissing sans CLI skipped, script pose OUI | NON.'
            Write-Output 'Rclone install: winget install Rclone.Rclone'
            Write-Output 'Rclone config file: %APPDATA%\rclone\rclone.conf ; `rclone config`.'
            Write-Output 'Rclone remote: `rclone listremotes` ; `rclone lsf remote:chemin` ; RCLONE_REMOTE=gdrive:cloud-gaming.'
            Write-Output 'RCLONE_CONFIG_B64: base64 rclone.conf ; script `Set-RcloneConfigFromFile`, jamais print.'
            Write-Output 'Google Drive OAuth URL: https://console.cloud.google.com/apis/credentials'
            Write-Output 'Google Drive API + OAuth Client type Desktop + Client ID/Secret ; remote `gdrive`.'
            Write-Output 'S3/cloud/other: identifiants provider + `rclone config`.'
        }
    }
    else { Write-Output 'RCLONE_*=UNSET intentionnel ; -SkipRclone ; configurer plus tard.' }

    if (-not $SkipStorage -and -not (Test-StorageReady)) {
        Write-Output 'STOCKAGE=UNSET'
        Write-Output 'Skip stockage ? `-SkipStorage`.'
        Write-Output 'Protocole SMB | NFS | SSHFS | Rclone | cloud | copy.'
        Write-Output 'Dossier/share/remote path ; read-only | read-write ; autre PC allume + partage.'
    }
    elseif ($SkipStorage) { Write-Output 'STOCKAGE=UNSET intentionnel ; -SkipStorage.' }

    Write-Output 'Full projet check `RCLONE_CONFIG_PATH`, `RCLONE_CONFIG_B64`, `RCLONE_REMOTE`, `SUNSHINE_*`, `SETUP_MODE`, `AUTO_RUN_ONSTART`, `.env`, runner in-memory.'
}

function Show-NextSteps {
    param([string]$SelectedMode = '')

    $isReduced = ($SelectedMode -eq '2' -or $Mode -eq '2')
    $modeLabel = if ($isReduced) { '2 TEST REDUIT' } else { '1 FULL RUN' }
    $template = Set-CloudGamingImage

    $vastOk = (Test-ValuePresent 'VAST_API_KEY') -and (Test-VastLogin)
    $tailscaleOk = Test-TailscaleConnected
    $sunshineOk = (Test-ValuePresent 'SUNSHINE_USER') -and (Test-ValuePresent 'SUNSHINE_PASS')
    $dockerOk = Test-ValuePresent 'DOCKER_IMAGE'
    $rcloneConfigOk = (Test-ValuePresent 'RCLONE_CONFIG_PATH') -or (Test-ValuePresent 'RCLONE_CONFIG_B64')
    $rcloneRemoteOk = Test-ValuePresent 'RCLONE_REMOTE'
    $rcloneCliOk = [bool](Find-Rclone)
    $containerOk = (Test-ValuePresent 'CONTAINER_API_KEY') -and (Test-ValuePresent 'CONTAINER_ID')
    $storageOk = Test-StorageReady

    $blockers = @()
    if (-not $vastOk) { $blockers += 'VAST_API_KEY / VAST_LOGIN' }
    if (-not (Test-ValuePresent 'TAILSCALE_AUTH_KEY')) { $blockers += 'TAILSCALE_AUTH_KEY' }
    if (-not (Find-Tailscale)) { $blockers += 'TailscaleCLI' }
    if (-not $tailscaleOk) { $blockers += 'TailscaleConnected' }
    if (-not $dockerOk) { $blockers += 'DOCKER_IMAGE' }

    if (-not $isReduced) {
        if (-not $sunshineOk) { $blockers += 'SUNSHINE_USER / SUNSHINE_PASS' }
        if (-not $SkipRclone -and -not $rcloneConfigOk) { $blockers += 'RCLONE_CONFIG_PATH / RCLONE_CONFIG_B64' }
        if (-not $SkipRclone -and -not $rcloneRemoteOk) { $blockers += 'RCLONE_REMOTE' }
        if (-not $SkipRclone -and -not $rcloneCliOk) { $blockers += 'RcloneCLI' }
        if (-not $SkipStorage -and -not $storageOk) { $blockers += 'STOCKAGE' }
    }

    Write-Output ''
    Write-Output '==================== PROCHAINE ETAPE ===================='
    Write-Output "Mode choisi       : $modeLabel"
    Write-Output "Cap / disque      : cap=0.50  disk=60"
    Write-Output "Template          : $template"
    Write-Output "Instance active   : verifier INSTANCE_COUNT=0 avant creation"
    Write-Output "Auto-destroy      : test + detruire si pas compatible"
    Write-Output ''

    if ($blockers.Count -gt 0) {
        Write-Output 'BLOQUANTS / A CORRIGER'
        foreach ($blocker in ($blockers | Sort-Object -Unique)) { Write-Output "  [UNSET] $blocker" }
        Write-Output ''
    }
    else { Write-Output 'Checks locaux requis : OK. Re-scan offre + confirmation + test avant creation.' }

    if ($isReduced) {
        Write-Output '[COMMANDES - TEST REDUIT]'
        Write-Output '  & .\Configure-VastSunshine.ps1 -Mode 2 -CheckOnly -SkipRclone -SkipStorage'
        Write-Output '  # puis test Sunshine-core + H264 NVENC'
        Write-Output '  #   offre=<ID_RESCANNE>'
        Write-Output '  #   cap=0.50 disk=60'
        Write-Output "  #   template=$template"
        Write-Output '  #   AUTO_RUN_ONSTART=0'
        Write-Output '  #   SETUP_MODE=1 pour instance, sans full Tailscale/stockage'
        Write-Output '  #   test + auto-destroy'
    }
    else {
        Write-Output '[COMMANDES - FULL RUN]'
        Write-Output '  & .\Configure-VastSunshine.ps1 -Mode 1 -FillMissing'
        Write-Output '  # OU si Rclone/stockage plus tard :'
        Write-Output '  & .\Configure-VastSunshine.ps1 -Mode 1 -FillMissing -SkipRclone -SkipStorage'
        Write-Output '  # puis re-scan offre + confirmation + full test'
        Write-Output '  #   offre=<ID_RESCANNE>'
        Write-Output '  #   cap=0.50 disk=60'
        Write-Output "  #   template=$template"
        Write-Output '  #   SETUP_MODE=1 AUTO_RUN_ONSTART=0'
        Write-Output '  #   test Moonlight + Tailscale + stockage + auto-destroy'
    }

    Write-Output ''
    Write-Output '[COMMANDES - VASTAI CREATE - CORRIGEES]'
    Write-Output (New-VastCreateInstanceCommand -OfferId '<ID_RESCANNE>' -Image $template)
    Write-Output '# Remplacer <ID_RESCANNE> par l ID offre re-scannee ; coller uniquement la commande vastai, pas la sortie informative.'
    Write-Output '# Prerequis OS/conteneur : GPU passthrough, Xvfb/DISPLAY, CAP_SYS_ADMIN + CAP_NET_ADMIN, /dev/net/tun.'
    Write-Output '# Si CLI Vast.ai ne permet pas ces privileges, choisir template/image Option B compatible.'
    Write-Output ''
    Write-Output '[OFFRE A RE-SCANNER]'
    Write-Output '  ID re-scanne'
    Write-Output '  dph_total <= 0.50'
    Write-Output '  effectiveDph <= 0.50'
    Write-Output '  verified'
    Write-Output '  VRAM >= 8 Go'
    Write-Output '  num_gpus=1 disk=60'
    Write-Output '  matchingProjectFilters=true'
    Write-Output ''
    Write-Output '[FIN DE SESSION]'
    Write-Output '  vastai stop instance <ID>          # pause ; stockage reste facture'
    Write-Output '  vastai destroy instance <ID>       # coupe rental + storage ; confirmation explicite'
    Write-Output '  Verifier INSTANCE_COUNT=0'
    Write-Output '========================================================='
}

function Fill-Missing {
    Write-Output '=== Recherche des informations manquantes ==='
    Write-SecretSources

    # 1. Login Vast
    if (-not (Test-ValuePresent 'VAST_API_KEY') -or -not (Test-VastLogin)) {
        Write-Output 'VAST_API_KEY=UNSET ou VAST_LOGIN=UNSET'
        $env:VAST_API_KEY = Read-RequiredSecret 'VAST_API_KEY'
        if (Test-VastLogin) { Write-Output 'VAST_LOGIN=OK' } else { Write-Output 'VAST_LOGIN=UNSET ; cle invalide/permissions insuffisantes.' }
    }

    # 2. Tailscale
    if (-not (Test-ValuePresent 'TAILSCALE_AUTH_KEY')) {
        Write-Output 'TAILSCALE_AUTH_KEY=UNSET'
        $env:TAILSCALE_AUTH_KEY = Read-RequiredSecret 'TAILSCALE_AUTH_KEY'
    }
    if (-not (Find-Tailscale)) {
        Write-Output 'TailscaleCLI=UNSET'
        Write-Output 'Installer : winget install Tailscale.Tailscale'
        Write-Output 'Auth : https://login.tailscale.com/admin/settings/keys'
    }
    else {
        if (-not (Test-TailscaleConnected)) {
            Write-Output 'TailscaleConnected=UNSET ; tentative tailscale up avec cle, output masque.'
            Connect-Tailscale
        }
    }

    # 3. Sunshine
    if (-not (Test-ValuePresent 'SUNSHINE_USER')) { $env:SUNSHINE_USER = Read-RequiredText 'SUNSHINE_USER' }
    if (-not (Test-ValuePresent 'SUNSHINE_PASS')) { $env:SUNSHINE_PASS = Read-RequiredSecret 'SUNSHINE_PASS' }

    # 4. Container / watchdog, si full projet
    if (-not (Test-ValuePresent 'CONTAINER_API_KEY')) {
        Write-Output 'CONTAINER_API_KEY=UNSET'
        $value = Read-OptionalSecret 'CONTAINER_API_KEY (vide si injecte par Vast / non utilise)'
        if (-not [string]::IsNullOrWhiteSpace($value)) { $env:CONTAINER_API_KEY = $value.Trim() }
    }
    if (-not (Test-ValuePresent 'CONTAINER_ID')) {
        Write-Output 'CONTAINER_ID=UNSET'
        $value = Read-Host -Prompt 'CONTAINER_ID (vide si injecte par Vast / non utilise)'
        if (-not [string]::IsNullOrWhiteSpace($value)) { $env:CONTAINER_ID = $value.Trim() }
    }

    # 5. Stockage autre PC - optionnel
    if ($SkipStorage) {
        Write-Output 'STOCKAGE=UNSET ; -SkipStorage choisi, configurer plus tard.'
    }
    elseif (-not (Test-StorageReady)) {
        Write-Output 'STOCKAGE=UNSET'
        $protocol = Read-Choice 'Protocole stockage' @('SMB','NFS','SSHFS','Rclone','cloud','copy','SKIP')
        if ($protocol -eq 'SKIP') {
            Write-Output 'STOCKAGE=UNSET ; stockage reporte, configurer plus tard.'
        }
        else {
            $env:STORAGE_PROTOCOL = $protocol
            $env:STORAGE_FOLDER = Read-RequiredText 'Dossier / share / remote path'
            $env:STORAGE_MODE = Read-Choice 'Droits' @('read-only','read-write')
            $env:STORAGE_OTHER_PC_READY = Read-Choice 'Autre PC allume + partage OK' @('OK','UNSET')
        }
    }

    # 6. Rclone config + remote, utile full projet et protocoles cloud/Rclone - optionnel
    if ($SkipRclone) {
        Write-Output 'RCLONE_*=UNSET ; -SkipRclone choisi, configurer plus tard.'
    }
    else {
        $missingRclone = @()
        if (-not (Test-ValuePresent 'RCLONE_CONFIG_PATH') -and -not (Test-ValuePresent 'RCLONE_CONFIG_B64')) { $missingRclone += 'RCLONE_CONFIG_PATH/B64' }
        if (-not (Test-ValuePresent 'RCLONE_REMOTE')) { $missingRclone += 'RCLONE_REMOTE' }
        if (-not (Find-Rclone)) { $missingRclone += 'RcloneCLI' }

        if ($missingRclone.Count -gt 0) {
            Write-Output ('RCLONE_*=UNSET : ' + ($missingRclone -join ', '))
            $skipRcloneAnswer = Read-Choice 'Skip RCLONE_* ?' @('OUI','NON')
            if ($skipRcloneAnswer -eq 'OUI') { $SkipRclone = $true }
        }

        if ($SkipRclone) {
            Write-Output 'RCLONE_*=UNSET ; stockage/Rclone reporte, configurer plus tard.'
        }
        else {
            if (-not (Test-ValuePresent 'RCLONE_CONFIG_PATH') -and -not (Test-ValuePresent 'RCLONE_CONFIG_B64')) {
                if ([string]::IsNullOrWhiteSpace($RcloneConfigPath)) {
                    $RcloneConfigPath = Read-Host -Prompt 'Chemin rclone.conf existant (vide pour detection ; vide si SMB/NFS/SSHFS/copy seul)'
                }
                if (-not [string]::IsNullOrWhiteSpace($RcloneConfigPath)) {
                    Set-RcloneConfigFromFile $RcloneConfigPath
                }
                elseif ($env:STORAGE_PROTOCOL -in @('Rclone','cloud')) {
                    $candidates = @()
                    if (Test-ValuePresent 'APPDATA') { $candidates += (Join-Path $env:APPDATA 'rclone\rclone.conf') }
                    $candidates += (Join-Path $HOME '.config\rclone\rclone.conf')
                    $candidates += (Join-Path $HOME 'AppData\Roaming\rclone\rclone.conf')
                    $detected = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
                    if ($detected) { Set-RcloneConfigFromFile $detected } else { Write-Output 'RCLONE_CONFIG_PATH=UNSET ; `rclone config`.' }
                }
            }

            if (-not (Test-ValuePresent 'RCLONE_REMOTE')) {
                $remote = Read-Host -Prompt 'RCLONE_REMOTE (vide pour gdrive:cloud-gaming)'
                if ([string]::IsNullOrWhiteSpace($remote)) { $remote = 'gdrive:cloud-gaming' }
                $env:RCLONE_REMOTE = $remote.Trim()
            }
        }
    }

    $null = Set-CloudGamingImage
    if (-not (Test-ValuePresent 'MAX_DPH_USD')) { $env:MAX_DPH_USD = '0.50' }
    if (-not (Test-ValuePresent 'REQUIRE_KVM_MODE')) { $env:REQUIRE_KVM_MODE = 'false' }
    if (-not (Test-ValuePresent 'SETUP_MODE')) { $env:SETUP_MODE = '1' }
}

function Find-Rclone {
    $command = Get-Command rclone -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    $candidates = @()
    if (Test-ValuePresent 'LOCALAPPDATA') { $candidates += (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\rclone.exe') }
    $candidates += 'C:\rclone\rclone.exe'
    $candidates += 'C:\Program Files\rclone\rclone.exe'
    $candidates += 'C:\Program Files (x86)\rclone\rclone.exe'
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    return $null
}

function Find-Tailscale {
    $command = Get-Command tailscale -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    if (Test-Path -LiteralPath 'C:\Program Files\Tailscale\tailscale.exe') { return 'C:\Program Files\Tailscale\tailscale.exe' }
    if (Test-Path -LiteralPath 'C:\Program Files (x86)\Tailscale\tailscale.exe') { return 'C:\Program Files (x86)\Tailscale\tailscale.exe' }
    return $null
}

function Find-Moonlight {
    $command = Get-Command moonlight -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    $candidates = @(
        'C:\Program Files\Moonlight Game Streaming\Moonlight.exe',
        'C:\Program Files (x86)\Moonlight Game Streaming\Moonlight.exe',
        'C:\Program Files\Moonlight\Moonlight.exe'
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    return $null
}

function Show-Checks {
    Write-Output ''
    Write-Output '==================== ETAT ===================='
    Write-Output 'Valeurs secretes : jamais affichees, seulement OK / UNSET.'
    @(
        'VAST_API_KEY',
        'TAILSCALE_AUTH_KEY',
        'RCLONE_CONFIG_B64',
        'RCLONE_CONFIG_PATH',
        'RCLONE_REMOTE',
        'SUNSHINE_USER',
        'SUNSHINE_PASS',
        'CONTAINER_API_KEY',
        'CONTAINER_ID',
        'DOCKER_IMAGE',
        'STORAGE_PROTOCOL',
        'STORAGE_FOLDER',
        'STORAGE_MODE',
        'STORAGE_OTHER_PC_READY'
    ) | ForEach-Object { Write-Presence $_ }

    if (Test-VastLogin) { Write-Output 'VAST_LOGIN=OK' } else { Write-Output 'VAST_LOGIN=UNSET' }
    if (Find-Moonlight) { Write-Output 'Moonlight=OK' } else { Write-Output 'Moonlight=UNSET' }

    if (-not (Find-Tailscale)) {
        Write-Output 'TailscaleCLI=UNSET'
        Write-Output 'TailscaleConnected=UNSET'
    }
    else {
        Write-Output 'TailscaleCLI=OK'
        if (Test-TailscaleConnected) { Write-Output 'TailscaleConnected=OK' } else { Write-Output 'TailscaleConnected=UNSET' }
    }

    if (Find-Rclone) { Write-Output 'RcloneCLI=OK' } else { Write-Output 'RcloneCLI=UNSET' }

    if (Get-Command vastai -ErrorAction SilentlyContinue) {
        try {
            $rawIds = @(& vastai show instances -q 2>$null)
            if ($LASTEXITCODE -eq 0) {
                $ids = @(
                    $rawIds |
                        ForEach-Object { $_.ToString().Trim() } |
                        Where-Object { $_ -match '^\d+$' }
                )
                Write-Output ("INSTANCE_COUNT=" + $ids.Count)
            }
            else { Write-Output 'INSTANCE_COUNT=UNKNOWN' }
        }
        catch { Write-Output 'INSTANCE_COUNT=UNKNOWN' }
    }
    else { Write-Output 'VastaiCLI=UNSET' }

    $null = Set-CloudGamingImage
    Show-CloudGamingImageChecks

    Write-Output '-------------------- STOCKAGE --------------------'
    if (Test-StorageReady) { Write-Output 'STOCKAGE=OK' } else { Write-Output 'STOCKAGE=UNSET' }
    Write-Output 'Protocole=SMB|NFS|SSHFS|Rclone|cloud|copy ?'
    Write-Output 'Dossier ?'
    Write-Output 'Acces lecture-seule | lecture-ecriture ?'
    Write-Output 'Autre PC allume + partage ?'
}

Show-ModeChoice

$selectedMode = $Mode
if (-not [string]::IsNullOrWhiteSpace($selectedMode)) {
    if ($selectedMode -notin @('1','2')) { throw 'Mode invalide ; choisir 1 ou 2.' }
    if ($selectedMode -eq '1') { Write-Output 'MODE=1 FULL RUN choisi' } else { Write-Output 'MODE=2 TEST REDUIT choisi' }
}
elseif (-not $CheckOnly -or $FillMissing) {
    $selectedMode = Read-Choice 'Choisir mode 1 FULL RUN ou 2 TEST REDUIT' @('1','2')
    if ($selectedMode -eq '1') { Write-Output 'MODE=1 FULL RUN choisi' } else { Write-Output 'MODE=2 TEST REDUIT choisi' }
}
else { Write-Output 'MODE=1|2 ; passer -Mode 1 ou -Mode 2, ou -FillMissing.' }

if ($CheckOnly -and -not $FillMissing) {
    Show-Checks
    Write-UnsetRemediation
    Write-SecretSources
    Show-NextSteps -SelectedMode $selectedMode
    return
}

if ($FillMissing) {
    Fill-Missing
    Show-Checks
    Write-UnsetRemediation
    Write-SecretSources
    Show-NextSteps -SelectedMode $selectedMode
    return
}

Write-Output 'Configuration env session PowerShell ; secrets demandes sans echo.'
Write-Output 'Ne colle aucun secret dans le chat.'

# Cap/template/disque conditionnels proposes pour le test confirme.
$env:MAX_DPH_USD = '0.50'
$null = Set-CloudGamingImage
$env:REQUIRE_KVM_MODE = 'false'
$env:SETUP_MODE = '1'
if (-not (Test-ValuePresent 'VAST_API_KEY')) { Write-Output 'VAST_API_KEY=UNSET ; configurer hors chat.' }

$env:TAILSCALE_AUTH_KEY = Read-RequiredSecret 'TAILSCALE_AUTH_KEY'
$env:SUNSHINE_USER = Read-RequiredText 'SUNSHINE_USER'
$env:SUNSHINE_PASS = Read-RequiredSecret 'SUNSHINE_PASS'

if ($SkipRclone) {
    Write-Output 'RCLONE_CONFIG_PATH=UNSET ; -SkipRclone choisi.'
    Write-Output 'RCLONE_CONFIG_B64=UNSET ; -SkipRclone choisi.'
}
else {
    if ([string]::IsNullOrWhiteSpace($RcloneConfigPath)) {
        $RcloneConfigPath = Read-Host -Prompt 'Chemin rclone.conf existant (vide pour detecter config Rclone)'
    }

    if ([string]::IsNullOrWhiteSpace($RcloneConfigPath)) {
        $candidates = @()
        if (Test-ValuePresent 'APPDATA') { $candidates += (Join-Path $env:APPDATA 'rclone\rclone.conf') }
        $candidates += (Join-Path $HOME '.config\rclone\rclone.conf')
        $candidates += (Join-Path $HOME 'AppData\Roaming\rclone\rclone.conf')
        $RcloneConfigPath = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    }

    if (-not [string]::IsNullOrWhiteSpace($RcloneConfigPath)) {
        Reject-Placeholder -Name 'RcloneConfigPath' -Value $RcloneConfigPath
        if (-not (Test-Path -LiteralPath $RcloneConfigPath -PathType Leaf)) {
            throw "Fichier introuvable : $RcloneConfigPath"
        }
        $resolved = (Resolve-Path -LiteralPath $RcloneConfigPath).ProviderPath
        $env:RCLONE_CONFIG_PATH = $resolved

        $bytes = [System.IO.File]::ReadAllBytes($resolved)
        if ($bytes.Length -eq 0) { throw 'rclone.conf est vide.' }
        try { $env:RCLONE_CONFIG_B64 = [Convert]::ToBase64String($bytes) }
        finally { [Array]::Clear($bytes, 0, $bytes.Length) }

        Write-Output 'RCLONE_CONFIG_PATH=OK ; contenu non affiche.'
        Write-Output 'RCLONE_CONFIG_B64=OK ; contenu non affiche.'
    }
    else {
        Write-Output 'RCLONE_CONFIG_PATH=UNSET'
        Write-Output 'RCLONE_CONFIG_B64=UNSET'
    }
}

Show-Checks
Show-NextSteps -SelectedMode $selectedMode
