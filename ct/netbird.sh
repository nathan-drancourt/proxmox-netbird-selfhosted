#!/usr/bin/env bash
# Crée un LXC Debian qui héberge un serveur NetBird complet (management, signal, relay,
# tableau de bord, Traefik avec certificat Let's Encrypt) sur un hôte Proxmox VE.
# À lancer en root sur l'hôte Proxmox :
#   bash ct/netbird.sh
#
# Variables d'environnement utiles (toutes optionnelles) :
#   CTID CT_NAME CORES RAM DISK STORAGE TPL_STORAGE BRIDGE IP GW DNS
#   NETBIRD_DOMAIN NETBIRD_LETSENCRYPT_EMAIL  NETBIRD_REPO_RAW  NETBIRD_REPO_BRANCH
# Options : --yes (aucune question, valeurs par défaut ou variables)
set -Eeuo pipefail

REPO_BRANCH="${NETBIRD_REPO_BRANCH:-main}"
REPO_RAW="${NETBIRD_REPO_RAW:-https://raw.githubusercontent.com/nathan-drancourt/proxmox-netbird-selfhosted/${REPO_BRANCH}}"

AUTHOR="nathan-drancourt"
REPO_URL="https://github.com/nathan-drancourt/proxmox-netbird-selfhosted"
DEFAULT_NAME="NetBird"

msg()  { printf '\033[1;34m[netbird]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ ok ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[attention]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[erreur]\033[0m %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "À lancer en root sur l'hôte Proxmox."
if ! { command -v pct >/dev/null 2>&1 && command -v pveam >/dev/null 2>&1; }; then
  die "Ce script doit tourner sur un hôte Proxmox VE."
fi

YES=0      # 1 = aucune question (option --yes ou choix « Par défaut » du menu)
YES_CLI=0  # 1 = option --yes passée en ligne de commande : vraiment aucune question
for a in "$@"; do
  case "$a" in
    --yes|-y) YES=1; YES_CLI=1 ;;
    -h|--help) sed -n '2,11p' "$0" 2>/dev/null || true; exit 0 ;;
  esac
done

is_tty() { [[ -t 0 ]]; }

# ask VAR "Question" "défaut" [force] : pose la question sauf en mode --yes ou sans terminal.
# Avec « force », la question est posée même après le choix « Par défaut » du menu.
ask() {
  local var=$1 q=$2 def=$3 force=${4:-} val
  if [[ $YES_CLI -eq 1 ]] || ! is_tty || { [[ $YES -eq 1 ]] && [[ -z "$force" ]]; }; then
    printf -v "$var" '%s' "${!var:-$def}"
    return
  fi
  read -r -p "$q [${!var:-$def}] : " val || true
  printf -v "$var" '%s' "${val:-${!var:-$def}}"
}

valid_name()   { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]]; }
valid_email()  { [[ "$1" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]]; }
valid_domain() { [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,}$ ]]; }

# Une IP en 100.64.0.0/10 signifie que la box est derrière un CGNAT : rien ne peut entrer.
is_cgnat() {
  local a b
  IFS=. read -r a b _ _ <<<"$1"
  [[ "$a" == 100 && "$b" -ge 64 && "$b" -le 127 ]]
}

public_ip() {
  local url ip
  for url in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com; do
    ip=$(curl -4 -fsS --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]') || true
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] && { echo "$ip"; return 0; }
  done
  return 1
}

# ---------- Valeurs par défaut ----------
first_storage() { pvesm status --content "$1" 2>/dev/null | awk 'NR>1 && $3=="active" {print $1}' ; }

DEF_CTID=$(pvesh get /cluster/nextid 2>/dev/null || echo 300)
DEF_STORAGE=$(first_storage rootdir | grep -x 'local-lvm' || first_storage rootdir | head -1)
DEF_TPL_STORAGE=$(first_storage vztmpl | grep -x 'local' || first_storage vztmpl | head -1)
[[ -n "$DEF_STORAGE" ]] || die "Aucun stockage compatible rootdir trouvé."
[[ -n "$DEF_TPL_STORAGE" ]] || die "Aucun stockage compatible vztmpl trouvé."

CTID="${CTID:-}" CT_NAME="${CT_NAME:-}"
CORES="${CORES:-}" RAM="${RAM:-}" DISK="${DISK:-}"
STORAGE="${STORAGE:-}" TPL_STORAGE="${TPL_STORAGE:-}" BRIDGE="${BRIDGE:-}"
IP="${IP:-}" GW="${GW:-}" DNS="${DNS:-}"
NB_DOMAIN="${NETBIRD_DOMAIN:-}"
NB_EMAIL="${NETBIRD_LETSENCRYPT_EMAIL:-}"

cat <<'BANNER'

  _   _      _   ____  _         _
 | \ | | ___| |_| __ )(_)_ __ __| |
 |  \| |/ _ \ __|  _ \| | '__/ _` |
 | |\  |  __/ |_| |_) | | | | (_| |
 |_| \_|\___|\__|____/|_|_|  \__,_|   Serveur NetBird auto-hébergé pour Proxmox VE

BANNER
printf '  Créé par \033[1m%s\033[0m  ·  licence MIT\n  %s\n\n' "$AUTHOR" "$REPO_URL"

# ---------- IP publique et domaine ----------
msg "Recherche de ton IP publique"
PUB_IP=$(public_ip) || die "Impossible de trouver l'IP publique (accès Internet de l'hôte à vérifier)."
if is_cgnat "$PUB_IP"; then
  die "IP publique ${PUB_IP} : ta box est derrière un CGNAT, un serveur à la maison ne sera pas joignable. Utilise un VPS."
fi
ok "IP publique : ${PUB_IP}"
DEF_DOMAIN="${PUB_IP//./-}.sslip.io"

# Menu Par défaut / Avancé (comme community-scripts)
if [[ $YES -eq 0 ]] && is_tty && command -v whiptail >/dev/null 2>&1; then
  MODE=$(whiptail --backtitle "NetBird self-hosted · par ${AUTHOR}" --title "Serveur NetBird" \
    --menu "Choisis le mode d'installation :" 14 74 3 \
    1 "Par défaut (DHCP, 2 vCPU, 2 Gio, 10 Go, domaine ${DEF_DOMAIN})" \
    2 "Avancé (je choisis chaque paramètre)" \
    3 "Annuler" 3>&1 1>&2 2>&3) || exit 0
  [[ "$MODE" == "3" ]] && exit 0
  [[ "$MODE" == "1" ]] && YES=1
fi

msg "Configuration du conteneur (Entrée = valeur par défaut)"
ask CTID        "ID du conteneur"                         "$DEF_CTID"
ask CT_NAME     "Nom du conteneur (Entrée = garder ${DEFAULT_NAME})" "$DEFAULT_NAME" force
while ! valid_name "$CT_NAME"; do
  if [[ $YES_CLI -eq 1 ]] || ! is_tty; then die "Nom invalide : $CT_NAME (lettres, chiffres et tirets seulement)."; fi
  echo "Nom invalide : lettres, chiffres et tirets seulement, sans tiret au début ni à la fin, 63 caractères au plus." >&2
  CT_NAME=""
  ask CT_NAME   "Nom du conteneur (Entrée = garder ${DEFAULT_NAME})" "$DEFAULT_NAME" force
done
ask CORES       "vCPU"                                    "2"
ask RAM         "RAM en Mio"                              "2048"
ask DISK        "Disque en Gio"                           "10"
ask STORAGE     "Stockage du conteneur"                   "$DEF_STORAGE"
ask TPL_STORAGE "Stockage des modèles"                    "$DEF_TPL_STORAGE"
ask BRIDGE      "Bridge réseau"                           "vmbr0"
ask IP          "IP (dhcp ou CIDR, ex. 192.168.1.50/24)"  "dhcp"
if [[ "$IP" != "dhcp" ]]; then
  ask GW        "Passerelle"                              "192.168.1.1"
  ask DNS       "Serveur DNS (vide = celui de l'hôte)"    ""
fi

msg "Configuration de NetBird"
ask NB_DOMAIN   "Domaine du serveur NetBird"              "$DEF_DOMAIN" force
while ! valid_domain "$NB_DOMAIN"; do
  if [[ $YES_CLI -eq 1 ]] || ! is_tty; then die "Domaine invalide : $NB_DOMAIN (sans https:// ni port)."; fi
  echo "Domaine invalide : un nom comme ${DEF_DOMAIN}, sans https:// ni port." >&2
  NB_DOMAIN=""
  ask NB_DOMAIN "Domaine du serveur NetBird"              "$DEF_DOMAIN" force
done
ask NB_EMAIL    "E-mail pour Let's Encrypt (avis d'expiration du certificat)" "" force
while ! valid_email "$NB_EMAIL"; do
  if [[ $YES_CLI -eq 1 ]] || ! is_tty; then die "E-mail Let's Encrypt manquant ou invalide (variable NETBIRD_LETSENCRYPT_EMAIL)."; fi
  echo "Adresse e-mail obligatoire : Let's Encrypt l'exige pour délivrer le certificat." >&2
  NB_EMAIL=""
  ask NB_EMAIL  "E-mail pour Let's Encrypt (avis d'expiration du certificat)" "" force
done

[[ "$CTID" =~ ^[0-9]+$ ]] || die "ID invalide : $CTID"
pct status "$CTID" >/dev/null 2>&1 && die "Le conteneur $CTID existe déjà."

# Le domaine doit pointer vers l'IP publique, sinon Let's Encrypt refusera le certificat.
RESOLVED=$(getent ahostsv4 "$NB_DOMAIN" 2>/dev/null | awk 'NR==1 {print $1}' || true)
if [[ -z "$RESOLVED" ]]; then
  warn "${NB_DOMAIN} ne se résout pas encore. Le certificat échouera tant que le DNS n'est pas en place."
elif [[ "$RESOLVED" != "$PUB_IP" ]]; then
  warn "${NB_DOMAIN} pointe vers ${RESOLVED} et non vers ton IP publique ${PUB_IP}."
fi

if [[ "$IP" == "dhcp" ]]; then
  NET0="name=eth0,bridge=${BRIDGE},ip=dhcp"
else
  NET0="name=eth0,bridge=${BRIDGE},ip=${IP},gw=${GW}"
fi

ROOT_PW=$(openssl rand -base64 24 | tr -d '/+=\n' | cut -c1-16)

# ---------- Modèle Debian ----------
msg "Recherche du dernier modèle Debian"
pveam update >/dev/null 2>&1 || true
HOST_ARCH=$(dpkg --print-architecture)
TEMPLATE=$(pveam available --section system | awk -v arch="$HOST_ARCH" '$2 ~ /debian-1[23]-standard/ && $3 == arch {print $2}' | sort -V | tail -1)
[[ -n "$TEMPLATE" ]] || die "Aucun modèle Debian 12 ou 13 disponible."
if ! pveam list "$TPL_STORAGE" | grep -q "$TEMPLATE"; then
  msg "Téléchargement de $TEMPLATE"
  pveam download "$TPL_STORAGE" "$TEMPLATE" >/dev/null
fi

# ---------- Création ----------
# nesting et keyctl sont nécessaires pour faire tourner Docker dans un LXC non privilégié.
msg "Création du conteneur $CTID ($CT_NAME)"
create_args=(
  "$CTID" "${TPL_STORAGE}:vztmpl/${TEMPLATE}"
  --hostname "$CT_NAME" --cores "$CORES" --memory "$RAM" --swap 512
  --rootfs "${STORAGE}:${DISK}" --net0 "$NET0"
  --unprivileged 1 --features "nesting=1,keyctl=1" --onboot 1 --ostype debian
  --password "$ROOT_PW" --tags "netbird;vpn;docker"
  --description "Serveur NetBird auto-hébergé : https://${NB_DOMAIN} (proxmox-netbird-selfhosted)"
)
[[ -n "$DNS" ]] && create_args+=(--nameserver "$DNS")
pct create "${create_args[@]}" >/dev/null
pct start "$CTID"

msg "Attente du réseau dans le conteneur"
for _ in $(seq 1 60); do
  if pct exec "$CTID" -- getent hosts deb.debian.org >/dev/null 2>&1; then net_ok=1; break; fi
  sleep 2
done
[[ "${net_ok:-0}" -eq 1 ]] || die "Le conteneur n'a pas d'accès réseau (DHCP, passerelle ou DNS à vérifier)."

CT_IP=$(pct exec "$CTID" -- hostname -I | awk '{print $1}')

# ---------- Redirection de ports ----------
# Let's Encrypt doit joindre le conteneur sur le port 443 pour délivrer le certificat :
# les règles NAT de la box doivent exister AVANT l'installation.
cat <<EOF

  Ouvre maintenant ces ports sur ta box vers ${CT_IP}
  (Livebox : https://192.168.1.1 → Paramètres avancés → Réseau → NAT/PAT,
  service « Personnalisé », nom en lettres et chiffres seulement, IP externes « Toutes ») :

    Nom              Port interne   Port externe   Protocole   Appareil
    netbirdhttps     443            443            TCP         ${CT_IP}
    netbirdstun      3478           3478           UDP         ${CT_IP}

  Fixe aussi l'IP ${CT_IP} (Livebox : Réseau → DHCP → baux statiques)
  si le conteneur est en DHCP.

EOF
if [[ $YES_CLI -eq 0 ]] && is_tty; then
  read -r -p "Appuie sur Entrée quand les règles NAT sont en place (Ctrl+C pour arrêter)... " _ || true
fi

# ---------- Provisionnement ----------
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fetch() { # fetch chemin_relatif destination
  local rel=$1 dest=$2
  if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/../$rel" ]]; then
    cp "$SCRIPT_DIR/../$rel" "$dest"
  else
    wget -qO "$dest" "$REPO_RAW/$rel" || die "Téléchargement impossible : $REPO_RAW/$rel"
  fi
}

fetch install/netbird-install.sh "$WORK/netbird-install.sh"
pct push "$CTID" "$WORK/netbird-install.sh" /root/netbird-install.sh --perms 0755

msg "Installation de Docker et du serveur NetBird (3 à 6 minutes)"
pct exec "$CTID" -- env \
  NETBIRD_DOMAIN="$NB_DOMAIN" \
  NETBIRD_LETSENCRYPT_EMAIL="$NB_EMAIL" \
  bash /root/netbird-install.sh

pct exec "$CTID" -- bash -c "umask 077; echo 'root_password=${ROOT_PW}' >> /root/.credentials"

echo
ok "Serveur NetBird prêt."
cat <<EOF

  Tableau de bord  https://${NB_DOMAIN}
  Premier compte   https://${NB_DOMAIN}/setup   (crée ton compte administrateur)
  IP du LXC        ${CT_IP}
  Root du LXC      ${ROOT_PW}
  Fichiers         /opt/netbird (docker compose)

  Ports à garder ouverts sur la box vers ${CT_IP} : 443/TCP et 3478/UDP.

  Connecter un appareil à TON serveur :
    netbird up --management-url https://${NB_DOMAIN} --setup-key TA_CLE
  (applis Windows, Android, iOS : Settings → Management URL → https://${NB_DOMAIN})

  Depuis chez toi, si le domaine ne répond pas (NAT loopback de la box) :
  ajoute dans ton DNS local (Pi-hole, AdGuard…) l'enregistrement
    ${NB_DOMAIN} → ${CT_IP}

  Si ton IP publique change, le nom ${NB_DOMAIN} ne sera plus valable :
  relance l'installation avec le nouveau nom ou passe à un vrai domaine.

  Conteneur « ${CT_NAME} » (ID ${CTID}) créé avec proxmox-netbird-selfhosted de ${AUTHOR}
  ${REPO_URL}
EOF
