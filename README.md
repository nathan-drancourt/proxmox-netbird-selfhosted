```
  _   _      _   ____  _         _
 | \ | | ___| |_| __ )(_)_ __ __| |
 |  \| |/ _ \ __|  _ \| | '__/ _` |
 | |\  |  __/ |_| |_) | | | | (_| |
 |_| \_|\___|\__|____/|_|_|  \__,_|
```

# NetBird auto-hébergé : un script qui crée ton serveur VPN dans un LXC Proxmox VE

![Aperçu du projet proxmox-netbird-selfhosted](docs/banner.png)

**Ce script pour Proxmox VE crée un conteneur LXC et y installe un serveur [NetBird](https://netbird.io) complet : management, signal, relay, STUN, tableau de bord et Traefik avec certificat Let's Encrypt. Tu obtiens ton propre réseau privé WireGuard, sans compte cloud et sans les limites de l'offre gratuite (posture checks compris).**

Gratuit. Léger (2 Go de RAM suffisent). Pas besoin d'acheter un domaine : le script utilise `TON-IP.sslip.io` par défaut.

Inspiré de [community-scripts.org](https://community-scripts.org) · licence MIT

* * *

## Ce que tu obtiens

- Un LXC Debian non privilégié avec Docker (options `nesting` et `keyctl` déjà réglées).
- Le serveur NetBird officiel, installé par le script `getting-started.sh` de NetBird en mode sans question.
- Un certificat HTTPS Let's Encrypt renouvelé automatiquement par Traefik.
- La gestion des utilisateurs intégrée (Dex) : pas de fournisseur d'identité externe à installer.
- Toutes les fonctions de NetBird, y compris celles réservées à l'offre Business du cloud.

* * *

## Prérequis

| Élément | Détail |
|---|---|
| Hôte | Proxmox VE 8 ou plus récent, accès root |
| IP publique | une vraie IPv4 publique. Le script s'arrête si ta box est en CGNAT (IP en `100.64.0.0/10`) : prends alors un VPS |
| Ports | sur ta box, vers le LXC : **443/TCP** et **3478/UDP** |
| Domaine | facultatif. Par défaut `TON-IP.sslip.io`, qui pointe tout seul vers ton IP. Tu peux donner ton propre domaine |
| E-mail | obligatoire pour Let's Encrypt (avis d'expiration du certificat) |

* * *

## Installation

Sur l'hôte **Proxmox VE** (root) :

```
bash -c "$(wget -qLO - https://raw.githubusercontent.com/nathan-drancourt/proxmox-netbird-selfhosted/main/ct/netbird.sh)"
```

Le script :

1. trouve ton IP publique et propose le domaine `TON-IP.sslip.io` ;
2. propose un menu **Par défaut** ou **Avancé** (ID, IP, stockage, domaine) ;
3. crée le conteneur et affiche les règles NAT à créer sur ta box, puis attend que tu appuies sur Entrée ;
4. installe Docker et le serveur NetBird, puis vérifie le tableau de bord et le certificat.

**Conteneur par défaut :** nom `NetBird` · Debian (dernier modèle 12 ou 13) · non privilégié · 2 vCPU · 2 Gio de RAM · 10 Go · démarrage automatique.

> Choisis le mode **Avancé** et donne une **IP fixe** au conteneur (par exemple `192.168.1.50/24`), ou crée une réservation DHCP sur ta box : les règles NAT pointent vers cette IP.

Sans aucune question :

```
NETBIRD_LETSENCRYPT_EMAIL=toi@exemple.fr IP=192.168.1.50/24 GW=192.168.1.1 bash ct/netbird.sh --yes
```

Voir l'en-tête de `ct/netbird.sh` pour toutes les variables.

### Ouvrir les ports sur une Livebox

`https://192.168.1.1` → **Paramètres avancés → Réseau → NAT/PAT**. Choisis **Personnalisé** dans la liste des services, donne un nom en lettres et chiffres seulement (la Livebox refuse les tirets) et laisse **Toutes** dans IP externes autorisées :

| Nom | Port interne | Port externe | Protocole | Appareil |
|---|---|---|---|---|
| netbirdhttps | 443 | 443 | TCP | IP du LXC |
| netbirdstun | 3478 | 3478 | UDP | IP du LXC |

* * *

## Premiers pas

1. Ouvre `https://TON-DOMAINE/setup` et crée ton compte administrateur (la page n'existe que tant qu'aucun compte n'a été créé).
2. Dans **Setup Keys**, crée une clé.
3. Connecte tes appareils à **ton** serveur :

```
netbird up --management-url https://TON-DOMAINE --setup-key TA_CLE
```

Sur Windows, Android et iOS : **Settings → Management URL → `https://TON-DOMAINE`**.

Pour accéder à tout ton réseau local, installe NetBird sur une machine du réseau (un petit LXC suffit), puis déclare-la comme **routing peer** dans **Networks** avec ta plage, par exemple `192.168.1.0/24`.

* * *

## Bon à savoir

- **Depuis chez toi**, certaines box ne savent pas renvoyer vers ton propre domaine (NAT loopback). Ajoute alors dans ton DNS local (Pi-hole, AdGuard…) l'enregistrement `TON-DOMAINE → IP du LXC`.
- **Si ton IP publique change**, le nom `ANCIENNE-IP.sslip.io` ne pointe plus vers toi. Relance l'installation avec le nouveau nom ou passe à un vrai domaine avec DNS dynamique.
- Les informations utiles sont dans `/root/.credentials` du conteneur (droits 600).

* * *

## Mise à jour

```
pct enter <ctid>
cd /opt/netbird
docker compose pull && docker compose up -d
```

Sauvegarde d'abord `/opt/netbird` (ou fais un snapshot du LXC). Voir la [doc officielle de mise à jour](https://docs.netbird.io/selfhosted/maintenance/upgrade).

* * *

## Dépannage

| Symptôme | Piste |
|---|---|
| Certificat invalide | le port 443/TCP n'arrive pas au LXC : vérifie la règle NAT, puis `cd /opt/netbird && docker compose logs -f traefik` |
| Le tableau de bord ne répond pas | `cd /opt/netbird && docker compose ps` puis `docker compose logs` |
| Docker ne démarre pas | le LXC doit avoir `nesting=1,keyctl=1` (Options → Features) |
| Les clients se connectent mais pas en direct | le port 3478/UDP n'est pas ouvert : le trafic passe alors par le relay, plus lent |
| Page `/setup` introuvable | un compte existe déjà : utilise la page de connexion |

* * *

## Structure du dépôt

```
ct/netbird.sh               à lancer sur l'hôte Proxmox (crée le LXC)
install/netbird-install.sh  provisionnement dans le conteneur (Docker + NetBird)
```

## Licence

[MIT](LICENSE) © 2026 Nathan Drancourt. Aucune garantie. NetBird est un projet de NetBird GmbH, distribué sous ses propres licences.
