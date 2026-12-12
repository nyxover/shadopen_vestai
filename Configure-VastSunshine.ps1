[CmdletBinding()]
param(
    [string]$RcloneConfigPath,
    [switch]$SkipRclone,
    [switch]$SkipStorage,
    [switch]$CheckOnly,
    [switch]$FillMissing,
    [switch]$AutoConfig,
    [ValidateSet('1','2')]
    [string]$Mode,
    [ValidateSet('both','selkies','sunshine')]
    [string]$Viewer
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:DefaultCloudGamingImage = 'ghcr.io/randbendhum/cloud-gaming-vm:latest'
$script:FallbackSunshineImage = 'ghcr.io/games-on-whales/sunshine:edge'
$script:FallbackVastTemplateName = 'Ubuntu 22.04 VM'
$script:FallbackVastTemplateHash = 'bd5df81513efccd9b0751c72326acb9b'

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

function Find-VastVmTemplate {
    param([string]$Name = $script:FallbackVastTemplateName)

    if (-not (Get-Command vastai -ErrorAction SilentlyContinue)) { return $null }
    try {
        $rawOutput = @(& vastai search templates '' --raw 2>$null)
        if ($LASTEXITCODE -ne 0) { return $null }
        if ($rawOutput.Count -eq 0) { return $null }

        $json = ($rawOutput -join "`n")
        if ([string]::IsNullOrWhiteSpace($json)) { return $null }
        $templates = ConvertFrom-Json -InputObject $json

        foreach ($candidate in @($templates)) {
            $candidateName = if ($null -ne $candidate.name) { $candidate.name.ToString().Trim() } else { '' }
            $candidateImage = if ($null -ne $candidate.image) { $candidate.image.ToString() } else { '' }
            if ($candidateName -ne $Name) { continue }
            if ($candidateImage -notmatch '(?i)vastai/kvm') { continue }

            $extraFilters = ''
            if ($null -ne $candidate.extra_filters) {
                if ($candidate.extra_filters -is [string]) { $extraFilters = $candidate.extra_filters }
                else { $extraFilters = $candidate.extra_filters | ConvertTo-Json -Compress }
            }

            $isRequiredVmTemplate = $extraFilters -match 'vms_enabled'
            if (-not $isRequiredVmTemplate) { continue }

            return $candidate
        }
    }
    catch { return $null }
    return $null
}

function Test-VastVmTemplateAvailable {
    return [bool](Find-VastVmTemplate)
}

function Get-VastVmTemplateHash {
    $template = Find-VastVmTemplate
    if ($template -and -not [string]::IsNullOrWhiteSpace([string]$template.hash_id)) { return [string]$template.hash_id }
    return $script:FallbackVastTemplateHash
}

function New-VastVmCreateInstanceCommand {
    param([string]$OfferId = '<ID_RESCANNE>')

    if ([string]::IsNullOrWhiteSpace($OfferId)) { $OfferId = '<ID_RESCANNE>' }
    $offerArgument = "'" + $OfferId.Replace("'", "''") + "'"
    $templateHash = Get-VastVmTemplateHash

    $parts = @(
        'vastai create instance', $offerArgument,
        '--template_hash', $templateHash,
        '--disk', '60',
        '--ssh'
    )
    return ($parts -join ' ')
}

function Find-VastVmMatchingOffers {
    if (-not (Get-Command vastai -ErrorAction SilentlyContinue)) { return @() }

    try {
        $query = 'vms_enabled==True num_gpus=1 verified=True rentable=true dph_total<=0.50 disk_space>=60 gpu_ram>=8 gpu_arch=nvidia'
        $rawOutput = @(& vastai search offers $query --raw 2>$null)
        if ($LASTEXITCODE -ne 0) { return @() }
        if ($rawOutput.Count -eq 0) { return @() }

        $json = ($rawOutput -join "`n")
        if ([string]::IsNullOrWhiteSpace($json)) { return @() }
        $offers = ConvertFrom-Json -InputObject $json
        $matchingOffers = @()

        foreach ($offer in @($offers)) {
            $propertyNames = @($offer.PSObject.Properties.Name)
            $price = [double]$offer.dph_total
            $effectiveDph = if ($propertyNames -contains 'effectiveDph') { [double]$offer.effectiveDph }
                elseif ($propertyNames -contains 'dph_total_adj') { [double]$offer.dph_total_adj }
                else { $price }

            $matchingProjectFilters = $null
            if ($propertyNames -contains 'matchingProjectFilters') { $matchingProjectFilters = [bool]$offer.matchingProjectFilters }

            $verification = if ($propertyNames -contains 'verification') { [string]$offer.verification } else { '' }
            $isVerified = (($propertyNames -contains 'verified') -and [bool]$offer.verified) -or $verification -eq 'verified'
            if ($price -gt 0.50 -or $effectiveDph -gt 0.50) { continue }
            if ([int]$offer.num_gpus -ne 1) { continue }
            if (-not $isVerified -or -not [bool]$offer.vms_enabled) { continue }
            if ([double]$offer.disk_space -lt 60) { continue }
            if ([double]$offer.gpu_ram -lt 8192) { continue }
            if ($propertyNames -contains 'gpu_arch' -and [string]$offer.gpu_arch -and [string]$offer.gpu_arch -ne 'nvidia') { continue }
            if ($matchingProjectFilters -eq $false) { continue }
            if ([string]$offer.gpu_name -notmatch '(?i)RTX') { continue }

            $country = if ($propertyNames -contains 'geolocation') { [string]$offer.geolocation } else { '' }
            $vramGb = [math]::Round(([double]$offer.gpu_ram / 1024), 1)
            $matchingOffers += [pscustomobject]@{
                id = $offer.id
                gpu = [string]$offer.gpu_name
                num_gpus = [int]$offer.num_gpus
                vram_gb = $vramGb
                disk_gb = [double]$offer.disk_space
                dph_total = [double]$offer.dph_total
                effectiveDph = [double]$effectiveDph
                verified = $isVerified
                vms_enabled = [bool]$offer.vms_enabled
                matchingProjectFilters = if ($null -eq $matchingProjectFilters) { 'NOT_EXPOSED' } else { $matchingProjectFilters }
                localMatchingProjectFilters = $true
                serverMatchingProjectFilters = $true
                country = $country
            }
        }

        return @($matchingOffers | Sort-Object dph_total,effectiveDph)
    }
    catch { return @() }
}

function Show-CloudGamingAutoConfig {
    Write-Output ''
    Write-Output '==================== AUTOCONFIG PROPOSALS ===================='
    Write-Output 'Propositions read-only ; rien n est cree, installe, detruit, ni execute. Confirmation explicite requise.'
    Write-Output ''

    $desktopTemplate = Find-VastVmTemplate -Name 'Ubuntu Desktop (VM)'
    $serverTemplate = Find-VastVmTemplate -Name 'Ubuntu 22.04 VM'
    $template = if ($desktopTemplate) { $desktopTemplate } elseif ($serverTemplate) { $serverTemplate } else { $null }
    $templateName = if ($desktopTemplate) { 'Ubuntu Desktop (VM)' } elseif ($serverTemplate) { 'Ubuntu 22.04 VM' } else { 'UNSET' }
    $templateHash = if ($template -and -not [string]::IsNullOrWhiteSpace([string]$template.hash_id)) { [string]$template.hash_id } else { '<HASH_ID_TEMPLATE_VM>' }

    Write-Output '[1] TEMPLATE VM AVEC PRIVILEGES'
    Write-Output "  VastAutoTemplate=$templateName"
    Write-Output "  VastAutoTemplateHash=$templateHash"
    Write-Output '  Requis provider/template : vms_enabled=true ; privileged/CAP_SYS_ADMIN/CAP_NET_ADMIN ; /dev/net/tun ; GPU runtime NVIDIA.'
    if ($desktopTemplate) { Write-Output '  Xorg/Xvfb=OK probable : Ubuntu Desktop (VM) ; verifier DISPLAY/socket dans VM.' }
    else { Write-Output '  Xorg/Xvfb=A INSTALLER OU VERIFIER dans VM ; Ubuntu Desktop (VM) non trouve.' }
    Write-Output ''

    $matchingOffers = @(Find-VastVmMatchingOffers)
    Write-Output '[2] OFFRES VM MATCHING'
    Write-Output '  Criteres : dph_total <= 0.50 ; effectiveDph <= 0.50 ; verified ; VRAM >= 8 Go ; num_gpus=1 ; disk >= 60 ; vms_enabled ; matchingProjectFilters ; GPU RayTracing=RTX.'
    Write-Output ("  MATCHING_VM_OFFERS=" + $matchingOffers.Count)
    Write-Output ("  SHOWING=" + [math]::Min(5, $matchingOffers.Count))
    if ($matchingOffers.Count -gt 0) {
        foreach ($offer in ($matchingOffers | Select-Object -First 5)) {
            Write-Output ("  ID={0} GPU={1} VRAM={2}Go DISK={3}Go PRICE={4}`$/h EFFECTIVE={5} COUNTRY={6} MATCHING_PROJECT_FILTERS={7} SERVER_AND_LOCAL_FILTERS=OK" -f `
                $offer.id, $offer.gpu, $offer.vram_gb, $offer.disk_gb, $offer.dph_total, $offer.effectiveDph, $offer.country, $offer.matchingProjectFilters)
        }
    }
    else {
        Write-Output '  Aucune offre matching trouvee sous cap=0.50 ; re-scanner plus tard ou autoriser prix plus haut.'
    }
    Write-Output ''

    $offerId = if ($matchingOffers.Count -gt 0) { [string]$matchingOffers[0].id } else { '<ID_RESCANNE>' }
    $offerArgument = "'" + $offerId.Replace("'", "''") + "'"
    $createCommand = 'vastai create instance ' + $offerArgument + ' --template_hash ' + $templateHash + ' --disk 60 --ssh'

    Write-Output '[3] COMMANDE VASTAI CREATE - PROPOSEE, PAS EXECUTEE'
    Write-Output "  # Verifier INSTANCE_COUNT=0, prix max 0.50, offre, template, disque 60."
    Write-Output "  # Remplacer <ID_RESCANNE> si aucune offre matching n est imprimee ; remplacer <HASH_ID_TEMPLATE_VM> si template introuvable."
    Write-Output "  $createCommand"
    Write-Output '  # Confirmation explicite requise avant creation ; instance payante.'
    Write-Output ''

    $vmSetupScript = Join-Path $PSScriptRoot 'sunshine-vast-vm-setup.sh'
    $vmSetupStatus = if (Test-Path -LiteralPath $vmSetupScript -PathType Leaf) { 'OK' } else { 'UNSET' }
    Write-Output '[4] AUTOCONFIG DANS LA VM'
    Write-Output "  sunshine-vast-vm-setup.sh=$vmSetupStatus"
    if ($vmSetupStatus -eq 'OK') { Write-Output ("  SourceLocal=" + $vmSetupScript) }
    Write-Output '  vastai copy local:sunshine-vast-vm-setup.sh <ID_INSTANCE>:/root/sunshine-vast-vm-setup.sh'
    Write-Output '  vastai execute <ID_INSTANCE> "chmod +x /root/sunshine-vast-vm-setup.sh"'
    Write-Output '  vastai execute <ID_INSTANCE> "bash /root/sunshine-vast-vm-setup.sh"'
    Write-Output '  # OU SSH + bash sunshine-vast-vm-setup.sh ; le script verifie puis tente Xvfb, Sunshine, NVIDIA, Tailscale.'
    Write-Output ''
    Write-Output '[4b] VIEWERS WEB VAST (SELKIES) - SANS MOONLIGHT'
    Write-Output "  VIEWER=$env:VIEWER"
    Write-Output '  Detection seule (ne modifie rien) :'
    Write-Output '    vastai execute <ID_INSTANCE> "VIEWER_CHECK_ONLY=1 bash /root/sunshine-vast-vm-setup.sh"'
    Write-Output '  Sortie attendue : INSTANCE_PORTAL_URL / SELKIES_URL / NOVNC_URL (+ INSTANCE_PORTAL=OK SELKIES=OK).'
    Write-Output '  Le jeton du portail est /etc/environment OPEN_BUTTON_TOKEN ; SHOW_PORTAL_TOKEN=1 pour l imprimer.'
    Write-Output '  Selkies = image + son (bureau PipeWire uid 1000) ; noVNC = secours image seule.'
    Write-Output '  VIEWER=selkies saute l installation et le demarrage de Sunshine.'
    Write-Output ''

    Write-Output '[5] BEST EFFORT / COMMANDES A TESTER DANS VM'
    Write-Output '  CAP_SYS_ADMIN / CAP_NET_ADMIN : capsh --print ; impossible a ajouter depuis conteneur sans provider/template.'
    Write-Output '  TUN : test -w /dev/net/tun ; sinon sudo mkdir -p /dev/net ; sudo mknod /dev/net/tun c 10 200 || true ; sudo chmod 666 /dev/net/tun || true ; sudo modprobe tun || true'
    Write-Output '  TUN fallback Tailscale seul : tailscaled --tun=userspace-networking'
    Write-Output '  GPU runtime : nvidia-smi ; ls /dev/nvidia* ; verifier /dev/nvidia*, NVIDIA_VISIBLE_DEVICES=all, NVIDIA_DRIVER_CAPABILITIES=all.'
    Write-Output '  Xorg/Xvfb : Xvfb :0 -screen 0 1920x1080x24 & ; export DISPLAY=:0 ; xdpyinfo -display :0 ; OU choisir Ubuntu Desktop (VM).'
    Write-Output '  NVENC reel : Xorg NVIDIA + ecran virtuel + GPU ; Xvfb seul ne garantit pas NVENC.'
    Write-Output ''

    Write-Output '[VERDICT]'
    Write-Output '  RayTracing=GPU_NAME_RTX ; GPU sans RTX exclus ; test ray tracing app still required.'
    Write-Output '  matchingProjectFilters=NOT_EXPOSED provider ; SERVER_AND_LOCAL_FILTERS=OK ; verifier provider/console avant paiement.'
    Write-Output '  CAP_SYS_ADMIN=OK si test VM ; PROVIDER_REQUIRED si UNSET.'
    Write-Output '  CAP_NET_ADMIN=OK si test VM ; PROVIDER_REQUIRED si UNSET.'
    Write-Output '  /dev/net/tun=OK si test VM ; PROVIDER_REQUIRED si UNSET ; Tailscale userspace fallback seul pour Tailscale.'
    Write-Output '  GPU runtime=OK si nvidia-smi + /dev/nvidia* ; PROVIDER_REQUIRED si UNSET.'
    Write-Output '  Xorg/Xvfb=OK si DISPLAY/socket ; AUTOCONFIG Xvfb sinon ; Xorg NVIDIA/NVENC a verifier.'
    Write-Output ''

    Write-Output '[6] SI IMPOSSIBLE SUR VAST.AI STANDARD'
    Write-Output '  - template provider/Vast.ai avec privileged + CAP_SYS_ADMIN + CAP_NET_ADMIN + /dev/net/tun + GPU runtime.'
    Write-Output '  - VM vms_enabled + Ubuntu Desktop (VM), verifier caps ; sinon contacter Vast.ai support.'
    Write-Output '  - Docker perso : --cap-add=SYS_ADMIN --cap-add=NET_ADMIN --device=/dev/net/tun --gpus=all --runtime=nvidia.'
    Write-Output '  - Autre provider / machine owner / image cloud-gaming preconfiguree.'
    Write-Output '  - Ne pas contourner restriction kernel/container ; CAP_SYS_ADMIN/CAP_NET_ADMIN ne sont pas userland.'
    Write-Output '=============================================================='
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
        '--env "-e VIEWER=$env:VIEWER"',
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

    $vastVmTemplate = Find-VastVmTemplate
    if ($vastVmTemplate) {
        $vastVmHash = if (-not [string]::IsNullOrWhiteSpace([string]$vastVmTemplate.hash_id)) { [string]$vastVmTemplate.hash_id } else { $script:FallbackVastTemplateHash }
        Write-Output 'VastVMTemplate=OK'
        Write-Output ("VastVMTemplateName=" + $script:FallbackVastTemplateName)
        Write-Output ("VastVMTemplateHash=" + $vastVmHash)
        Write-Output 'VastVMOffersRequis=vms_enabled==True num_gpus=1 verified=True dph_total<=0.50 gpu_ram>=8 disk_space>=60'
    }
    else {
        Write-Output 'VastVMTemplate=UNSET'
        Write-Output ("VastVMTemplateName=" + $script:FallbackVastTemplateName)
        Write-Output ("VastVMTemplateHashFallback=" + $script:FallbackVastTemplateHash)
    }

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
    Write-Output '[VIEWER WEB VAST] (plus rapide, sans Moonlight)'
    Write-Output '    Les templates VM Vast.ai embarquent deja portal-aio :'
    Write-Output '    Selkies WebRTC Desktop Viewer (:6100) + noVNC (:6200) + portail (:1111).'
    Write-Output '    -Viewer both (defaut) | selkies = pas de Sunshine du tout | sunshine'
    Write-Output ''
    Write-Output 'Parametre : -Mode 1 | -Mode 2'
    Write-Output 'Reporter   : -SkipRclone  | -SkipStorage'
    Write-Output 'AutoConfig : -AutoConfig (propositions read-only ; aucune creation/installation)'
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
    Write-Output '[COMMANDES - OPTION B - TEMPLATE VM VAST.AI]'
    Write-Output (New-VastVmCreateInstanceCommand -OfferId '<ID_RESCANNE>')
    Write-Output '# Recherche offre VM : vastai search offers "vms_enabled==True num_gpus=1 verified=True"'
    Write-Output '# Filtrer : dph_total <= 0.50 ; effectiveDph <= 0.50 ; verified ; VRAM >= 8 Go ; num_gpus=1 ; disk >= 60 ; matchingProjectFilters=true.'
    Write-Output '# Dans la VM : installer Sunshine + NVIDIA + Tailscale ; verifier DISPLAY/Xorg/Xvfb si besoin ; tester Moonlight.'
    Write-Output ''
    Write-Output '[COMMANDES - VIEWER WEB VAST (SELKIES), SANS MOONLIGHT]'
    Write-Output "  VIEWER=$env:VIEWER"
    Write-Output '  Detection seule, ne modifie rien :'
    Write-Output '    vastai execute <ID_INSTANCE> "VIEWER_CHECK_ONLY=1 bash /root/sunshine-vast-vm-setup.sh"'
    Write-Output '  Sortie : INSTANCE_PORTAL_URL / SELKIES_URL / NOVNC_URL + INSTANCE_PORTAL=OK SELKIES=OK.'
    Write-Output '  Le portail demande ?token=<OPEN_BUTTON_TOKEN> (/etc/environment) ; SHOW_PORTAL_TOKEN=1 pour l imprimer.'
    Write-Output '  Selkies = image + son (bureau PipeWire uid 1000) ; noVNC = secours image seule.'
    Write-Output '  VIEWER=selkies bash sunshine-vast-vm-setup.sh = saute l installation/demarrage de Sunshine.'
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

    if ($AutoConfig) { Show-CloudGamingAutoConfig }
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
    if (Test-ValuePresent 'VIEWER') { Write-Output ('VIEWER=' + $env:VIEWER) } else { Write-Output 'VIEWER=both (defaut)' }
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

if ([string]::IsNullOrWhiteSpace($Viewer)) {
    $Viewer = if (Test-ValuePresent 'VIEWER') { $env:VIEWER } else { 'both' }
}
$env:VIEWER = $Viewer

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
