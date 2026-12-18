# shadopen_vestai — PC de jeu à distance sur Vast.ai

Assistant Windows qui loue une VM GPU sur Vast.ai et la rend jouable depuis
n'importe quel PC, sans client à installer : le bureau et le son passent par le
**viewer web Selkies** déjà fourni par les templates VM Vast.ai.

![Assistant Vast.ai Gaming Setup](assets/screenshot-setup.png)

## Téléchargement

**[VastGamingSetup.exe](https://github.com/nyxover/shadopen_vestai/releases/latest)** — Windows 10/11, un seul fichier, aucune installation.

> L'exécutable n'est pas signé : SmartScreen affiche « Windows a protégé votre
> PC ». Cliquer sur **Informations complémentaires → Exécuter quand même**.

## Ce que fait l'assistant

1. **Prérequis** — vérifie `vastai`, `ssh`, `scp` (propose `pip install vastai`).
2. **Clé API** — saisie masquée, gardée en mémoire pour la session seulement.
3. **Mode** — Selkies (navigateur, image + son) ou Sunshine + Moonlight.
4. **Offre** — liste les offres VM sous un prix max, triées par prix.
5. **Création** — lance l'instance sur le template `Ubuntu 22.04 VM`.
6. **Attente** — suit le statut Vast (`loading` → `running`) avec la durée.
7. **Configuration** — copie et exécute le script de setup dans la VM en SSH.
8. **Résultat** — affiche les URLs du portail, de Selkies et de NoVNC.

![Vérifications des prérequis](assets/screenshot-checks.png)

## Utilisation

```powershell
.\VastGamingSetup.exe                  # assistant complet
.\VastGamingSetup.exe -CheckOnly       # vérifie le PC, ne loue rien
.\VastGamingSetup.exe -DryRun -Yes     # déroule tout sans dépenser
.\VastGamingSetup.exe -Viewer selkies  # saute complètement Sunshine
```

| Option | Effet |
|---|---|
| `-Viewer both\|selkies\|sunshine` | mode de streaming (demandé si absent) |
| `-MaxPrice 0.50` | prix maximum en $/h (défaut : 0.50) |
| `-DiskGb 60` | taille du disque (défaut : 60 Go) |
| `-OfferId 12345678` | impose une offre au lieu de lister |
| `-TemplateHash <hash>` | impose un template au lieu de l'auto-détection |
| `-InstanceId 65494794` | **reprend une instance existante** (ne loue rien) |
| `-DryRun` | aucune commande payante n'est exécutée |
| `-Yes` | aucune question (scripts, CI) |
| `-CheckOnly` | vérifications locales uniquement |
| `-NoArt` | désactive le splash (logs propres) |
| `-ShowSplash` | affiche seulement le visuel |

### Reprendre une session

Une instance Vast continue de facturer même si l'assistant est fermé. Pour la
réutiliser sans re-louer :

```powershell
.\VastGamingSetup.exe -InstanceId 65494794 -Viewer selkies
```

### Arrêter / détruire

```powershell
vastai show instances              # statut et prix
vastai stop instance <ID>          # arrête la facture GPU (disque conservé)
vastai destroy instance <ID>       # supprime tout
```

Le stockage reste facturé quand l'instance est arrêtée.

## Pourquoi le viewer web et pas Moonlight

Les templates VM Vast.ai embarquent déjà `portal-aio` :

| Application | Port interne | Contenu |
|---|---|---|
| Instance Portal | 1111 | page « Applications » |
| Selkies WebRTC Desktop Viewer | 6100 | bureau + son, faible latence |
| NoVNC Desktop Viewer | 6200 | secours, image seule |

Selkies s'ouvre dans le navigateur : rien à installer, et le son vient du
PipeWire du bureau (uid 1000). Sur cette VM, Sunshine restait bloqué en
`RTSP ANNOUNCE` (erreur Moonlight 10060) et les versions récentes exigent un
pilote NVIDIA plus récent que celui du template — d'où ce choix par défaut.

Détails et options : [`VIEWERS.md`](VIEWERS.md).

## Script VM (`sunshine-vast-vm-setup.sh`)

Le même travail en bash, utilisable directement dans une VM :

```bash
# détection seule : ne modifie rien
VIEWER_CHECK_ONLY=1 bash sunshine-vast-vm-setup.sh

# URLs avec le jeton du portail (sinon URLs sans jeton)
SHOW_PORTAL_TOKEN=1 VIEWER_CHECK_ONLY=1 bash sunshine-vast-vm-setup.sh

# mode rapide : aucune installation, juste les viewers web
VIEWER=selkies bash sunshine-vast-vm-setup.sh

# installation complète Sunshine + Tailscale + Moonlight
VIEWER=both bash sunshine-vast-vm-setup.sh
```

Sortie :

```
INSTANCE_PORTAL_URL=http://<ip-publique>:<port>/
SELKIES_URL=http://<ip-publique>:<port>/
NOVNC_URL=http://<ip-publique>:<port>/
VIEWER=selkies
```

Les ports publics changent à chaque redémarrage : ils sont lus depuis
`http://127.0.0.1:11112/get-direct-url/<port>`, et le jeton d'accès est
`OPEN_BUTTON_TOKEN` dans `/etc/environment`.

## Compiler l'exécutable

Le script bash de la VM est injecté en base64 : l'exe est autonome.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\Build-VastGamingExe.ps1
```

Prérequis de build : Windows PowerShell 5.1, le module [ps2exe](https://github.com/MScholtes/PS2EXE)
(dans `.tools/`, téléchargé par `ps2exe.nupkg`).

`assets/splash.jpg` sert à la fois d'icône Windows (16 → 256 px) et de splash
console, redessiné en demi-blocs ANSI 24 bits. Remplacer ce fichier puis
relancer le build suffit pour changer le visuel.

## Structure

```
dist/VastGamingSetup.exe        exécutable prêt à l'emploi
tools/VastGamingSetup.ps1       source de l'assistant
tools/Build-VastGamingExe.ps1   build (icône, splash, ps2exe)
sunshine-vast-vm-setup.sh       script exécuté dans la VM
Configure-VastSunshine.ps1      configuration/création via la CLI Vast.ai
VIEWERS.md                      viewers web, ports et options
assets/                         visuel + captures
```

## Sécurité et coûts

- La clé API n'est ni affichée, ni écrite sur disque, ni passée en argument.
- Aucune instance n'est créée sans confirmation explicite.
- Une instance louée coûte de l'argent **même sans être utilisée** : penser à
  `vastai stop instance` en fin de session.
- Le portail est protégé par un jeton dans l'URL ; ne pas partager le lien.

## Soutien

☕ Soutenir le projet : https://ko-fi.com/nyxover
