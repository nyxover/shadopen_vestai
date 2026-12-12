# Viewers web Vast.ai (sans Moonlight)

Les templates VM Vast.ai embarquent deja `portal-aio` :

| App | Port interne | Service |
|---|---|---|
| Instance Portal | 1111 | `portal.py` + Caddy |
| Selkies WebRTC Desktop Viewer | 6100 | `selkies-gstreamer` (127.0.0.1:16100), image + son |
| NoVNC Desktop Viewer | 6200 | `x11vnc` (:5900) + `websockify` (127.0.0.1:16200) |

Les ports publics sont donnes par l API du tunnel manager local
(`http://127.0.0.1:11112/get-direct-url/<port>`), et l acces demande le jeton
`OPEN_BUTTON_TOKEN` de `/etc/environment` (`?token=...`).

## Dans la VM

```bash
# detection seule : n installe et ne modifie rien
VIEWER_CHECK_ONLY=1 bash sunshine-vast-vm-setup.sh

# URLs avec le jeton en clair (sinon URLs sans jeton)
SHOW_PORTAL_TOKEN=1 VIEWER_CHECK_ONLY=1 bash sunshine-vast-vm-setup.sh

# sauter completement Sunshine (Selkies seulement)
VIEWER=selkies bash sunshine-vast-vm-setup.sh
```

Sortie attendue :

```
INSTANCE_PORTAL=OK
SELKIES=OK
NOVNC=OK
INSTANCE_PORTAL_URL=http://<ip-publique>:<port>/
SELKIES_URL=http://<ip-publique>:<port>/
NOVNC_URL=http://<ip-publique>:<port>/
VIEWER=both
```

## Depuis PowerShell

```powershell
# -Viewer both (defaut) | selkies | sunshine
.\Configure-VastSunshine.ps1 -Mode 2 -CheckOnly -Viewer selkies
```

La valeur est propagee aux instances creees via `--env "-e VIEWER=..."`.

## Notes

- Selkies capture le bureau PipeWire de l uid 1000 : si le son est muet,
  verifier le volume et la sortie par defaut dans Plasma (pas dans Sunshine).
- NoVNC est un secours image seule.
- L URL publique du portail est un tunnel Cloudflare ephemere : elle change a
  chaque redemarrage, d ou la lecture de `get-direct-url` / `get-quick-tunnel`.
- `VIEWER=selkies` n installe ni ne demarre Sunshine ; `VIEWER=both` garde les
  deux chemins.
- En mode `selkies`, le script ne touche a rien : il lit les ports et imprime les
  URLs (aucun apt, aucun Xorg, aucun Sunshine). C est le chemin rapide.

## Application Windows : dist/VastGamingSetup.exe

Assistant pas a pas pour n importe quel PC Windows 10/11. Il loue une VM Vast.ai,
la configure, puis affiche les URLs des viewers web.

Construction (PowerShell, ps2exe, deja dans `.tools/`) :

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\Build-VastGamingExe.ps1
```

Le script bash de la VM est injecte en base64 dans l exe : l exe est autonome
(un seul fichier a copier). Il faut seulement PowerShell 5.1 sur le PC cible
(present par defaut sous Windows 10/11).

Utilisation :

```powershell
.\dist\VastGamingSetup.exe                    # assistant complet
.\dist\VastGamingSetup.exe -CheckOnly         # verifie le PC, ne loue rien
.\dist\VastGamingSetup.exe -DryRun -Yes       # montre tout sans depenser
.\dist\VastGamingSetup.exe -Viewer selkies    # saute Sunshine
.\dist\VastGamingSetup.exe -MaxPrice 0.30     # plafond $/h
```

Etapes : prerequis -> cle API (saisie masquee, jamais ecrite sur disque) ->
viewer -> choix d offre -> creation -> SSH -> configuration VM -> URLs.

Options :

| Option | Effet |
|---|---|
| `-Viewer both\|selkies\|sunshine` | mode (demande si absent) |
| `-MaxPrice 0.50` | prix max $/h (defaut 0.50) |
| `-DiskGb 60` | disque (defaut 60) |
| `-OfferId 12345678` | impose une offre (sinon liste) |
| `-TemplateHash <hash>` | impose un template (sinon detection) |
| `-DryRun` | aucune commande payante |
| `-Yes` | pas de question (scripts) |
| `-CheckOnly` | verifications locales |
| `-NoArt` | pas de splash (logs propres) |
| `-ShowSplash` | affiche seulement le visuel (test) |

Le template est detecte automatiquement (`image==vastai/kvm`), en preferant
`Ubuntu 22.04 VM` avec GPU affiche et verification Vast.ai.

### Visuel (icone + splash)

`assets/splash.jpg` sert a deux choses au moment du build :

- **icone Windows** de l exe (16/32/48/64/128/256 px, `dist/VastGamingSetup.ico`) ;
- **splash** au demarrage : l image est reduite a 240 px de large, injectee en
  base64 dans l exe, puis redessinee en demi-blocs ANSI 24 bits. Les pixels
  presque noirs sont transparents, donc le visuel se fond dans le terminal.
  La taille s adapte a la fenetre (max 28 colonnes / hauteur - 14 lignes).

Pour changer de visuel : remplacer `assets/splash.jpg` et relancer le build.
Si aucun terminal couleur n est disponible, le rendu bascule en ASCII nuance.
L icone se voit dans l explorateur, la barre des taches et SmartScreen.

