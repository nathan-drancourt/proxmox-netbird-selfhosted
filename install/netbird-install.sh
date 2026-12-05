#!/usr/bin/env bash
# Provisionnement DANS le conteneur : Docker puis serveur NetBird via le script officiel
# getting-started.sh (management, signal, relay, STUN, tableau de bord, Traefik + Let's Encrypt).
# Lancé automatiquement par ct/netbird.sh. Fonctionne aussi sur toute Debian 12/13 ou Ubuntu 22.04+.
#   NETBIRD_DOMAIN             domaine public du serveur (obligatoire)
#   NETBIRD_LETSENCRYPT_EMAIL  e-mail Let's Encrypt (obligatoire)
#   NETBIRD_DIR                dossier d'installation (défaut /opt/netbird)
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive

DOMAIN="${NETBIRD_DOMAIN:-}"
EMAIL="${NETBIRD_LETSENCRYPT_EMAIL:-}"
DIR="${NETBIRD_DIR:-/opt/netbird}"
GETTING_STARTED="https://github.com/netbirdio/netbird/releases/latest/download/getting-started.sh"

msg() { printf '\033[1;34m[install]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[erreur]\033[0m %s\n' "$*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "À lancer en root."
[[ -n "$DOMAIN" ]] || die "NETBIRD_DOMAIN est obligatoire."
[[ -n "$EMAIL" ]] || die "NETBIRD_LETSENCRYPT_EMAIL est obligatoire."

msg "Paquets de base"
apt-get update -qq
apt-get install -y -qq ca-certificates curl jq openssl >/dev/null

if ! command -v docker >/dev/null 2>&1; then
  msg "Installation de Docker"
  curl -fsSL https://get.docker.com | sh >/dev/null
fi
systemctl enable --now docker >/dev/null 2>&1
docker compose version >/dev/null 2>&1 || die "Le plugin docker compose est absent."
docker info >/dev/null 2>&1 || die "Docker ne démarre pas (le LXC a-t-il nesting=1 et keyctl=1 ?)."

install -d -m 0750 "$DIR"
cd "$DIR"
[[ -f config.yaml ]] && die "Une installation existe déjà dans $DIR (config.yaml). Rien n'a été modifié."

msg "Téléchargement du script officiel NetBird"
curl -fsSL "$GETTING_STARTED" -o getting-started.sh

# Réponses fournies d'avance : Traefik intégré (option 0), sans le service proxy optionnel.
msg "Installation du serveur NetBird pour ${DOMAIN}"
NETBIRD_DOMAIN="$DOMAIN" \
NETBIRD_LETSENCRYPT_EMAIL="$EMAIL" \
NETBIRD_REVERSE_PROXY_TYPE=0 \
NETBIRD_ENABLE_PROXY=false \
NETBIRD_NON_INTERACTIVE=true \
  bash getting-started.sh

msg "Attente du tableau de bord"
for _ in $(seq 1 90); do
  # -k : le certificat Let's Encrypt peut mettre un moment à arriver, on teste d'abord le service.
  if curl -fsk --max-time 5 --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" >/dev/null 2>&1; then
    up=1; break
  fi
  sleep 2
done
[[ "${up:-0}" -eq 1 ]] || die "Le tableau de bord ne répond pas (cd $DIR && docker compose logs)."

if curl -fs --max-time 5 --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" >/dev/null 2>&1; then
  msg "Certificat Let's Encrypt valide."
else
  echo "Avertissement : certificat pas encore valide. Vérifie la redirection du port 443 vers ce conteneur,"
  echo "puis suis Traefik : cd $DIR && docker compose logs -f traefik"
fi

umask 077
cat > /root/.credentials <<EOF
netbird_url=https://${DOMAIN}
netbird_setup=https://${DOMAIN}/setup
netbird_dir=${DIR}
letsencrypt_email=${EMAIL}
EOF

msg "Terminé."
