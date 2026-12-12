#!/usr/bin/env bash
# sunshine-vast-vm-setup.sh
# VM cible : Ubuntu 22.04 Vast.ai, template VM vms_enabled, GPU NVIDIA.
# Usage dans la VM en root :
#   bash sunshine-vast-vm-setup.sh
#
# Optionnel :
#   export TAILSCALE_AUTH_KEY='...'     # ne pas coller le secret dans le chat
#   export SUNSHINE_USER='...'          # identifiants Sunshine si supportes / renseignes
#   export SUNSHINE_PASS='...'
#   export DESTROY_INSTANCE=1           # proposer destruction apres test Moonlight
#   export INSTANCE_ID='...'            # ID instance Vast.ai ; sinon CONTAINER_ID/VAST_CONTAINER_ID
#   export VAST_API_KEY='...'           # si vastai n'est pas deja authentifie
#   export SUNSHINE_DEB_URL='...'       # override image/package si necessaire
#   export VIEWER=both                  # both (defaut) | selkies | sunshine
#                                       # selkies = viewers web Vast deja presents, pas de Sunshine

set -Eeuo pipefail

LOG() { printf '\n[sunshine-setup] %s\n' "$*"; }
WARN() { printf '\n[sunshine-setup][WARN] %s\n' "$*" >&2; }
FAIL() { printf '\n[sunshine-setup][ERROR] %s\n' "$*" >&2; exit 1; }

print_secret_presence() {
    local name="$1"
    local value
    value="$(printenv "$name" 2>/dev/null)" || value=""
    if [ -n "$value" ]; then printf '%s=OK\n' "$name"; else printf '%s=UNSET\n' "$name"; fi
}

# ---------------------------------------------------------------------------
# Viewers web Vast.ai (portal-aio) : Selkies WebRTC, noVNC, Instance Portal.
# Deja presents sur les templates VM Vast.ai ; souvent plus rapide a utiliser
# qu'une installation Sunshine + Moonlight.
# ---------------------------------------------------------------------------

VIEWER_MODE="${VIEWER:-both}"
PORTAL_API="http://127.0.0.1:11112"

port_listening() {
    ss -tln 2>/dev/null | grep -q ":$1 "
}

portal_token() {
    local token="${OPEN_BUTTON_TOKEN:-}"
    if [ -z "$token" ] && [ -r /etc/environment ]; then
        token="$(grep -m1 '^OPEN_BUTTON_TOKEN=' /etc/environment | cut -d= -f2- | tr -d '"' | tr -d "'")"
    fi
    printf '%s' "$token"
}

portal_direct_url() {
    local port="$1" url=""
    if command -v curl >/dev/null 2>&1; then
        url="$(curl -fsS --max-time 3 "$PORTAL_API/get-direct-url/$port" 2>/dev/null \
            | sed -n 's/.*"result":"\([^"]*\)".*/\1/p')"
    fi
    printf '%s' "$url"
}

portal_url_with_token() {
    local url="$1" token="$2"
    [ -n "$url" ] || return 0
    if [ -n "$token" ] && [ "${SHOW_PORTAL_TOKEN:-0}" = "1" ]; then
        printf '%s/?token=%s' "${url%/}" "$token"
    else
        printf '%s/' "${url%/}"
    fi
}

detect_web_viewers() {
    LOG "0) Viewers web Vast.ai (portal-aio)"

    local token portal selkies novnc
    token="$(portal_token)"

    if [ -n "$token" ]; then echo "PORTAL_TOKEN=OK"; else echo "PORTAL_TOKEN=UNSET"; fi

    if port_listening 1111; then echo "INSTANCE_PORTAL=OK"; else echo "INSTANCE_PORTAL=UNSET"; fi
    if port_listening 6100; then echo "SELKIES=OK"; else echo "SELKIES=UNSET"; fi
    if port_listening 6200; then echo "NOVNC=OK"; else echo "NOVNC=UNSET"; fi
    if port_listening 5900; then echo "X11VNC=OK"; else echo "X11VNC=UNSET"; fi

    portal="$(portal_direct_url 1111)"
    selkies="$(portal_direct_url 6100)"
    novnc="$(portal_direct_url 6200)"

    if [ -n "$portal" ]; then printf 'INSTANCE_PORTAL_URL=%s\n' "$(portal_url_with_token "$portal" "$token")"; fi
    if [ -n "$selkies" ]; then printf 'SELKIES_URL=%s\n' "$(portal_url_with_token "$selkies" "$token")"; fi
    if [ -n "$novnc" ]; then printf 'NOVNC_URL=%s\n' "$(portal_url_with_token "$novnc" "$token")"; fi

    printf 'VIEWER=%s\n' "$VIEWER_MODE"
    echo "PORTAL_TOKEN_PARAM=OPEN_BUTTON_TOKEN (/etc/environment)"
    if [ "${SHOW_PORTAL_TOKEN:-0}" != "1" ]; then
        echo 'URLS_SANS_TOKEN=OK ; SHOW_PORTAL_TOKEN=1 pour imprimer ?token=<OPEN_BUTTON_TOKEN>'
    fi
}

show_viewer_steps() {
    LOG "Viewers web : streaming navigateur, sans Moonlight"

    cat <<EOF
Chemin le plus rapide quand le template est une VM Vast.ai avec portal-aio :

  1. Ouvrir INSTANCE_PORTAL_URL affiche ci-dessus puis ajouter ?token=<OPEN_BUTTON_TOKEN>
     (le jeton est deja dans l URL du portail Vast.ai affichee dans le navigateur).
  2. Applications -> "Launch Application" :
     - Selkies WebRTC Desktop Viewer : recommande, image + son, faible latence.
     - NoVNC Desktop Viewer : secours, image seule (pas d audio).
  3. Son Selkies : capture du bureau PipeWire (uid 1000). Si muet, verifier le
     volume et la sortie par defaut dans la barre Plasma de la VM.

Sunshine reste disponible en parallele si installe (SUNSHINE_URL ci-dessus).
Pour ignorer totalement Sunshine sur cette instance : VIEWER=selkies bash $0
EOF
}


require_root() {
    [ "$(id -u)" -eq 0 ] || FAIL "Lancer en root. Re-run : sudo -E bash $0"
}

check_os() {
    if [ ! -r /etc/os-release ]; then WARN "/etc/os-release introuvable."; return; fi
    # shellcheck disable=SC1091
    . /etc/os-release
    printf 'OS=%s %s\n' "${ID:-unknown}" "${VERSION_ID:-unknown}"
    if [ "${ID:-}" != "ubuntu" ] || [ "${VERSION_ID:-}" != "22.04" ]; then
        WARN "Cible prevue : Ubuntu 22.04. Continuer avec prudence."
    fi
}

apt_install() {
    DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}

install_base_packages() {
    LOG "Paquets systeme / Xvfb / Xorg / audio"
    apt-get update
    apt_install \
        ca-certificates curl wget gnupg lsb-release sudo \
        xvfb xserver-xorg xserver-xorg-video-dummy x11-xserver-utils x11-utils xinit openbox \
        pulseaudio pulseaudio-utils \
        ubuntu-drivers-common \
        libcap2-bin iproute2 iptables
}

check_container_privileges() {
    LOG "Verifier privileges VM / conteneur"

    if [ -c /dev/net/tun ]; then echo "TUN=OK"; else echo "TUN=UNSET"; fi
    if [ -w /dev/net/tun ]; then echo "TUN_WRITABLE=OK"; else echo "TUN_WRITABLE=UNSET"; fi

    if command -v capsh >/dev/null 2>&1; then
        if capsh --print 2>/dev/null | grep -Eiq 'cap_sys_admin'; then echo "CAP_SYS_ADMIN=OK"; else echo "CAP_SYS_ADMIN=UNSET"; fi
        if capsh --print 2>/dev/null | grep -Eiq 'cap_net_admin'; then echo "CAP_NET_ADMIN=OK"; else echo "CAP_NET_ADMIN=UNSET"; fi
    else
        echo "CAPSH=UNSET ; impossible de verifier CAP_SYS_ADMIN / CAP_NET_ADMIN"
    fi
}

check_nvidia_gpu() {
    LOG "1) Verifier acces root + GPU NVIDIA"

    if compgen -G "/dev/nvidia*" >/dev/null; then
        echo "NVIDIA_DEVICES=OK"
        ls -l /dev/nvidia* || true
    else
        echo "NVIDIA_DEVICES=UNSET"
        WARN "Aucun /dev/nvidia*. L'instance n'a pas GPU passthrough NVIDIA ou pilotes non initialises."
    fi

    if command -v nvidia-smi >/dev/null 2>&1; then
        if nvidia-smi; then
            echo "NVIDIA_SMI=OK"
            return 0
        fi
    fi

    echo "NVIDIA_SMI=UNSET"
    return 1
}

try_install_nvidia_drivers() {
    if ! compgen -G "/dev/nvidia*" >/dev/null; then
        WARN "Impossible de reparer sans /dev/nvidia*. Choisir une offre VM avec GPU passthrough."
        return 1
    fi

    LOG "2) Tenter installation pilotes NVIDIA avec ubuntu-drivers"
    apt-get update || true
    apt_install ubuntu-drivers-common || true
    if command -v ubuntu-drivers >/dev/null 2>&1; then
        ubuntu-drivers autoinstall || WARN "ubuntu-drivers autoinstall a echoue."
    else
        WARN "ubuntu-drivers introuvable."
    fi

    if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
        echo "NVIDIA_SMI=OK"
        return 0
    fi

    WARN "nvidia-smi echoue encore. Un reboot peut etre requis : reboot ; puis re-run ce script."
    WARN "Verifier aussi version pilote vs GPU, kernel headers, secure boot, et modules NVIDIA."
    return 1
}

install_sunshine() {
    LOG "3) Installer Sunshine pour Ubuntu 22.04 depuis repo officiel Sunshine"

    if command -v sunshine >/dev/null 2>&1; then
        echo "SUNSHINE_INSTALLED=OK"
        sunshine --version 2>/dev/null || true
        return 0
    fi

    if [ -n "${SUNSHINE_DEB_URL:-}" ]; then
        # Optionnel : paquet .deb Ubuntu 22.04 officiel/verifie fourni par l'utilisateur.
        local tmp_deb
        tmp_deb="$(mktemp /tmp/sunshine.XXXXXX.deb)"
        curl -fL "$SUNSHINE_DEB_URL" -o "$tmp_deb"
        apt_install "$tmp_deb" || { apt-get update; apt_install "$tmp_deb"; }
        rm -f "$tmp_deb"
    else
        # Doc officielle Sunshine Debian/Ubuntu : repo Cloudsmith stable + apt install sunshine.
        local repo_script
        repo_script="$(mktemp /tmp/sunshine-cloudsmith.XXXXXX.sh)"
        curl -1sLf 'https://dl.cloudsmith.io/public/lizardbyte/stable/cfg/setup/bash.deb.sh' -o "$repo_script"
        bash "$repo_script"
        rm -f "$repo_script"
        apt-get update
        apt_install sunshine
    fi

    command -v sunshine >/dev/null 2>&1 || FAIL "Sunshine installe mais binaire 'sunshine' introuvable."
    echo "SUNSHINE_INSTALLED=OK"
}

install_tailscale() {
    LOG "4) Installer Tailscale"

    if command -v tailscale >/dev/null 2>&1; then
        echo "TAILSCALE_INSTALLED=OK"
    else
        local ts_script
        ts_script="$(mktemp /tmp/tailscale-install.XXXXXX.sh)"
        curl -fsSL https://tailscale.com/install.sh -o "$ts_script"
        sh "$ts_script"
        rm -f "$ts_script"
    fi
}

start_tailscaled() {
    LOG "Demarrer tailscaled"

    if command -v systemctl >/dev/null 2>&1 && systemctl list-units >/dev/null 2>&1; then
        systemctl enable --now tailscaled || true
    else
        mkdir -p /var/run/tailscale /var/lib/tailscale
        if ! pgrep -x tailscaled >/dev/null 2>&1; then
            nohup tailscaled >/tmp/tailscaled.log 2>&1 &
            sleep 2
        fi
    fi
}

connect_tailscale() {
    if tailscale status >/dev/null 2>&1; then
        echo "TAILSCALE_CONNECTED=OK"
    elif [ -n "${TAILSCALE_AUTH_KEY:-}" ]; then
        tailscale up --authkey="$TAILSCALE_AUTH_KEY" --accept-routes=false
        echo "TAILSCALE_CONNECTED=OK"
    else
        echo "TAILSCALE_CONNECTED=UNSET"
        print_secret_presence TAILSCALE_AUTH_KEY
        echo "Auth manuelle requise. Ne pas afficher la cle."
        echo "Exemple sans valeur reelle : tailscale up --authkey=<CLE_TAILSCALE> --accept-routes=false"
        echo "Verifier ensuite : tailscale status"
    fi

    tailscale status || true
}

start_display() {
    LOG "5) Creer / verifier Xorg / Xvfb / session bureau, DISPLAY, socket Xorg"

    export DISPLAY="${DISPLAY:-:0}"
    echo "DISPLAY=$DISPLAY"

    mkdir -p /tmp/.X11-unix
    chmod 1777 /tmp/.X11-unix || true

    if command -v xdpyinfo >/dev/null 2>&1 && xdpyinfo -display "$DISPLAY" >/dev/null 2>&1; then
        echo "DISPLAY=OK"
    elif command -v Xvfb >/dev/null 2>&1; then
        echo "DISPLAY=UNSET ; demarrage Xvfb"
        Xvfb "$DISPLAY" -screen 0 1920x1080x24 -nolisten tcp >/tmp/xvfb-sunshine.log 2>&1 &
        sleep 3
        xhost +SI:localuser:root >/dev/null 2>&1 || true
    else
        WARN "Xvfb introuvable et aucun DISPLAY valide."
    fi

    if command -v xdpyinfo >/dev/null 2>&1; then
        xdpyinfo -display "$DISPLAY" >/dev/null 2>&1 && echo "XDPYINFO=OK" || echo "XDPYINFO=UNSET"
    fi

    if command -v openbox >/dev/null 2>&1; then
        if ! pgrep -x openbox >/dev/null 2>&1; then
            nohup openbox >/tmp/openbox-sunshine.log 2>&1 &
        fi
    fi

    echo "Note NVIDIA : Xvfb aide a creer DISPLAY, mais NVENC + rendu GPU peuvent exiger Xorg NVIDIA ou session bureau NVIDIA."
}

start_sunshine() {
    LOG "6) Lancer Sunshine"

    if pgrep -x sunshine >/dev/null 2>&1; then
        echo "SUNSHINE_RUNNING=OK"
    else
        nohup sunshine >/tmp/sunshine.log 2>&1 &
        sleep 5
    fi

    if command -v ss >/dev/null 2>&1; then
        if ss -tln | grep -q ':47990'; then echo "SUNSHINE_PORT_47990=OK"; else echo "SUNSHINE_PORT_47990=UNSET"; fi
    fi

    echo 'Logs Sunshine : /tmp/sunshine.log'
    echo 'Inspection manuelle sans afficher de secrets ; verifier Sunshine web UI Troubleshooting si besoin.'
}

get_tailscale_ip() {
    if command -v tailscale >/dev/null 2>&1; then
        tailscale ip -4 2>/dev/null | head -n 1 || true
    fi
}

show_moonlight_steps() {
    LOG "7-8) Ouvrir Sunshine + tester Moonlight"

    local ip
    ip="$(get_tailscale_ip)" || ip=""
    ip="${ip:-<IP_TAILSCALE_INSTANCE>}"

    cat <<EOF
IP_TAILSCALE_INSTANCE=$ip
SUNSHINE_URL=https://$ip:47990

Sunshine web UI :
  https://$ip:47990
Identifiants :
  SUNSHINE_USER / SUNSHINE_PASS si deja configures ; sinon creer username/password dans Sunshine web UI.
  SUNSHINE_USER=$(if [ -n "${SUNSHINE_USER:-}" ]; then echo OK; else echo UNSET; fi)
  SUNSHINE_PASS=$(if [ -n "${SUNSHINE_PASS:-}" ]; then echo OK; else echo UNSET; fi)
  Aucun secret n'est affiche.

Moonlight sur votre PC local :
  1. Ajouter un hote.
  2. Adresse / host : $ip
  3. Confirmer / approuver le PIN dans Sunshine web UI si demande.
  4. Tester affichage, clavier/souris, manette, son, latence, encodage NVENC/H264 ou disponible.
EOF
}

maybe_destroy_instance() {
    LOG "9) Fin de session / destruction"

    local instance_id="${INSTANCE_ID:-${CONTAINER_ID:-${VAST_CONTAINER_ID:-}}}"

    cat <<EOF
Depuis PowerShell local, apres test Moonlight, si necessaire :

  vastai destroy instance <ID_INSTANCE>
  vastai show instances -q

INSTANCE_COUNT=0 attendu.
EOF

    if [ "${DESTROY_INSTANCE:-0}" != "1" ]; then
        echo "Destruction non executee. Pour activer : DESTROY_INSTANCE=1 bash $0"
        echo "Confirmation explicite requise : tapez OUI."
        return 0
    fi

    echo "Mode DESTROY_INSTANCE=1. Confirmation explicite requise."
    if [ -n "$instance_id" ]; then echo "INSTANCE_ID=OK"; else echo "INSTANCE_ID=UNSET"; fi
    print_secret_presence VAST_API_KEY

    local confirm=""
    read -r -p "Test Moonlight termine ? Tapez OUI pour vastai destroy instance <ID_INSTANCE> : " confirm || true
    if [ "$confirm" != "OUI" ]; then
        echo "Destruction annulee."
        return 0
    fi

    if [ -z "$instance_id" ]; then
        read -r -p "ID instance Vast.ai a detruire : " instance_id || true
    fi
    [ -n "$instance_id" ] || FAIL "ID instance vide ; destruction annulee."

    if ! command -v vastai >/dev/null 2>&1; then
        WARN "vastai CLI introuvable dans la VM. Utiliser PowerShell local : vastai destroy instance $instance_id"
        return 0
    fi

    vastai destroy instance "$instance_id"
    vastai show instances -q || true
    echo "Verifier INSTANCE_COUNT=0."
}

main() {
    require_root
    check_os
    print_secret_presence TAILSCALE_AUTH_KEY
    print_secret_presence SUNSHINE_USER
    print_secret_presence SUNSHINE_PASS

    if [ "${VIEWER_CHECK_ONLY:-0}" = "1" ]; then
        detect_web_viewers
        show_viewer_steps
        return 0
    fi

    if [ "$VIEWER_MODE" = "selkies" ]; then
        # Mode rapide : un template VM Vast.ai fournit deja bureau + Selkies.
        # Rien a installer, donc rien a casser.
        LOG "Mode rapide Selkies : aucune installation locale necessaire"
        detect_web_viewers
        show_viewer_steps
        if ! port_listening 6100; then
            WARN "Selkies absent sur cette instance. Portal-aio n'est pas installe."
            WARN "Utiliser le template 'Ubuntu 22.04 VM', ou relancer avec VIEWER=both."
        fi
        echo "SUNSHINE_INSTALLED=SKIPPED (VIEWER=selkies)"
        echo "SUNSHINE_RUNNING=SKIPPED (VIEWER=selkies)"
        return 0
    fi

    install_base_packages
    check_container_privileges
    detect_web_viewers

    if check_nvidia_gpu; then
        :
    else
        try_install_nvidia_drivers || true
    fi

    install_sunshine
    install_tailscale
    start_tailscaled
    connect_tailscale
    start_display
    start_sunshine
    show_viewer_steps
    show_moonlight_steps

    if [ "${SKIP_MOONLIGHT_PROMPT:-0}" != "1" ]; then
        echo
        read -r -p "Apres test Moonlight, appuyer Entree pour la fin de session..." _ || true
    fi

    maybe_destroy_instance
}

main "$@"
