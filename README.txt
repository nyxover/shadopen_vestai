CONFIGURE-VASTSUNSHINE - ETAT ACTUEL / PROCHAINES ETAPES
===========================================================

But : preparer puis tester une instance Vast.ai + Sunshine + Moonlight + Tailscale.
Stockage / Rclone : reporter plus tard avec -SkipRclone -SkipStorage.

Aucun secret ne doit etre colle dans le chat, les logs, les commits ou les notes.
Les secrets restent en variables d'environnement PowerShell ($env:...) ou dans un gestionnaire de secrets.

-------------------------------------------------------------------
1) TESTER MAINTENANT
-------------------------------------------------------------------

Depuis PowerShell, dans ce dossier :

    cd C:\Users\buire\Code\sandBoxx\shadHoPc
    & .\Configure-VastSunshine.ps1 -Mode 1 -CheckOnly -SkipRclone -SkipStorage -AutoConfig

Cette commande est read-only : elle ne cree pas d'instance.

Ce qu'il faut verifier dans la sortie
------------------------------------

Etat minimal pour aller plus loin :

    VAST_API_KEY=OK
    VAST_LOGIN=OK
    TAILSCALE_AUTH_KEY=OK
    TailscaleCLI=OK
    TailscaleConnected=OK
    SUNSHINE_USER=OK
    SUNSHINE_PASS=OK
    DOCKER_IMAGE=OK
    INSTANCE_COUNT=0
    DOCKER_IMAGE_RESOLVED=ghcr.io/games-on-whales/sunshine:edge
    ImageCheck=OPTION_B

Avec -SkipRclone -SkipStorage :

    RCLONE_CONFIG_PATH=UNSET / RCLONE_CONFIG_B64=UNSET / RCLONE_REMOTE=UNSET
    RcloneCLI=UNSET
    STOCKAGE=UNSET

...peuvent rester afficher comme "intentionnel" ou non requis ; ils ne sont pas
listes dans BLOQUANTS / A CORRIGER.

Si le script passe, il affiche :

    Checks locaux requis : OK. Re-scan offre + confirmation + test avant creation.

Bloquants possibles restants
----------------------------

Sans -SkipRclone -SkipStorage, les bloquants Rclone/Stockage peuvent apparaitre.
Avec les options ci-dessus, ils sont ignores.

Autres bloquants locaux possibles :

    VAST_API_KEY / VAST_LOGIN
    TAILSCALE_AUTH_KEY
    TailscaleCLI
    TailscaleConnected
    DOCKER_IMAGE
    SUNSHINE_USER / SUNSHINE_PASS

Secrets / variables d'environnement a definir hors chat si besoin :

    $env:VAST_API_KEY = "..."
    $env:TAILSCALE_AUTH_KEY = "..."
    $env:SUNSHINE_USER = "..."
    $env:SUNSHINE_PASS = "..."

Image / template
----------------

Image choisie automatiquement par le script si l'image originale ne peut pas
recevoir les privileges requis :

    ghcr.io/games-on-whales/sunshine:edge

Image originale :

    ghcr.io/randbendhum/cloud-gaming-vm:latest

L'image suggeree "linuxserver/sunshine" n'existe pas.

Pour forcer l'image originale :

    $env:CLOUD_GAMING_KEEP_ORIGINAL_IMAGE = '1'

Pour choisir votre propre image :

    $env:DOCKER_IMAGE = "votre/image-docker:tag"

Une image custom / l'image Option B doit vraiment contenir Sunshine, Xvfb/Xorg
ou un serveur d'affichage headless, acces NVIDIA, et la configuration reseau
Tailscale si Tailscale doit tourner dans le conteneur.

-------------------------------------------------------------------
2) POUR LANCER L'INSTANCE
-------------------------------------------------------------------

a) Verifier qu'aucune instance n'est active
------------------------------------------

    vastai show instances -q

Doit retourner INSTANCE_COUNT=0 ou rien.

Si une ancienne instance tourne :

    vastai show instances
    vastai destroy instance <ID_ANCIENNE_INSTANCE>
    vastai show instances -q

b) Re-scanner une offre
-----------------------

Criteres obligatoires :

    dph_total <= 0.50
    effectiveDph <= 0.50
    verified
    VRAM >= 8 Go
    num_gpus=1
    disk >= 60
    matchingProjectFilters=true

Aide :

    vastai search offers --help

Vous pouvez lister les offres :

    vastai search offers

Puis reperez l'ID offre qui respecte les criteres ci-dessus.

Note : les champs exacts de recherche peuvent varier selon la version de la CLI
vastai. Si une requete filtree echoue, lister sans filtre puis verifier les
colonnes / champs manuellement.

c) Reperer l'ID offre
---------------------

Exemples d'IDs verifies dans un scan precedent, a re-scanner car disponibilite
et prix changent :

    64869314   1x RTX_4090   VRAM 49.1 Go   disk 1050   $/hr 0.4713   verified
    43688756   1x RTX_5090   VRAM 32.6 Go   disk 524    $/hr 0.4943   verified
    59247608   1x RTX_5060_Ti VRAM 16.3 Go  disk 154    $/hr 0.0929   verified
    58828322   1x RTX_5070_Ti VRAM 16.3 Go  disk 116    $/hr 0.1609   verified

Ne pas reutiliser une offre sans re-scanner sa disponibilite, son prix et ses
caracteristiques.

d) Copier la commande generee
-----------------------------

Dans la sortie du script, trouver :

    [COMMANDES - VASTAI CREATE - CORRIGEES]

Copier uniquement la commande vastai, pas les lignes informatives.

Remplacer <ID_RESCANNE> par l'ID offre re-scannee.
Le placeholder est quote : remplacer le contenu a l'interieur des quotes.

Commande type (adapter si le script imprime une version plus precise) :

    vastai create instance '<ID_RESCANNE>' `
      --image ghcr.io/games-on-whales/sunshine:edge `
      --disk 60 `
      --ssh `
      --env "-e TAILSCALE_AUTH_KEY=$env:TAILSCALE_AUTH_KEY" `
      --env "-e SUNSHINE_USER=$env:SUNSHINE_USER" `
      --env "-e SUNSHINE_PASS=$env:SUNSHINE_PASS" `
      --env "-e SETUP_MODE=1" `
      --env "-e AUTO_RUN_ONSTART=0" `
      --env "-e NVIDIA_VISIBLE_DEVICES=all" `
      --env "-e NVIDIA_DRIVER_CAPABILITIES=all" `
      --env "-e DISPLAY=:0"

Laisser les secrets en $env:... ; ne pas remplacer par des secrets affiches
dans le chat.

La creation reelle est une action payante et difficile a annuler : confirmer
l'offre, l'image, le disque, le prix max, la cap/le plafond, et INSTANCE_COUNT=0
avant execution.

-------------------------------------------------------------------
3) PREREQUIS OBLIGATOIRES CONTENEUR / INSTANCE
-------------------------------------------------------------------

L'image seule ne suffit pas. L'instance Vast.ai doit fournir :

    privileged
    CAP_SYS_ADMIN
    CAP_NET_ADMIN
    /dev/net/tun
    GPU passthrough reel NVIDIA (/dev/nvidia*)
    NVIDIA_VISIBLE_DEVICES=all
    NVIDIA_DRIVER_CAPABILITIES=all
    Xvfb + DISPLAY=:0
    OU serveur Xorg/Wayland valide
    OU socket Xorg monte dans /tmp/.X11-unix
    GPU runtime NVIDIA

Selon l'image, privileges / devices supplementaires peuvent etre necessaires :

    /dev/dri/*
    /dev/uinput
    /dev/input/event*
    PulseAudio / PipeWire sockets
    IPC shared

Comme la CLI standard :

    vastai create instance

n'expose pas, dans cette version, les flags :

    --cap-add
    --privileged
    --device
    --gpus

...le script peut selectionner une image, mais ne peut pas creer ces privileges
si Vast.ai ne les fournit pas.

Solutions si les privileges sont impossibles :

    - choisir un template Vast.ai avec privileged + GPU + Xorg/Xvfb + /dev/net/tun
    - choisir une instance type VM plutot que conteneur restreint
    - choisir une autre offre / plateforme cloud-gaming compatible
    - tester en local sur PC avec GPU NVIDIA
    - rester en Option A / image test reduite si seulement verifier GPU NVENC,
      ou accepter que Sunshine complet ne puisse pas demarrer

-------------------------------------------------------------------
3B) OPTION B TROUVEE : TEMPLATE VM VAST.AI
-------------------------------------------------------------------

Template verifie dans `vastai search templates` :

    name                 = Ubuntu 22.04 VM
    image                = docker.io/vastai/kvm
    extra_filters        = vms_enabled=true
    hash_id              = valeur imprimee par le script `VastVMTemplateHash`
    fallback hash verifie= bd5df81513efccd9b0751c72326acb9b

Le script verifie si ce template existe et ajoute :

    [COMMANDES - OPTION B - TEMPLATE VM VAST.AI]

Pourquoi ca contourne le blocage :
    Un template VM n'est pas un conteneur Docker restreint. Si l'offre a
    `vms_enabled`, la VM peut recevoir les privileges systeme necessaires.
    Le probleme n'est pas seulement l'image Sunshine ; ce sont les privileges
    conteneur `CAP_SYS_ADMIN`, `CAP_NET_ADMIN`, `/dev/net/tun`, GPU runtime,
    Xorg/Xvfb, etc. Sur VM, on peut les installer / configurer dans la VM.

Re-scanner une offre VM (lecture seule) :

    vastai search offers "vms_enabled==True num_gpus=1 verified=True"

Filtrer obligatoire :

    dph_total <= 0.50
    effectiveDph <= 0.50
    verified
    VRAM >= 8 Go
    num_gpus=1
    disk >= 60
    matchingProjectFilters=true

Commande type imprimee par le script (copier la version exacte imprimee) :

    vastai create instance '<ID_RESCANNE>' `
      --template_hash <HASH_IMPRIME_PAR_LE_SCRIPT> `
      --disk 60 `
      --ssh

Remplacer <ID_RESCANNE> par l'ID offre VM re-scannee.
Remplacer <HASH_IMPRIME_PAR_LE_SCRIPT> par la valeur `VastVMTemplateHash`
imprimee. Ne pas combiner `--image` et `--template_hash` pour ce template.

Dans la VM :

    - verifier acces root ;
    - verifier GPU NVIDIA (`nvidia-smi`, `/dev/nvidia*`) ;
    - installer les pilotes NVIDIA appropries si absents ;
    - installer Sunshine pour Ubuntu 22.04 en suivant la doc officielle Sunshine ;
    - installer Tailscale ;
    - creer un serveur d'affichage Xorg ou Xvfb, ou utiliser la session
      Ubuntu Desktop VM si disponible ;
    - definir DISPLAY / socket Xorg / Xvfb ;
    - lancer Sunshine ;
    - verifier Sunshine web `https://<IP_TAILSCALE_INSTANCE>:47990` ;
    - tester Moonlight depuis le PC local.

Ce template VM de base ne garantit pas que Sunshine soit deja installe.
Si l'offre retenue exige une image cloud-gaming VM avec Sunshine pre-installe,
choisir cette offre / template Vast.ai plutot que le template Ubuntu generique.

Verification a executer DANS le conteneur / VM
----------------------------------------

Le script imprime ces commandes. Exemples :

    command -v Xvfb >/dev/null 2>&1 && echo Xvfb=OK || echo Xvfb=UNSET
    test -n "$DISPLAY" && echo DISPLAY=OK || echo DISPLAY=UNSET
    test -w /dev/net/tun && echo TUN=OK || echo TUN=UNSET
    ls /dev/nvidia* >/dev/null 2>&1 && echo NVIDIA=OK || echo NVIDIA=UNSET
    capsh --print 2>/dev/null | grep -Ei "cap_sys_admin|cap_net_admin" || echo CAPS=UNSET

Erreurs Sunshine typiques si privileges / display / GPU manquent :

    Failed to gain CAP_SYS_ADMIN
    Unable to find display or encoder
    Video failed to find working encoder
    Qt: could not connect to display :0
    Encoder [vulkan] failed
    Encoder [vaapi] failed
    Encoder [software] failed

-------------------------------------------------------------------
4) TESTER MOONLIGHT / SUNSHINE
-------------------------------------------------------------------

Roles :

    Sunshine = serveur de streaming ; tourne sur l'instance Vast.ai
    Moonlight = client ; tourne sur votre PC local
    Le jeu tourne sur l'instance Vast.ai, pas sur votre PC local

Le flux :

    Votre PC local (Moonlight)
        -> Tailscale
        -> Instance Vast.ai (Sunshine + GPU + jeu)

Une fois l'instance lancee et Sunshine demarre :

1. Dans le conteneur / instance, recuperer l'IP Tailscale :

       tailscale status

   Reperez l'IP 100.x.y.z de l'instance.

2. Sur votre PC local, verifier que votre PC voit l'instance :

       tailscale status

3. Sunshine web UI :

       https://<IP_TAILSCALE_INSTANCE>:47990

   Identifiants : SUNSHINE_USER / SUNSHINE_PASS.
   Accepter / gerer le certificat auto-signe si Sunshine l'utilise.

4. Moonlight :

       Ajouter un hote
       Adresse / host : <IP_TAILSCALE_INSTANCE>

   Pas besoin de Moonlight "vers votre propre PC" : la cible est l'instance
   Vast.ai.

5. Tester :

   - affichage ;
   - clavier / souris ;
   - manette si disponible ;
   - son ;
   - latence ;
   - H264 / HEVC / AV1 + NVENC selon GPU et image ;
   - connexion Tailscale stable ;
   - stockage plus tard si Rclone/Stockage etait saute.

Si rien ne s'affiche, verifier dans l'ordre :

    - instance Vast.ai en cours et Sunshine lance
    - ports Sunshine ecoutent dans conteneur (ex: ss -tlnp | grep 47990)
    - IP Tailscale correcte
    - ACLs Tailscale / shields-up
    - DISPLAY / Xvfb / Xorg
    - GPU NVIDIA + NVENC disponibles
    - privileges CAP_SYS_ADMIN / CAP_NET_ADMIN si erreurs Sunshine

-------------------------------------------------------------------
5) FIN DE SESSION - DESTRUIRE
-------------------------------------------------------------------

L'instance cloud peut continuer a etre facturee si elle reste active.
Une pause/stop ne coupe pas forcement la facturation du rental/stockage.

Detruire apres test, apres confirmation explicite :

    vastai destroy instance <ID_INSTANCE>

Verifier :

    vastai show instances -q

Resultat attendu :

    INSTANCE_COUNT=0

Pause seulement si vous voulez conserver l'instance :

    vastai stop instance <ID_INSTANCE>

Note : avec stop, le stockage reste facture ; avec destroy, rental + storage
sont coupes. La destruction est difficile a annuler.

-------------------------------------------------------------------
6) COMMANDES INTERDITES / ERREURS COURANTES
-------------------------------------------------------------------

Ne pas coller dans PowerShell les lignes informatives du script telles que :

    [COMMANDES - FULL RUN]
    [COMMANDES - VASTAI CREATE - CORRIGEES]
    [OFFRE A RE-SCANNER]
    [FIN DE SESSION]
    ID re-scanne
    dph_total <= 0.50
    effectiveDph <= 0.50
    verified
    VRAM >= 8 Go
    num_gpus=1 disk=60
    matchingProjectFilters=true

Ces lignes sont du texte a lire, pas des commandes.

Seules les lignes suivantes sont des commandes :

    & .\Configure-VastSunshine.ps1 ...
    vastai ...
    cd ...

Erreurs PowerShell possibles si on colle trop de texte :

    L'opérateur « < » est réservé à une utilisation future.
    Condition manquante dans l'instruction if
    Nom manquant après le mot clé function
    ObjectNotFound : commande introuvable

Correction : ne coller que la commande voulue ; remplacer <ID_RESCANNE>,
<ID_INSTANCE>, <ID_OFFRE> par de vraies valeurs.

Etat initial deja verifie
-------------------------

Au moment de cette note :

    VAST_API_KEY=OK
    TAILSCALE_AUTH_KEY=OK
    SUNSHINE_USER=OK
    SUNSHINE_PASS=OK
    VAST_LOGIN=OK
    Moonlight=OK
    TailscaleCLI=OK
    TailscaleConnected=OK
    INSTANCE_COUNT=0
    DOCKER_IMAGE=OK
    DOCKER_IMAGE_RESOLVED=ghcr.io/games-on-whales/sunshine:edge

Tailscale local connecte :

    verifier avec `tailscale status`

Un premier conteneur deja cree avec l'image incompatible doit etre detruit
avant d'en recreer un autre. Changer DOCKER_IMAGE localement ne modifie pas
l'image d'une instance deja active.
