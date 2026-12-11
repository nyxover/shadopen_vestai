---
name: vast-shadow-pc
description: Cherche, loue et configure une instance Vast.ai avec GPU NVIDIA pour un PC de jeu à distance (Sunshine + Moonlight + Tailscale). À utiliser quand l'utilisateur veut un GPU pas cher, un shadow PC, ou tester une instance Vast pour le streaming.
---

# Shadow PC à bas prix sur Vast.ai

## Objectif

Trouver l'instance la moins chère capable de faire tourner Sunshine (streaming vidéo) et Moonlight (client), la configurer, puis vérifier qu'elle est utilisable depuis la France.

## Règles absolues (coût et sécurité)

- Ne jamais créer d'instance sans confirmation explicite de l'utilisateur, avec l'offre choisie affichée : ID, GPU, prix $/h, pays, disque, reliability.
- Plafond par défaut : 0,077 $/h. Ne jamais proposer une offre au-dessus sans accord explicite.
- Ne jamais écrire la clé API Vast, ni le lien d'authentification Tailscale, dans un fichier ou dans un message. La clé doit être dans la variable d'environnement `VAST_API_KEY`.
- Ne jamais détruire une instance sans demande explicite. Arrêter une instance est sans risque et doit être fait immédiatement en cas d'échec ou de fin de session.
- Rappeler que le stockage reste facturé même instance arrêtée.
- Si une étape échoue deux fois de suite, s'arrêter et rendre la main à l'utilisateur.

## Prérequis

1. Vérifier que la CLI existe : `vastai --version`. Sinon, `pip install vastai` (dans un venv si nécessaire).
2. Vérifier la clé : `echo ${VAST_API_KEY:+OK}`. Si rien ne s'affiche, demander à l'utilisateur de définir `VAST_API_KEY`, sans la lui faire coller dans le chat.
3. Avant chaque commande, consulter son aide (`vastai search offers --help`, `vastai create instance --help`). Les syntaxes données ci-dessous peuvent avoir changé : suivre l'aide en cas de doute.

## Étape 1 : recherche

Recherche triée par prix, limitée à l'Europe et à des GPU acceptables :

```
vastai search offers 'gpu_name in [RTX_3070,RTX_3080,RTX_3090,RTX_4070,RTX_4080,RTX_4090] num_gpus=1 reliability > 0.98 verified=true disk_space >= 50 dph <= 0.077 geolocation in [FR,DE,NL,BE,ES,IT,GB,PL,SE,CH]' -o 'dph'
```

- Écarter les offres dont le nom contient « Laptop » : ce sont des versions portables, nettement moins performantes.
- Garder les 5 offres les moins chères qui passent les filtres.
- Si aucune ne passe, assouplir un filtre à la fois (d'abord le pays, puis la reliability à 0,95) et le dire à l'utilisateur. Ne jamais relever le plafond de prix sans accord.

Pour chaque offre retenue, afficher : ID, GPU, nombre de GPU, prix $/h, pays, disque, reliability, et le nombre de ports directs (`direct_port_count`).

## Étape 2 : choix et confirmation

Présenter les offres et demander laquelle louer. Si la fiche indique une machine virtuelle (KVM), la préférer : une VM dispose de `/dev/uinput` et `/dev/net/tun`, contrairement à la plupart des conteneurs. Si la fiche ne le dit pas, le test de l'étape 4 le révélera. Ne pas louer sans accord.

## Étape 3 : création

Après confirmation, créer l'instance avec SSH et au moins 60 Go de disque. Préférer une image Ubuntu avec pilote NVIDIA ou une image CUDA :

```
vastai create instance <OFFER_ID> --image <IMAGE> --disk 60 --ssh --direct
```

Noter l'ID retourné. Attendre que le statut passe à `running` avec `vastai show instances`, puis récupérer les infos de connexion SSH (sous-commande `ssh-url` ou équivalent selon `vastai --help`).

## Étape 4 : tests de compatibilité (bloquants)

Se connecter en SSH et lancer :

```
nvidia-smi
ls -l /dev/uinput /dev/net/tun /dev/dri 2>&1
ip link add dummy0 type dummy && ip link del dummy0 && echo "NET_ADMIN OK"
id
```

Critères obligatoires :
- `nvidia-smi` affiche un GPU avec au moins 8 Go de VRAM ;
- `/dev/uinput` existe (clavier et souris) ;
- `/dev/net/tun` existe ;
- `NET_ADMIN OK` est affiché.

Si un critère échoue : arrêter l'instance (`vastai stop instance <ID>`), expliquer le résultat à l'utilisateur et proposer une autre offre. Détruire seulement avec son accord. Ne pas tenter de contourner une restriction du noyau ou du conteneur.

## Étape 5 : installation du streaming

Une fois les tests passés, avancer étape par étape et vérifier chaque résultat avant de passer à la suivante :

1. Mettre à jour les paquets (`apt update && apt upgrade -y`) et confirmer `nvidia-smi`.
2. Installer Tailscale (`curl -fsSL https://tailscale.com/install.sh | sh`), puis `tailscale up`. Donner le lien d'authentification à l'utilisateur pour qu'il le valide lui-même.
3. Installer Sunshine en suivant la documentation officielle (https://docs.lizardbyte.dev/projects/sunshine) et le paquet correspondant à la distribution.
4. Créer un affichage virtuel utilisant la RTX pour que Sunshine ait une image à capturer : un serveur Xorg configuré sur le GPU, avec un écran virtuel (`nvidia-xconfig` ou équivalent). Lancer Sunshine une fois l'affichage actif, et vérifier avec ses logs.
5. Installer Steam uniquement si l'utilisateur le demande.
6. Ouvrir l'interface web de Sunshine (port 47990) via l'IP Tailscale, créer le compte administrateur, et noter le code PIN à saisir dans Moonlight.

## Étape 6 : rapport final

Donner à l'utilisateur :
- l'IP Tailscale de l'instance,
- le prix $/h et le coût estimé pour une heure de jeu,
- la commande pour arrêter l'instance après usage : `vastai stop instance <ID>`,
- la commande pour la détruire, à utiliser uniquement sur demande.

## Interdits

- Lancer une instance sans confirmation.
- Dépasser le plafond de prix.
- Afficher ou enregistrer la clé API ou le lien Tailscale.
- Détruire une instance sans demande explicite.
- Ignorer un test bloquant de l'étape 4.
