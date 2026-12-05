# Changelog

## 0.1.0 (2026-12-05)

- Création d'un LXC Debian non privilégié (nesting et keyctl pour Docker) qui héberge un serveur NetBird complet (`ct/netbird.sh`).
- Installation sans question via le script officiel `getting-started.sh` : management, signal, relay, STUN, tableau de bord, Traefik et certificat Let's Encrypt.
- Détection de l'IP publique, refus en cas de CGNAT et domaine `IP.sslip.io` proposé par défaut (aucun DNS à configurer).
- Pause pour ouvrir les ports de la box (443/TCP, 3478/UDP) avant la demande de certificat.
- Vérification du tableau de bord et du certificat à la fin de l'installation.
