#!/bin/bash
# Sparrows builder for macOS: double-click this file in the Finder.
# It starts the builder page in a container, then opens the page in your browser: the same page as
# ./build.sh on Linux, with the same images. Needs Docker Desktop or Podman Desktop, installed once
# (the Sparrows Tao, "Build on Windows or a Mac"). OpenWrt's Image Builder runs on 64-bit Linux only:
# the container brings that Linux along (builder/Containerfile).
# Keep the Terminal window open while you use the page. "Close the builder" in the page, or Ctrl+C
# here, stops it.
# Shared with the container: this sparrows folder (keys, secrets and images stay in it) and copies of
# your SSH PUBLIC keys. Never a private key. The page is reachable from this Mac only (127.0.0.1).
# Status: run on Linux with Docker on 2026-12-06. NOT YET TESTED on a Mac.
# Written for the bash a Mac ships (3.2): nothing newer in here.

cd "$(dirname "$0")" || exit 1
HERE=$(pwd)                           # sparrows-openwrt
KIT=$(cd .. && pwd)                   # the folder that holds tao/ and sparrows-openwrt/
IMG=sparrows-builder
PORT=8471
# Docker Desktop, Podman Desktop and Homebrew put their commands here; a double-clicked file may not
# have them in its PATH
PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:/opt/podman/bin:/Applications/Docker.app/Contents/Resources/bin"

say() { printf '%s\n' "$@"; }
fail() {
	echo
	say "$@"
	echo
	read -r -p "Enter = close / fermer / cerrar " _
	exit 1
}

# ---- 1. A container engine that answers: Docker, else Podman ----
ENGINE='' FOUND=''
for E in docker podman; do
	command -v "$E" >/dev/null 2>&1 || continue
	FOUND=$E
	if "$E" info >/dev/null 2>&1; then ENGINE=$E; break; fi
done
[ -n "$FOUND" ] || fail \
	"EN  Install Docker Desktop or Podman Desktop first (the Sparrows Tao says how), then double-click this file again." \
	"FR  Installez d'abord Docker Desktop ou Podman Desktop (le Tao de Sparrows explique comment), puis double-cliquez à nouveau sur ce fichier." \
	"ES  Instale primero Docker Desktop o Podman Desktop (el Tao de Sparrows explica cómo) y vuelva a hacer doble clic en este archivo."
[ -n "$ENGINE" ] || fail \
	"EN  $FOUND is installed but not running. Open Docker Desktop (or Podman Desktop), wait until it says it is running, then double-click this file again." \
	"FR  $FOUND est installé mais ne tourne pas. Ouvrez Docker Desktop (ou Podman Desktop), attendez qu'il soit prêt, puis double-cliquez à nouveau sur ce fichier." \
	"ES  $FOUND está instalado pero no funciona. Abra Docker Desktop (o Podman Desktop), espere a que esté listo y vuelva a hacer doble clic en este archivo."
if [ -n "$("$ENGINE" ps -q --filter name=sparrows-builder)" ]; then
	fail "EN  The builder is already open, in another window. Use that one, or close it there first." \
		"FR  L'atelier est déjà ouvert, dans une autre fenêtre. Utilisez celle-là, ou fermez-le d'abord." \
		"ES  El taller ya está abierto, en otra ventana. Use esa, o ciérrelo antes."
fi

# ---- 2. Your SSH key: the stations let in only the computers whose public key is in their image ----
PUB=$(mktemp -d "${TMPDIR:-/tmp}/sparrows-pub.XXXXXX") || exit 1
OPENER=''
cleanup() { rm -rf "$PUB"; [ -z "$OPENER" ] || kill "$OPENER" 2>/dev/null; }
trap cleanup EXIT
if ! ls "$HOME"/.ssh/*.pub >/dev/null 2>&1 && command -v ssh-keygen >/dev/null 2>&1; then
	say "EN  You have no SSH key yet. The stations have no password: they let in only the computers whose key is in their image." \
		"FR  Vous n'avez pas encore de clé SSH. Les stations n'ont pas de mot de passe : elles ne laissent entrer que les ordinateurs dont la clé est dans leur image." \
		"ES  Aún no tiene clave SSH. Las estaciones no tienen contraseña: solo dejan entrar a los ordenadores cuya clave está en su imagen."
	read -r -p "Make one now? / En créer une maintenant ? / ¿Crear una ahora? [Y/n] " A
	case "$A" in
		[nN]*) ;;
		*)	say "EN  Choose a passphrase, twice: it protects the key if this Mac is stolen. Keep a copy of ~/.ssh/id_ed25519 on a USB stick." \
				"FR  Choisissez une phrase de passe, deux fois : elle protège la clé si ce Mac est volé. Gardez une copie de ~/.ssh/id_ed25519 sur une clé USB." \
				"ES  Elija una frase de paso, dos veces: protege la clave si le roban este Mac. Guarde una copia de ~/.ssh/id_ed25519 en una memoria USB."
			mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
			ssh-keygen -t ed25519 -C sparrows-admin -f "$HOME/.ssh/id_ed25519" ;;
	esac
fi
cp "$HOME"/.ssh/*.pub "$PUB"/ 2>/dev/null || true       # public halves only
# Readable by the container's user, whoever the engine maps it to: they are public keys
chmod 755 "$PUB"; chmod 644 "$PUB"/* 2>/dev/null || true

# ---- 3. The page's key: only the browser tab opened with it can use the page ----
KEY=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
[ "${#KEY}" -eq 48 ] || fail "EN  Could not make a key. / FR  Impossible de créer une clé. / ES  No se pudo crear una clave."

# ---- 4. The container: built here from builder/Containerfile (quick after the first time) ----
say "" "EN  Preparing the builder. The first time takes a few minutes: it downloads a small Linux." \
	"FR  Préparation de l'atelier. La première fois prend quelques minutes : il télécharge un petit Linux." \
	"ES  Preparando el taller. La primera vez tarda unos minutos: descarga un pequeño Linux." ""
# OpenWrt's tools are built for Intel/AMD processors: on an Apple chip the container runs translated
"$ENGINE" build --platform linux/amd64 -t "$IMG" -f builder/Containerfile builder || fail \
	"EN  The builder could not be prepared (see the lines above). Is this Mac on the Internet?" \
	"FR  L'atelier n'a pas pu être préparé (voir les lignes au-dessus). Ce Mac est-il sur Internet ?" \
	"ES  No se pudo preparar el taller (vea las líneas de arriba). ¿Está este Mac conectado a Internet?"

# ---- 5. The browser opens the page once it answers ----
(
	i=0
	while [ "$i" -lt 300 ]; do
		if curl -s -o /dev/null --noproxy '*' "http://127.0.0.1:$PORT/"; then
			if [ "$(uname)" = Darwin ]; then open "http://127.0.0.1:$PORT/#$KEY"
			else xdg-open "http://127.0.0.1:$PORT/#$KEY" >/dev/null 2>&1 || true; fi
			exit 0
		fi
		sleep 1; i=$((i + 1))
	done
) &
OPENER=$!

# ---- 6. Run it. Podman maps your user into the container (keep-id) so it can write your folder ----
USERNS=''
[ "$ENGINE" != podman ] || USERNS='--userns=keep-id'
# Docker on Linux (no desktop app mapping the files): run as you, so the files it writes are yours
if [ "$ENGINE" = docker ] && [ "$(uname)" = Linux ] && [ "$(id -u)" != 0 ]; then USERNS="--user $(id -u):$(id -g)"; fi
# shellcheck disable=SC2086  # USERNS: nothing, or one option and its value
"$ENGINE" run --rm -it --name sparrows-builder --platform linux/amd64 $USERNS \
	-p "127.0.0.1:$PORT:8471" \
	-v "$KIT:/sparrows" -v "$PUB:/pubkeys:ro" -v sparrows-work:/work \
	-e SPARROWS_PAGE_KEY="$KEY" -e SPARROWS_HOST_DIR="$HERE" -e SPARROWS_SSH_DIR=/pubkeys \
	"$IMG"

echo
say "EN  The builder is closed. You can close this window." \
	"FR  L'atelier est fermé. Vous pouvez fermer cette fenêtre." \
	"ES  El taller está cerrado. Puede cerrar esta ventana."
