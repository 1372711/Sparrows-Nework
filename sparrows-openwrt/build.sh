#!/usr/bin/env bash
# Build the Sparrows-Network OpenWrt images with the OpenWrt Image Builder.
# One image per role and device: the same image goes on every unit of that role.
# What each port and radio does comes from the role (uses.txt), or from a manual line (profiles.txt).
# Runs on an x86_64 Debian or Ubuntu laptop (other distributions: not supported for now). Needs: wget, zstd, make, gcc, python3, perl, rsync (see OpenWrt IB docs), gpgv.
#
# Usage: ./build.sh              -> on a desktop: the builder page, in the browser (English, French, Spanish)
#                                   in a terminal without a desktop (SSH, a console): the menu
#                                   without a terminal (a script, cron): every line of profiles.txt
#        ./build.sh page         -> the builder page (builder/): a server on this laptop only (127.0.0.1)
#                                   that runs this script for you. Without a desktop, open its address
#        ./build.sh menu         -> the menu, in the terminal: pick the devices (Enter = all of them)
#        ./build.sh all          -> every line of profiles.txt, no menu
#        ./build.sh perch        -> every line with that role, alone or combined (or: feeder, hedge,
#                                   tree, or a manual line's name), no menu
#        ./build.sh 1 3 hedge    -> lines 1 and 3 (numbered as the menu and  ./build.sh uses  number them)
#                                   and every hedge line, no menu
#        ./build.sh uses         -> what each port and radio of every line will do, nothing built
#        ./build.sh find <words> -> search OpenWrt's list of every device for a model (needs Internet)
#        ./build.sh add <role> <target> <profile> <tx2> <tx5> <ui|-> [uses=...]
#                                -> check a device line and add it to profiles.txt, "not yet tested"
#        ./build.sh api <...>    -> for the builder page only: answers made for a program, not a person
#        VER=25.12.x ./build.sh  -> another 25.12 release
#        UI=1 ./build.sh all     -> with the web interface (LuCI), only where profiles.txt says "ui"
#        COUNTRY=DE ./build.sh   -> the country the units stand in (two letters, ISO 3166). Asked once
#                                   and kept in local.conf (not in git) when not given
#        ./build.sh sd [image]   -> write a Raspberry Pi image (.img.gz) to an SD card: asks which
#                                   reader, shows what is on it, and asks you to type its name first.
#                                   A card with a locked /home: rewrite the system only, /home kept
#        ./build.sh home <unit>  -> set up the locked /home of a Pi unit (a nest, a tree), over SSH:
#                                   makes its passphrase, shows it once, keeps it in secrets/home/
#        ./build.sh unlock <unit> -> open a unit's /home with its passphrase from secrets/home/
#        ./build.sh approvers <unit> -> seal the unit's unlock key for the approvers of its image
#                                   (a unit set up before it had approvers, or to drop them all)
# Light updates (layers: the Sparrows files only, signed, no new image. Sparrows Tao, "Light updates"):
#        ./build.sh layer key    -> this laptop's signer key: secrets/signer.key, keys/signers/<fp>
#        ./build.sh layer [numbers and roles] -> the layers of those lines (all when none), signed, in
#                                   build/layers/<number>/ (build/layers/latest: the newest)
#        ./build.sh layer send <unit> [file]  -> install the layer of the unit's kind, over SSH
#        ./build.sh layer drop <nest|tree>    -> hand the newest layers to a unit that passes them on
#        ./build.sh layer cosign <folder>     -> a second signer: rebuild, compare, sign too
#        ./build.sh layer show [folder]       -> what the layers of a folder are, and who signed them
#        ./build.sh clean        -> remove what no build will use again (also done after each build)
#        ./build.sh clean show   -> only list it, and the room it takes
#        CLEAN=0 ./build.sh all  -> build, and remove nothing
# Versions: each build is stamped with the build tree's git version (git describe: the last tag, the
# commits since, the commit; "-dirty" when files are changed and not committed). The images go to
# build/images/<version>/, with a SHA256SUMS file; build/images/latest points to the newest. For each
# device, its image before the newest stays too, to go back to, and every image of a release (a git
# tag); older ones are removed (clean_outdated). On a unit, /etc/sparrows/version and the login text say which
# version it runs, and on the admin laptop  git log <that version>..  shows what changed since.
#
# Two checks, each can be skipped when needed:
#   CHECK_SIG=0 ./build.sh     -> don't check OpenWrt's signature on the Image Builder's checksums
#                                 (its public keys are in trust/; a new key: check its fingerprint on
#                                 https://openwrt.org/docs/guide-user/security/signatures, add it there)
#   CHECK_RULES=0 ./build.sh   -> don't check the image's package list against the hard rules
# One check is never skipped: an SD-card image must end before the locked /home (HOME_START_MB).
#
# Every byte counts: nothing is downloaded or built twice (since 2026-12-09).
# Downloads are kept and checked by their sha256, so each is fetched once: build/dl (OpenWrt's Image
# Builders and their signed checksums, and in build/dl/packages-<release> OpenWrt's packages, shared by
# the Image Builders of a release), build/firmware, build/wheels. An Image Builder that stops working
# is unpacked again from build/dl. Only what no build uses any more is removed: an older OpenWrt
# release's, a wheel or a firmware file no line asks for (clean_outdated).
# An image is built only when something that goes into it changed: a package version, a file, the
# device, the release. Otherwise the image made before is used again (linked into the new version's
# folder, not copied). Squashfs images only: the ext4 ones were thrown away anyway (ib_prepare).
# What a build leaves in the Image Builder (the unit's files, with its radio keys) is removed after it.
#
# The menu lists the devices already in profiles.txt with what their interfaces do (several can be
# picked at once), can change the release, can turn the web interface on or off, and can add a new
# device: it searches the Image Builder for the model, asks the role (or the uses of each interface,
# in manual mode), the radio power and whether the web interface fits, shows what each interface
# will do, and adds the line to profiles.txt marked "not yet tested".
# Web interface: LuCI, listening on the unit itself only (ui/files, reached through SSH). Never on a
# device marked "-" (8 MB flash / 64 MB RAM); there the image is built without it, and says so.
#
# Before the first build:
#   keys/*.pub           admin SSH public keys (root password is locked)
#   secrets/flyway.key   the 5 GHz flyway SAE passphrase (images with a 5 GHz flyway: perch)
#   secrets/hedge.key    the 2.4 GHz flyway SAE passphrase (images with a 2.4 GHz flyway: hedge)
#                        Each: one line of 8 to 63 printable ASCII characters, ideally letters/digits only.
#                        Generate one: head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32
#                        Images with a flyway contain its key: never publish them.
#   secrets/lora.key     the LoRa flyway's key (lines with lora=flyway): the same in every village the
#                        flyway links. 8 to 63 letters and digits only (it goes in Reticulum's config)
#   secrets/home/        made by ./build.sh home: one passphrase per unit's /home. Never in an image
#   keys/approvers.txt   the approvers of the locked /home: one line each, as  sparrows-approve id  prints
#                        it: the Reticulum public key (128 hex), then maybe " pq1:" and the post-quantum
#                        key (1664 base64 characters). No names: a note after # stays on this laptop.
#                        Asked once when missing; empty = none, /home then opens by hand only.
#                        Out of git, like the rest of keys/
set -euo pipefail

VER="${VER:-25.12.6}"     # 2026-10-18, security fixes. Check https://downloads.openwrt.org/releases/ for the latest 25.12.x
UI="${UI:-0}"             # 1 = add the web interface where profiles.txt allows it
CHECK_SIG="${CHECK_SIG:-1}"
CHECK_RULES="${CHECK_RULES:-1}"
HERE="$(cd "$(dirname "$0")" && pwd)"
# The country the units stand in: the radios follow its rules (channels, power, radar checks). Given as
# COUNTRY=XX, or kept in local.conf, which stays on this laptop (never in git: every builder has their own)
COUNTRY="${COUNTRY:-$(sed -n "s/^COUNTRY='*\([A-Za-z][A-Za-z]\)'*$/\1/p" "$HERE/local.conf" 2>/dev/null || true)}"
COUNTRY=$(printf '%s' "$COUNTRY" | tr '[:lower:]' '[:upper:]')
OUT="$HERE/build/images"
# The version of this build tree. Without git (a copy of the kit): "unversioned"
VERSION=$(git -C "$HERE" describe --tags --always --dirty 2>/dev/null || echo unversioned)
# A second signer rebuilds a layer under the first one's version name (./build.sh layer cosign checks
# that it names this very commit)
VERSION=${SPARROWS_LAYER_VERSION:-$VERSION}
VERSION=${VERSION//\//-}
# The Image Builder's Makefiles break on a path with a space in it (seen 2026-11-21: "/home/me/00 - x"
# was cut at the first space, and "make info" failed). Then it works in a folder of its own, outside
# the tree; the images still land in build/images. SPARROWS_BUILD=<folder> chooses another one.
BUILD="${SPARROWS_BUILD:-$HERE/build}"
case "$BUILD" in *[[:space:]]*) BUILD="${XDG_CACHE_HOME:-$HOME/.cache}/sparrows-build" ;; esac

# Every image: no DHCP/RA server, no firewall, no PPP, no web UI (a station only bridges)
BASE="-dnsmasq -odhcpd-ipv6only -firewall4 -nftables -kmod-nft-offload -ppp -ppp-mod-pppoe -luci -luci-ssl"
# ...plus what its uses need
PKG_flyway="-wpad-basic-mbedtls wpad-mesh-mbedtls kmod-batman-adv batctl-default iw"
PKG_join="iw"
# A nest keeps odhcpd and dnsmasq (RA and DNS, no DHCP) and adds uhttpd: PKG_nest, in nest/role.conf.
# Reticulum: Python and the libraries Reticulum asks for; Reticulum and Nomad Network come as pinned
# wheels (tree/role.conf). Needs room: SD-card devices, not 8-16 MB flash.
PKG_reticulum="python3 python3-cryptography python3-pyserial iw"
# The locked /home (SD-card devices with HOME_START_MB in device.conf, on units that run Reticulum):
# LUKS, a filesystem inside it, and the tools that find its partition again after an update
# openssl-util: the openssl command (OpenSSL 3.5), whose ML-KEM-768 makes the door post-quantum
# (sparrows-door). Python's cryptography on OpenWrt is too old for ML-KEM (46; ML-KEM needs 49)
PKG_home="cryptsetup kmod-crypto-xts kmod-fs-ext4 e2fsprogs sfdisk partx-utils blkid openssl-util"
# Light updates (sparrows-layer): usign checks the signers' signatures. About 10 KB
PKG_layer="usign"
# A LoRa board (RNode firmware) on USB: the USB serial drivers, in every image that runs Reticulum, so a
# board plugged into a unit built without lora= is found and logged (decided 2026-12-19), never used.
# ESP32-S3 and nRF52 boards (T3S3, T-Beam Supreme, RAK4631) show up as ttyACM; boards with a USB chip
# (Heltec V3: CP2102; others: CH340) as ttyUSB. Reticulum's RNode interface and pyserial are already there
PKG_lora="kmod-usb-acm kmod-usb-serial-cp210x kmod-usb-serial-ch341"
# LuCI = luci-light minus its firewall and PPP pages. luci-light itself would bring firewall4 and
# nftables back (luci-app-firewall needs a firewall): no firewall is a hard rule. No HTTPS: it only
# listens on 127.0.0.1 and ::1
PKG_ui="uhttpd uhttpd-mod-ubus luci-mod-admin-full luci-theme-bootstrap luci-proto-ipv6 rpcd-mod-rrdns"
# Never in a station image (hard rules: only nests send RAs; no DHCP, firewall or PPP). CHECK_RULES
FORBIDDEN="dnsmasq dnsmasq-full dnsmasq-dhcpv6 odhcpd odhcpd-ipv6only firewall firewall4 nftables
nftables-json nftables-nojson iptables iptables-nft ppp ppp-mod-pppoe luci-app-firewall"
FORBIDDEN_NO_UI="luci-base uhttpd"     # ...and no web interface unless it was asked for

die() { echo "$*" >&2; exit 1; }

# The build's number: the date and time (UTC) it started, 14 digits. Every image and layer of this build
# carries it, and a unit takes a layer only if its number is higher than the one it runs. LAYER_NUMBER
# gives it instead: a second signer rebuilds a layer with the first one's number (./build.sh layer cosign)
STAMP=${LAYER_NUMBER:-$(date -u +%Y%m%d%H%M%S)}
[[ "$STAMP" =~ ^[0-9]{14}$ ]] || die "LAYER_NUMBER must be 14 digits (YYYYMMDDhhmmss)"

# sudo, for the SD card. The builder page gives sudo a helper (SUDO_ASKPASS) that asks for the password
# in the page; in a terminal, sudo asks there as usual
SUDO=(sudo)
[ -z "${SUDO_ASKPASS:-}" ] || SUDO=(sudo -A)

# A flyway's SAE passphrase file, checked as the unit reads it: one line of 8 to 63 printable ASCII
# characters (a final newline is fine). Seen 2026-11-14: a key outside that never links (Sparrows Tao, Pitfalls)
radio_key_ok() ( LC_ALL=C; K=$(<"$1"); RE='^[ -~]{8,63}$'; [[ $K =~ $RE ]] )

# Identity (hard rule: nobody is named). What a machine can catch before anything is built; the rest
# is in the Sparrows Tao, "Staying unnamed". Warnings only, except the rights on secrets/.
identity_check() {
	local GE GN HITS
	if git -C "$HERE" rev-parse >/dev/null 2>&1; then
		GE=$(git -C "$HERE" config user.email || true)
		GN=$(git -C "$HERE" config user.name || true)
		echo "  Commits made here are signed \"${GN:-?} <${GE:-?}>\": public for good once pushed."
		case "$GE" in
			*noreply*|*no-reply*) ;;
			*) echo "    Safer: a pseudonym and a no-reply address (git config user.name / user.email)." ;;
		esac
	fi
	# An e-mail address in a file that goes into the images (the project's shared contact is fine)
	HITS=$(grep -rInE '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}' \
		"$HERE/common" "$HERE/station" "$HERE/perch" "$HERE/tree" "$HERE/nest" "$HERE/home" "$HERE/ui" "$HERE/devices" \
		2>/dev/null | grep -v -e 'sparrows-network@riseup\.net' || true)
	if [ -n "$HITS" ]; then
		echo "  Identity: an e-mail address in a file that goes into the images. Is it someone's?"
		printf '%s\n' "$HITS" | head -n 5 | sed 's/^/    /'
	fi
	# The radio keys and passphrases: readable by you only. A Windows folder shared with the builder's
	# container has no such rights (the container is the only one reading it there)
	[ ! -d "$HERE/secrets" ] || chmod -R go-rwx "$HERE/secrets" 2>/dev/null || true
}

# One approver line, as sparrows-approve id prints it: the Reticulum key (128 hex), then maybe the
# post-quantum key, pq1: and 1664 base64 characters. Spaces and line breaks anywhere are dropped (a
# terminal may cut a long line when it is copied). Prints "key" or "key pq1:..."; fails when it isn't one.
# No {1664} in the pattern: macOS's regex stops at 255 repeats
approver_line() {
	local L=${1//[[:space:]]/} K P
	K=${L:0:128} P=${L:128}
	[[ "$K" =~ ^[0-9a-fA-F]{128}$ ]] || return 1
	if [ -n "$P" ]; then { [[ "$P" =~ ^pq1:[A-Za-z0-9+/]+$ ]] && [ ${#P} -eq 1668 ]; } || return 1; fi
	printf '%s%s\n' "$(printf '%s' "$K" | tr 'A-F' 'a-f')" "${P:+ $P}"
}

# The approvers from keys/approvers.txt, one line each: the key (lowercase), then its pq1: part when it has
# one. The rest of a line is dropped (a note there stays on this laptop). Fails on a line that isn't one
approver_keys() {
	awk '{ sub(/#.*/, "") } NF { k = tolower($1); p = (NF > 1 ? $2 : "")
		if (k !~ /^[0-9a-f]+$/ || length(k) != 128 || NF > 2 || (p != "" && (p !~ "^pq1:[A-Za-z0-9+/]+$" || length(p) != 1668))) {
			print "not an approver line: " substr($1, 1, 20) "..." > "/dev/stderr"; bad = 1 }
		else print k (p == "" ? "" : " " p) }
		END { exit bad }' "$HERE/keys/approvers.txt"
}

# The signers of light updates: keys/signers/, one usign public key per file, named by its fingerprint
# (16 hex), and "needed": how many of them must sign a layer (1 to 9, 1 when missing). Prints the names
signer_keys() {
	local P
	for P in "$HERE"/keys/signers/*; do
		if [ -f "$P" ] && [[ "${P##*/}" =~ ^[0-9a-f]{16}$ ]]; then echo "${P##*/}"; fi
	done
}
signers_needed() {
	local N=''
	# Read only when it is there: a missing file printed "No such file or directory" (seen 2026-12-09),
	# since bash opens it before 2>/dev/null applies
	[ ! -f "$HERE/keys/signers/needed" ] || N=$(tr -dc '0-9' < "$HERE/keys/signers/needed")
	[[ "$N" =~ ^[1-9]$ ]] || N=1
	echo "$N"
}

# Asked once, when an image with a locked /home is built and keys/approvers.txt doesn't exist yet
ask_approvers() {
	local L N=0
	echo
	echo "  Pi units lock their /home. An approver can open it from their phone or laptop when a unit asks."
	echo "  Each approver runs  sparrows-approve id  (sparrows-openwrt/approver/) and gives you the line it prints:"
	echo "  128 characters, then maybe pq1: and a long post-quantum key. All of it, on one line."
	echo "  Paste one line per approver, then an empty line. None (Enter now) = /home opens by hand only."
	( umask 077; : > "$HERE/keys/approvers.txt" )
	while L=$(ask_long "  approver line: ") && [ -n "$L" ]; do
		if K=$(approver_line "$L"); then echo "$K" >> "$HERE/keys/approvers.txt"; N=$((N + 1))
			[[ "$K" == *" pq1:"* ]] || echo "  Kept, without a post-quantum key (their sparrows-approve id said how to get one)."
		elif [[ "$L" =~ ^[A-Z2-7]{100,}=*$ ]]; then
			# Sideband's identity backup is the PRIVATE key in base32: it must never leave the phone
			echo "  That looks like a Sideband identity backup: a PRIVATE key. Left out, nothing kept."
			echo "  Whoever has it can be that identity: make a new one in Sideband if it went anywhere."
			echo "  An approver line comes from  sparrows-approve id, not from Sideband."
		else echo "  Not an approver line (128 hex characters, then maybe pq1:...): left out."; fi
	done
	echo "  $N approver(s), kept in keys/approvers.txt (no names). Change it there, then rebuild and update."
}

# The device lines of profiles.txt: role target profile tx2 tx5 [ui] [uses=...] [lora=...]. A # starts a comment anywhere
profiles() { awk '{ sub(/#.*/, "") } NF { $1 = $1; print }' "$HERE/profiles.txt"; }

# ---------------------------------------------------------------- uses of each interface

# The role presets of uses.txt: role ports 2.4GHz 5GHz services
presets() { awk '{ sub(/#.*/, "") } NF { $1 = $1; print }' "$HERE/uses.txt"; }
ROLES=$(presets | awk '{ printf "%s ", $1 }'); ROLES=${ROLES% }

has() { case " $1 " in *" $2 "*) return 0 ;; esac; return 1; }

# What a device's radios can do: CAN2 / CAN5 in devices/<profile>/device.conf, else everything. CANL:
# the LoRa uses a USB board can have there (village, flyway); none without a device file that says so
can() (
	CAN2='feeder flyway join' CAN5='feeder flyway join' CANL=''
	if [ -f "$HERE/devices/$1/device.conf" ]; then
		# shellcheck source=/dev/null
		. "$HERE/devices/$1/device.conf"
	fi
	echo "$CAN2|$CAN5|$CANL"
)

# The columns after ui: uses=... (manual mode) and lora=... (a LoRa board), in that order. Given as one
# string, split into words on purpose
# shellcheck disable=SC2048
extra_uses() { local W; for W in $*; do case "$W" in uses=*) echo "$W"; return 0 ;; esac; done; }
# shellcheck disable=SC2048
extra_lora() { local W; for W in $*; do case "$W" in lora=*) echo "${W#lora=}"; return 0 ;; esac; done; }

# The LoRa channel of a use (village, flyway) in a country, from lora.txt: frequency bandwidth sf cr
# erp airtime. Nothing when lora.txt has no line for that country: then the build refuses lora=
lora_channel() {
	awk -v u="$1" -v c="$2" '{ sub(/#.*/, "") } NF >= 9 && $2 == u {
		n = split($9, cs, ","); for (i = 1; i <= n; i++) if (cs[i] == c) { print $3, $4, $5, $6, $7, $8; exit } }' \
		"$HERE/lora.txt" 2>/dev/null || true
}

# The LoRa flyway's key goes in Reticulum's config, where a # or a quote would cut it: letters and digits
lora_key_ok() { [[ "$(head -n 1 "$1")" =~ ^[A-Za-z0-9]{8,63}$ ]] && [ "$(wc -l < "$1")" -le 1 ]; }

# What devices/<profile>/device.conf says of a device: NAME|TARGET|OpenWrt profile|CAN2|CAN5. Without
# that folder, a profile of OpenWrt used as it is: no name, any target, its own profile, every use
device_info() (
	DEVICE_NAME='' DEVICE_TARGET='' IB_PROFILE=$1 CAN2='feeder flyway join' CAN5='feeder flyway join'
	if [ -f "$HERE/devices/$1/device.conf" ]; then
		# shellcheck source=/dev/null
		. "$HERE/devices/$1/device.conf"
	fi
	echo "$DEVICE_NAME|$DEVICE_TARGET|$IB_PROFILE|$CAN2|$CAN5"
)

# The uses of a device line, as PORTS|USE2|USE5|RETICULUM|NEST|LORA (e.g. wire|flyway feeder|feeder|0|0|off,
# or ...|1|1|village,17), or why it can't be built (and returns 1). A role's preset is lenient (a band set
# to - is simply off); a manual uses= line is strict (it says exactly what it wants). $5: the columns after
# ui (uses=... and lora=...)
uses_of() {
	local R=$1 P=$2 X2=$3 X5=$4 SPEC=${5:-} PORTS='' U2='' U5='' S='' RNS=0 NEST=0 MANUAL=0
	local PART L A B C D W X C2 C5 CL N LORA LU LX
	LORA=$(extra_lora "$SPEC")
	SPEC=$(extra_uses "$SPEC")
	if [ -n "$SPEC" ]; then
		MANUAL=1
		IFS=, read -r PORTS U2 U5 S X <<<"${SPEC#uses=}"
		{ [ -n "$S" ] && [ -z "$X" ]; } || { echo "uses= needs 4 fields: ports,2.4GHz,5GHz,services"; return 1; }
		U2=${U2//+/ } U5=${U5//+/ }
		[ "$S" != - ] || S=''
		S=${S//+/ }
	else
		for PART in ${R//+/ }; do
			L=$(presets | awk -v r="$PART" '$1 == r')
			[ -n "$L" ] || { echo "unknown role '$PART' (roles: $ROLES)"; return 1; }
			read -r _ A B C D <<<"$L"
			[ "$A" != wire ] || PORTS=wire
			[ "$B" = off ] || U2="$U2 ${B//+/ }"
			[ "$C" = off ] || U5="$U5 ${C//+/ }"
			[ "$D" = - ] || S="$S $D"
		done
		[ -n "$PORTS" ] || PORTS=off
	fi
	case "$PORTS" in wire|off) ;; *) echo "ports '$PORTS' is not wire or off"; return 1 ;; esac
	for W in $U2 $U5; do
		case "$W" in feeder|flyway|join|off) ;; *) echo "'$W' is not a use (feeder, flyway, join, off)"; return 1 ;; esac
	done
	for W in $S; do
		case "$W" in
			reticulum) RNS=1 ;;
			nest) NEST=1 RNS=1 ;;      # a nest relays and stores for Reticulum too
			*) echo "'$W' is not a service (reticulum, nest, or -)"; return 1 ;;
		esac
	done
	# Each use once, always in the same order; off means nothing
	N=''; for W in flyway feeder join; do if has "$U2" "$W"; then N="$N $W"; fi; done; U2=${N# }
	N=''; for W in flyway feeder join; do if has "$U5" "$W"; then N="$N $W"; fi; done; U5=${N# }

	# A band set to - is off
	if [ "$X2" = - ] && [ -n "$U2" ]; then
		[ "$MANUAL" = 0 ] || { echo "uses on 2.4 GHz, but its power is -"; return 1; }
		U2=''
	fi
	if [ "$X5" = - ] && [ -n "$U5" ]; then
		[ "$MANUAL" = 0 ] || { echo "uses on 5 GHz, but its power is -"; return 1; }
		U5=''
	fi
	# What the chip can do (device.conf)
	IFS='|' read -r C2 C5 CL <<<"$(can "$P")"
	for W in $U2; do has "$C2" "$W" || { echo "this device's 2.4 GHz radio can't do '$W' (devices/$P/device.conf)"; return 1; }; done
	for W in $U5; do has "$C5" "$W" || { echo "this device's 5 GHz radio can't do '$W' (devices/$P/device.conf)"; return 1; }; done

	# A nest never joins: it serves the village, its radios don't hang on someone else's
	if [ "$NEST" = 1 ]; then U2=${U2% join}; U2=${U2%join}; U5=${U5% join}; U5=${U5%join}; fi
	# A radio that joins does nothing else: when it has another use, it doesn't join
	# (Reticulum then runs on the village bridge). And only one radio joins: the 2.4 GHz one
	if has "$U2" join && [ "$U2" != join ]; then U2=${U2% join}; fi
	if has "$U5" join && [ "$U5" != join ]; then U5=${U5% join}; fi
	if [ "$U2" = join ] && [ "$U5" = join ]; then U5=''; fi
	# One 5 GHz radio can't hold a flyway (ch 108) and a feeder (ch 132)
	if has "$U5" flyway && has "$U5" feeder; then
		echo "5 GHz: a flyway (ch 108) and a feeder (ch 132) can't share one radio"; return 1
	fi
	if [ -z "$U2$U5" ] && [ "$RNS" = 0 ]; then
		echo "with these bands, this unit would do nothing"; return 1
	fi
	# A LoRa board (lora=<use>[,<dBm at the board>]): on a unit that runs Reticulum, on a device with a
	# USB port for it. One board per unit for now (decided 2026-12-19)
	if [ -n "$LORA" ]; then
		IFS=, read -r LU LX X <<<"$LORA"
		LX=${LX:-17}
		case "$LU" in village|flyway) ;; *) echo "lora=$LORA: the use is village or flyway"; return 1 ;; esac
		{ [[ "$LX" =~ ^([0-9]|1[0-9]|2[0-2])$ ]] && [ -z "$X" ]; } || \
			{ echo "lora=$LORA: the power at the board is 0 to 22 dBm, e.g. lora=$LU,17"; return 1; }
		[ "$RNS" = 1 ] || { echo "lora=$LU: a LoRa board needs Reticulum (a tree or a nest)"; return 1; }
		has "$CL" "$LU" || { echo "lora=$LU: this device has no USB port for a LoRa board (CANL in devices/$P/device.conf)"; return 1; }
		LORA="$LU,$LX"
	fi
	echo "$PORTS|${U2:-off}|${U5:-off}|$RNS|$NEST|${LORA:-off}"
}

# One line: "ports wire | 2.4 flyway+feeder | 5 feeder | Reticulum"
uses_short() {
	local PORTS U2 U5 RNS NEST LORA
	IFS='|' read -r PORTS U2 U5 RNS NEST LORA <<<"$1"
	printf 'ports %s | 2.4 %s | 5 %s%s%s' "$PORTS" "${U2// /+}" "${U5// /+}" \
		"$( if [ "$NEST" = 1 ]; then echo ' | nest'; elif [ "$RNS" = 1 ]; then echo ' | Reticulum'; fi )" \
		"$( [ "${LORA:-off}" = off ] || echo " | LoRa ${LORA%,*}" )"
}

# What each interface will do, in words
uses_long() {
	local PORTS U2 U5 RNS NEST LORA B U W T FIRST
	IFS='|' read -r PORTS U2 U5 RNS NEST LORA <<<"$1"
	if [ "$PORTS" = wire ]; then
		printf '    %-10s %s\n' 'Ethernet' "wire: cable to the site's switch, part of the village (bridged)"
	else
		printf '    %-10s %s\n' 'Ethernet' "off: not in the village bridge"
	fi
	for B in 2.4 5; do
		if [ "$B" = 2.4 ]; then U=$U2; else U=$U5; fi
		if [ "$U" = off ]; then printf '    %-10s %s\n' "$B GHz" 'off'; continue; fi
		FIRST="$B GHz"
		for W in $U; do
			case "$W:$B" in
				feeder:*)  T='feeder: the open Sparrows Wi-Fi, for people'"'"'s devices' ;;
				flyway:5)  T='flyway: link to other perches, AP or client (perch ap), SAE, ch 108, batman-adv' ;;
				flyway:*)  T='flyway: mesh to the other units on ch 1 (802.11s, SAE), batman-adv' ;;
				join:*)    T='join: client of the Sparrows Wi-Fi, like a phone (not bridged)' ;;
			esac
			printf '    %-10s %s\n' "$FIRST" "$T"
			FIRST=''
		done
	done
	if [ "$RNS" = 1 ]; then
		if has "$U2 $U5" join; then W='wsta, the Wi-Fi client'; else W='br-lan, the village bridge'; fi
		printf '    %-10s %s\n' 'Services' "Reticulum relay + the Sparrows page, on $W"
	fi
	if [ "$NEST" = 1 ]; then
		printf '    %-10s %s\n' '' 'nest: router advertisements, DNS (sparrows.lan, catch-all), the welcome page,'
		printf '    %-10s %s\n' '' '      the message store (lxmd), on a fixed village address from the MAC'
	fi
	case "${LORA:-off}" in
		village,*) printf '    %-10s %s\n' 'LoRa' "village: the pocket radios' channel, joined to the village by Reticulum, ${LORA#*,} dBm" ;;
		flyway,*)  printf '    %-10s %s\n' 'LoRa' "flyway: a LoRa link to other villages (key: secrets/lora.key), ${LORA#*,} dBm" ;;
	esac
	if [ "${LORA:-off}" != off ]; then
		printf '    %-10s %s\n' '' '      a USB board with RNode firmware; the channel comes from lora.txt and the country'
	fi
}

# The devices of devices/ built from OpenWrt's profile $1, when the line names that profile itself (no
# devices/$1): OpenWrt's rpi-3 image also boots the Pi Zero 2 W. Built from the bare profile, such a device
# gets nothing of its device file: no name from its own MAC, no firmware or drivers it needs there, no
# locked /home, no door (seen 2026-12-13: a Pi Zero 2 W built as rpi-3 came up named "tree-", without
# them). Prints "name (what it is)" for each, or nothing
covered_by() {
	local P=$1 D N NM I
	[ ! -f "$HERE/devices/$P/device.conf" ] || return 0
	for D in "$HERE"/devices/*/device.conf; do
		[ -f "$D" ] || continue
		N=${D%/device.conf}; N=${N##*/}
		IFS='|' read -r NM _ I _ <<<"$(device_info "$N")"
		if [ "$I" = "$P" ]; then printf '%s (%s) ' "$N" "${NM:-$N}"; fi
	done
}

# Why a device line can't be built (nothing if it can): caught here, not on a mast
bad_line() {
	local R=$1 T=${2:-} P=${3:-} X2=${4:-} X5=${5:-} U=${6:--} SPEC='' LORA='' W X MAP LU
	# The columns after ui: uses=... then lora=..., each once (one string or several: split on purpose)
	# shellcheck disable=SC2048
	for W in ${*:7}; do
		case "$W" in
			uses=*) [ -z "$SPEC$LORA" ] || { echo "uses=... comes once, before lora=..."; return; }; SPEC=$W ;;
			lora=*) [ -z "$LORA" ] || { echo "lora=... comes once"; return; }; LORA=$W ;;
			*) echo "column '$W' is not uses=... or lora=... (too many columns?)"; return ;;
		esac
	done
	if [ -n "$SPEC" ]; then
		[[ "$R" =~ ^[a-z][a-z0-9-]*$ ]] || { echo "name '$R' (manual line): letters, digits and - only"; return; }
	else
		[[ "$R" =~ ^[a-z][a-z0-9+]*$ ]] || { echo "role '$R' is not a role or roles joined with +"; return; }
	fi
	[[ "$T" =~ ^[a-z0-9_-]+/[a-z0-9_-]+$ ]] || { echo "target '$T' is not name/subtarget"; return; }
	[ -n "$P" ] || { echo "no profile"; return; }
	# A profile is also a folder name in devices/: letters, digits and _ . , - only, never ..
	[[ "$P" =~ ^[A-Za-z0-9_][A-Za-z0-9_.,-]*$ ]] || { echo "profile '$P' is not an OpenWrt profile name"; return; }
	X=$(device_info "$P"); X=${X#*|}; X=${X%%|*}
	[ -z "$X" ] || [ "$X" = "$T" ] || { echo "target '$T': this device is $X (devices/$P/device.conf)"; return; }
	for X in "$X2" "$X5"; do
		[[ "$X" =~ ^(-|[0-9]|[12][0-9]|30)$ ]] || { echo "radio power '$X' is not - or 0 to 30 dBm"; return; }
	done
	[[ "$U" =~ ^(ui|-)$ ]] || { echo "6th column '$U' is not ui or -"; return; }
	MAP=$(uses_of "$R" "$P" "$X2" "$X5" "$SPEC $LORA") || { echo "$MAP"; return; }
	# The LoRa channel comes from the country: none in lora.txt, no LoRa (never a guess at a band)
	LU=${MAP##*|}; LU=${LU%,*}
	if [ "$LU" != off ] && [ -n "$COUNTRY" ] && [ -z "$(lora_channel "$LU" "$COUNTRY")" ]; then
		echo "lora=$LU: lora.txt has no LoRa channel for $COUNTRY (check your country's law, then add a line there)"
	fi
}

ib_name() { echo "openwrt-imagebuilder-${VER}-${1/\//-}.Linux-x86_64"; }

# The end of an SD-card image's last partition, in MiB, read from its partition table (MBR). OpenWrt's
# .img.gz has metadata after the gzip data: only the first 512 bytes are read
img_end_mb() {
	python3 -I -c '
import gzip, struct, sys
with gzip.open(sys.argv[1]) as f:
    mbr = f.read(512)
if len(mbr) < 512 or mbr[510:512] != b"\x55\xaa":
    sys.exit("no partition table")
end = 0
for i in range(4):
    e = mbr[446 + 16 * i: 462 + 16 * i]
    start, count = struct.unpack("<II", e[8:16])
    if e[4] and count:
        end = max(end, start + count)
print(-(-end * 512 // 1048576))
' "$1"
}

# The kit: the project's public files in one archive, which trees and nests offer for download
# (KIT_TO in tree/ and nest/role.conf), so anyone on the village can get what builds it. Made from git:
# only committed files, so keys/, secrets/ and build/ can't be in it. Made once per version, then
# checked for a private key. Prints the archive's path.
make_kit() {
	local K="$BUILD/kit/sparrows-kit-$VERSION.tar.gz" TOP
	if [ ! -s "$K" ]; then
		TOP=$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null) || { echo "Not a git checkout: no kit" >&2; return 1; }
		mkdir -p "$BUILD/kit"
		git -C "$TOP" archive --format=tar.gz --prefix=sparrows/ -o "$K.part" HEAD || { rm -f "$K.part"; return 1; }
		# A real key block starts its own line (this script only names the words, inside quotes)
		if tar -xzOf "$K.part" | grep -a -q -E '^-----BEGIN ([A-Z]+ )*PRIVATE KEY( BLOCK)?-----'; then
			rm -f "$K.part"; echo "The kit would hold a private key: not made. Check what is committed" >&2; return 1
		fi
		mv "$K.part" "$K"
	fi
	echo "$K"
}

# OpenWrt's signature on a file, checked with the public keys kept in trust/. The checksums only prove
# the download isn't broken; the signature proves it is OpenWrt's, whatever server or mirror it came
# from. gpgv is enough: python unpacks the keys, so GnuPG itself isn't needed. Prints who signed.
check_sig() {
	local FILE=$1 SIG=$2 KR="$BUILD/trust.gpg" GH="$BUILD/gnupg" STATUS ID
	command -v gpgv >/dev/null || { echo "gpgv is missing (Debian/Ubuntu: apt install gpgv), or CHECK_SIG=0 to skip this check" >&2; return 1; }
	compgen -G "$HERE/trust/*.asc" >/dev/null || { echo "No OpenWrt public key in trust/*.asc, or CHECK_SIG=0 to skip this check" >&2; return 1; }
	mkdir -p "$GH" && chmod 700 "$GH"
	python3 -I -c '
import base64, sys
out = open(sys.argv[1], "wb")              # armored key files -> one binary keyring, as gpgv reads it
for name in sys.argv[2:]:
    body, inside, header = [], False, False
    for line in open(name, encoding="ascii", errors="replace"):
        line = line.strip()
        if line.startswith("-----BEGIN PGP PUBLIC KEY BLOCK"):
            inside, header, body = True, True, []
        elif line.startswith("-----END PGP PUBLIC KEY BLOCK"):
            out.write(base64.b64decode("".join(body)))
            inside = False
        elif inside and header:
            header = line != ""            # the armor headers end at the first empty line
        elif inside and not line.startswith("="):
            body.append(line)
' "$KR" "$HERE"/trust/*.asc || return 1
	if STATUS=$(gpgv --homedir "$GH" --status-fd 1 --keyring "$KR" "$SIG" "$FILE" 2>/dev/null); then
		echo "$(basename "$FILE"): signed by OpenWrt key $(printf '%s\n' "$STATUS" | awk '$2 == "VALIDSIG" { print $NF }')" >&2
		return 0
	fi
	ID=$(printf '%s\n' "$STATUS" | awk '$2 == "NO_PUBKEY" { print $3 }')
	if [ -n "$ID" ]; then
		echo "$(basename "$FILE"): signed by key $ID, which is not in trust/. If openwrt.org lists it" >&2
		echo "  (https://openwrt.org/docs/guide-user/security/signatures), add it to trust/; or CHECK_SIG=0 to skip" >&2
	else
		echo "$(basename "$FILE"): signature check FAILED. Don't use this download (CHECK_SIG=0 skips the check)" >&2
	fi
	return 1
}

# A file checked by its sha256 and kept: fetched only when it is missing or doesn't match. A download
# goes to .part first, so a cut-off one never passes for the real file. A progress bar in a terminal
fetch() {
	local URL=$1 FILE=$2 SUM=$3 PROGRESS=()
	if echo "$SUM  $FILE" | sha256sum -c --status - 2>/dev/null; then return 0; fi
	mkdir -p "$(dirname "$FILE")"
	echo "Fetching ${FILE##*/}..." >&2
	[ ! -t 2 ] || PROGRESS=(--show-progress)
	# The builder page reads the progress bar too (SPARROWS_PROGRESS=1): it has no terminal
	[ "${SPARROWS_PROGRESS:-0}" != 1 ] || PROGRESS=(--show-progress --progress=bar:force:noscroll)
	wget -q "${PROGRESS[@]}" -O "$FILE.part" "$URL" || { rm -f "$FILE.part"; echo "Download failed: $URL" >&2; return 1; }
	echo "$SUM  $FILE.part" | sha256sum -c --status - || { rm -f "$FILE.part"; echo "${FILE##*/}: checksum FAILED" >&2; return 1; }
	mv "$FILE.part" "$FILE"
}

# Image Builder for a target. What OpenWrt publishes is kept in build/dl: its signed checksums and the
# Image Builder itself. Unpacked again from there when needed (FRESH=1, or the folder is gone);
# downloaded again only when the kept file is missing or doesn't match the checksums. Runs in a subshell.
get_ib() (
	TARGET=$1 FRESH=${2:-0}
	IB=$(ib_name "$TARGET")
	URL="https://downloads.openwrt.org/releases/${VER}/targets/${TARGET}"
	D="$BUILD/dl"
	mkdir -p "$D" && cd "$BUILD" || exit 1
	[ "$FRESH" = 0 ] || rm -rf "$IB"
	if [ -d "$IB" ]; then ib_prepare "$IB"; exit; fi
	# OpenWrt's checksums for this release and target, with their signature: fetched once, checked every time
	if [ ! -s "$D/$IB.sha256sums" ]; then
		wget -q -O "$D/$IB.sha256sums.part" "$URL/sha256sums" && mv "$D/$IB.sha256sums.part" "$D/$IB.sha256sums" || \
			{ rm -f "$D/$IB.sha256sums.part"; echo "No $VER release for $TARGET" >&2; exit 1; }
		rm -f "$D/$IB.sha256sums.asc"
	fi
	if [ "$CHECK_SIG" = 1 ]; then
		[ -s "$D/$IB.sha256sums.asc" ] || wget -q -O "$D/$IB.sha256sums.asc" "$URL/sha256sums.asc" || \
			{ rm -f "$D/$IB.sha256sums.asc"; echo "No signature at $URL/sha256sums.asc (CHECK_SIG=0 skips this check)" >&2; exit 1; }
		check_sig "$D/$IB.sha256sums" "$D/$IB.sha256sums.asc" || exit 1
	fi
	SUM=$(awk -v f="$IB.tar.zst" '$2 == f || $2 == "*" f { print $1 }' "$D/$IB.sha256sums")
	[ -n "$SUM" ] || { echo "$IB.tar.zst is not in OpenWrt's checksums for $TARGET" >&2; exit 1; }
	fetch "$URL/$IB.tar.zst" "$D/$IB.tar.zst" "$SUM" || exit 1
	# Unpacked aside, then moved: a cut-off unpack is never taken for a complete Image Builder
	echo "Unpacking the Image Builder for $TARGET ($VER)..." >&2
	rm -rf "$IB.part" && mkdir "$IB.part"
	tar -C "$IB.part" --zstd -xf "$D/$IB.tar.zst" && mv "$IB.part/$IB" "$IB" && rmdir "$IB.part" || exit 1
	ib_prepare "$IB"
)

# What build.sh changes in an Image Builder, each time it is used (an Image Builder unpacked by an older
# build.sh gets it too). Added 2026-12-09, after a build log showed both:
# - squashfs images only. A Pi's Image Builder also made ext4 images, which the build threw away (going back
#   to the image's defaults needs squashfs): for a Pi 4 nest, 2 GB written and compressed for nothing
# - OpenWrt's packages kept beside it, in build/dl/packages-<release>, not inside it: an Image Builder
#   unpacked again never downloads them again, and the Image Builders of one release share them. apk names
#   each kept package by its name, version and hash (${name}-${version}.${hash:8}.apk), so two devices'
#   different builds of one package never take each other's place
ib_prepare() {
	local IBD=$1 C="$BUILD/dl/packages-$VER"
	if grep -q '^CONFIG_TARGET_ROOTFS_SQUASHFS=y' "$IBD/.config" 2>/dev/null && grep -q '^CONFIG_TARGET_ROOTFS_EXT4FS=y' "$IBD/.config"; then
		sed -i 's/^CONFIG_TARGET_ROOTFS_EXT4FS=y$/# CONFIG_TARGET_ROOTFS_EXT4FS is not set/' "$IBD/.config"
	fi
	mkdir -p "$C"
	if [ ! -L "$IBD/dl" ]; then
		# What the Image Builder already kept moves to the shared place (what is there already stays)
		if [ -d "$IBD/dl" ]; then
			find "$IBD/dl" -mindepth 1 -maxdepth 1 -exec mv -n -t "$C" {} + 2>/dev/null || true
			rm -rf "$IBD/dl"
		fi
		# A relative link: the build folder can be moved or renamed
		ln -s "../dl/packages-$VER" "$IBD/dl"
	fi
}

# A device left out of this build: said now, and again in the summary at the end
skip() { echo "$*" >&2; echo "$*" >> "$BUILD/.skipped"; exit 0; }

# Everything a device line says, as variables in the calling subshell: what each interface does, the
# names, the device, the locked /home, the radio keys, the packages, and the kind and base that a light
# update (a layer) must match. LAYER_ONLY=1: for a layer, which carries no secret, so none is needed
line_setup() {
	ROLE=$1 TARGET=$2 PROFILE=$3 TX2=$4 TX5=$5 UIOK=${6:--} SPEC="${*:7}"
	MAP=$(uses_of "$ROLE" "$PROFILE" "$TX2" "$TX5" "$SPEC") || die "$ROLE $PROFILE: $MAP"
	IFS='|' read -r PORTS USE2 USE5 RNS NEST LORA <<<"$MAP"
	[ "$USE2" != off ] || USE2=''
	[ "$USE5" != off ] || USE5=''
	# A LoRa board: its use and power from the line, its channel from lora.txt and the country
	LORA_USE='' LORA_TX='' LORA_CH=''
	if [ "$LORA" != off ]; then
		LORA_USE=${LORA%,*} LORA_TX=${LORA#*,}
		[[ "$COUNTRY" =~ ^[A-Z]{2}$ ]] || die "$ROLE $PROFILE: lora= needs the country first (COUNTRY in local.conf)"
		LORA_CH=$(lora_channel "$LORA_USE" "$COUNTRY")
		[ -n "$LORA_CH" ] || die "$ROLE $PROFILE: lora.txt has no LoRa channel for $COUNTRY. Check your country's law, then add a line there"
		read -r _ _ _ _ LORA_ERP _ <<<"$LORA_CH"
		echo "$ROLE $PROFILE: LoRa $LORA_USE at $LORA_TX dBm on the board. $COUNTRY's limit is $LORA_ERP dBm ERP: an antenna of $((LORA_ERP + 2 - LORA_TX)) dBi at most (ERP = power + antenna gain - cable loss - 2.15)" >&2
	fi
	NAMEROLE=${ROLE//+/-}            # tree+feeder -> tree-feeder: in the unit's name and the image's
	WITH_UI=0 NAME="sparrows-$NAMEROLE"

	# --- A device that needs more than a line: devices/<name>/device.conf (see profiles.txt) ---
	IB_PROFILE=$PROFILE DEV_PACKAGES='' MACDEV='' CH2='' FW_URL='' FW_DIR='' FW_FILES='' ROOTFS_MB='' HOME_START_MB=''
	DEV="$HERE/devices/$PROFILE"
	if [ -f "$DEV/device.conf" ]; then
		# shellcheck source=/dev/null
		. "$DEV/device.conf"
	else
		DEV=''
	fi
	if [ "$UI" = 1 ]; then
		if [ "$UIOK" = ui ]; then
			WITH_UI=1 NAME="sparrows-$NAMEROLE-ui"
		else
			echo "$ROLE $PROFILE: too small for the web interface (profiles.txt), built without it" >&2
		fi
	fi
	# The locked /home: on SD-card devices that say where it starts, for units that keep identities
	# (Reticulum: the message store, the Sparrows page node)
	LOCKED_HOME=0
	if [ -n "$HOME_START_MB" ] && [ "$RNS" = 1 ]; then LOCKED_HOME=1; fi

	# --- SAE passphrase for each flyway: 5 GHz (perch) and 2.4 GHz (hedge) ---
	KEYS=''
	if has "$USE5" flyway; then KEYS="$KEYS flyway.key"; fi
	if has "$USE2" flyway; then KEYS="$KEYS hedge.key"; fi
	if [ "$LORA_USE" = flyway ]; then KEYS="$KEYS lora.key"; fi
	[ "${LAYER_ONLY:-0}" = 0 ] || KEYS=''
	for KEYF in $KEYS; do
		[ -s "$HERE/secrets/$KEYF" ] || die "$ROLE $PROFILE: put the key in secrets/$KEYF first"
		radio_key_ok "$HERE/secrets/$KEYF" || \
			die "secrets/$KEYF must be one line of 8 to 63 printable ASCII characters (no accents)"
		[ "$KEYF" != lora.key ] || lora_key_ok "$HERE/secrets/$KEYF" || \
			die "secrets/lora.key must be one line of 8 to 63 letters and digits only (it goes in Reticulum's config)"
	done

	# --- What Reticulum and the nest need beyond OpenWrt (tree/role.conf, nest/role.conf) ---
	WHEELS='' HANDBOOK_TO='' KIT_TO='' LICENSES_TO='' PKG_nest=''
	if [ "$RNS" = 1 ]; then
		# shellcheck source=/dev/null
		. "$HERE/tree/role.conf"
	fi
	if [ "$NEST" = 1 ]; then
		# shellcheck source=/dev/null
		. "$HERE/nest/role.conf"
	fi

	# --- The packages: the base, then what the uses need, each package once. usign in every image: it
	# checks the signatures of light updates (sparrows-layer) ---
	PACKAGES="$BASE"
	if [ "$NEST" = 1 ]; then PACKAGES=$(printf '%s\n' $BASE | grep -v -x -e -dnsmasq -e -odhcpd-ipv6only | tr '\n' ' '); fi
	if has "$USE2 $USE5" flyway; then PACKAGES="$PACKAGES $PKG_flyway"; fi
	if has "$USE2 $USE5" join; then PACKAGES="$PACKAGES $PKG_join"; fi
	if [ "$RNS" = 1 ]; then PACKAGES="$PACKAGES $PKG_reticulum $PKG_lora"; fi
	if [ "$LOCKED_HOME" = 1 ]; then PACKAGES="$PACKAGES $PKG_home"; fi
	PACKAGES="$PACKAGES $PKG_nest $PKG_layer $DEV_PACKAGES"
	[ "$WITH_UI" = 0 ] || PACKAGES="$PACKAGES $PKG_ui"
	PACKAGES=$(printf '%s\n' $PACKAGES | awk '!seen[$0]++' | tr '\n' ' ')

	# --- Kind and base: a layer goes only on a unit of its kind (line and web interface), built on the
	# same base (OpenWrt release, device, packages, Python wheels, firmware). Another base needs an image
	KIND="$NAMEROLE@$PROFILE"
	[ "$WITH_UI" = 0 ] || KIND="$KIND+ui"
	BASE_ID=$(printf 'openwrt %s\ntarget %s\nprofile %s\npackages %s\nwheels %s\nfirmware %s\n' "$VER" "$TARGET" \
		"$IB_PROFILE" "$(printf '%s\n' $PACKAGES | sort | tr '\n' ' ')" "$(printf '%s\n' "$WHEELS" | awk 'NF { print $1 }' | tr '\n' ' ')" \
		"$(printf '%s\n' "$FW_FILES" | awk 'NF { print $1 }' | tr '\n' ' ')" | sha256sum | cut -c1-64)
}

# The Sparrows files of a line, into the folder $1: the common base, what the uses need, the settings,
# the keys. A layer carries the part of them sparrows-layer allows (never a key, never a secret)
sparrows_files() {
	local F=$1 KEYF D A B C X W
	rm -rf "$F"
	cp -a "$HERE/common/files" "$F"
	cp -a "$HERE/station/files/." "$F/"
	if has "$USE5" flyway; then cp -a "$HERE/perch/files/." "$F/"; fi      # the perch tool
	if [ "$RNS" = 1 ]; then cp -a "$HERE/tree/files/." "$F/"; fi          # Reticulum + the page
	if [ "$NEST" = 1 ]; then cp -a "$HERE/nest/files/." "$F/"; fi         # RA, DNS, welcome page, lxmd
	if [ "$LOCKED_HOME" = 1 ]; then cp -a "$HERE/home/files/." "$F/"; fi  # the locked /home
	install -d -m 755 "$F/etc/sparrows"
	if [ "${LAYER_ONLY:-0}" = 0 ]; then
		install -d -m 700 "$F/etc/dropbear"
		# Type and key only: the comment at the end of a .pub file (often user@laptop) would name the admin
		# to anyone who reads the card
		awk 'NF >= 2 && $1 ~ /^(ssh-|ecdsa-|sk-)/ { print $1, $2 }' "$HERE"/keys/*.pub > "$F/etc/dropbear/authorized_keys"
		[ -s "$F/etc/dropbear/authorized_keys" ] || die "No usable key in keys/*.pub (a line starts with ssh-ed25519, ssh-rsa, ecdsa-... or sk-...)"
		chmod 600 "$F/etc/dropbear/authorized_keys"
	fi
	printf "ROLE='%s'\nTX2='%s'\nTX5='%s'\nPORTS='%s'\nUSE2='%s'\nUSE5='%s'\nRETICULUM='%s'\nNEST='%s'\nCOUNTRY='%s'\n" \
		"$NAMEROLE" "$TX2" "$TX5" "$PORTS" "$USE2" "$USE5" "$RNS" "$NEST" "$COUNTRY" > "$F/etc/sparrows/station"
	# BUILT and LAYER come from the build's number (STAMP): a second signer rebuilding the same layer
	# gets the same bytes
	printf "SPARROWS_VERSION='%s'\nOPENWRT='%s'\nBUILT='%s'\nLINE='%s'\nLAYER='%s'\n" "$VERSION" "$VER" \
		"${STAMP:0:4}-${STAMP:4:2}-${STAMP:6:2}" "$ROLE $TARGET $PROFILE $TX2 $TX5 $UIOK${SPEC:+ $SPEC}" "$STAMP" > "$F/etc/sparrows/version"
	[ -z "$MACDEV" ] || printf "MACDEV='%s'\n" "$MACDEV" >> "$F/etc/sparrows/station"
	[ -z "$CH2" ] || printf "CH2='%s'\n" "$CH2" >> "$F/etc/sparrows/station"
	[ "$LOCKED_HOME" = 0 ] || printf "HOME_START_MB='%s'\n" "$HOME_START_MB" >> "$F/etc/sparrows/station"
	# The LoRa board's use and channel: /usr/sbin/sparrows-lora writes Reticulum's block from them
	if [ -n "$LORA_USE" ]; then
		read -r D A B C X W <<<"$LORA_CH"
		printf "LORA='%s'\nLORA_TX='%s'\nLORA_FREQ='%s'\nLORA_BW='%s'\nLORA_SF='%s'\nLORA_CR='%s'\nLORA_AIRTIME='%s'\n" \
			"$LORA_USE" "$LORA_TX" "$D" "$A" "$B" "$C" "$W" >> "$F/etc/sparrows/station"
	fi
	# The approvers of the locked /home: their public keys only, never a name or a note
	if [ "${LAYER_ONLY:-0}" = 0 ] && [ "$LOCKED_HOME" = 1 ] && [ -f "$HERE/keys/approvers.txt" ]; then
		approver_keys > "$F/etc/sparrows/approvers" || die "keys/approvers.txt: fix it first"
		chmod 644 "$F/etc/sparrows/approvers"
	fi
	if [ -n "$DEV" ] && [ -d "$DEV/files" ]; then
		cp -a "$DEV/files/." "$F/"
	fi
	for KEYF in $KEYS; do
		install -m 600 "$HERE/secrets/$KEYF" "$F/etc/sparrows/$KEYF"
	done
	if [ "$WITH_UI" = 1 ]; then
		cp -a "$HERE/ui/files/." "$F/"
	fi
	# Light updates: the signers' public keys (keys/signers/), how many must sign, and what this unit is.
	# Only an image sets them: a layer never carries them
	if [ "${LAYER_ONLY:-0}" = 0 ]; then
		install -d -m 755 "$F/etc/sparrows/signers"
		signer_keys | while read -r D; do install -m 644 "$HERE/keys/signers/$D" "$F/etc/sparrows/signers/$D"; done
		signers_needed > "$F/etc/sparrows/signers/needed"
		printf "LAYER_KIND='%s'\nLAYER_BASE='%s'\nLAYER_NUMBER='%s'\nLAYER_VERSION='%s'\n" "$KIND" "$BASE_ID" "$STAMP" \
			"$VERSION" > "$F/etc/sparrows/layer"
	fi
	# Nothing in the image writable by others than root: a unit runs services as other users (rns), and
	# a file they could change and root runs would hand them root. Files from a Windows folder shared
	# with the builder's container arrive writable by all (seen on such shares; the kit has none)
	chmod -R go-w "$F"
	chmod 755 "$F"/etc/uci-defaults/*
	for D in usr/sbin usr/bin etc/init.d; do
		if [ -d "$F/$D" ]; then chmod 755 "$F/$D"/*; fi
	done
	# Nomad Network runs a page that is executable (the guestbook): it must stay so in the image
	if [ -f "$F/usr/share/sparrows/nomadnet/pages/guestbook.mu" ]; then chmod 755 "$F/usr/share/sparrows/nomadnet/pages/guestbook.mu"; fi
}

# ---------------------------------------------------------------- made once (added 2026-12-09)
# An image is built only when something that goes into it changed. Each version folder keeps, in a
# hidden file .inputs, a line per image: the sha256 of its inputs, the sha256 of the image, its name.

# How build.sh makes an image beyond what goes in it (make's options, what ib_prepare changes). Part of
# every image's inputs: change it when that changes, so no earlier image is taken for one made the new way
RECIPE='2026-12-09'

# One sha256 for a folder: each path, its kind and mode, each file's content, each link's target. The
# lines that change at every build (its number and version, in /etc/sparrows/version and layer) are left
# out: the image is the same without them
tree_sum() {
	python3 -I -c '
import hashlib, os, stat, sys
root = sys.argv[1]
drop = {"etc/sparrows/version": (b"SPARROWS_VERSION=", b"BUILT=", b"LAYER="),
        "etc/sparrows/layer": (b"LAYER_NUMBER=", b"LAYER_VERSION=")}
out = hashlib.sha256()
for d, dirs, files in os.walk(root):
    dirs.sort()
    for name in sorted(dirs + files):
        p = os.path.join(d, name)
        rel = os.path.relpath(p, root)
        st = os.lstat(p)
        mode = stat.S_IMODE(st.st_mode)
        if stat.S_ISLNK(st.st_mode):
            line = "l %s %s" % (rel, os.readlink(p))
        elif stat.S_ISDIR(st.st_mode):
            line = "d %s %o" % (rel, mode)
        else:
            with open(p, "rb") as f:
                data = f.read()
            if rel in drop:
                data = b"".join(x for x in data.splitlines(True) if not x.startswith(drop[rel]))
            line = "f %s %o %s" % (rel, mode, hashlib.sha256(data).hexdigest())
        out.update(line.encode("utf-8", "surrogateescape") + b"\n")
print(out.hexdigest())
' "$1"
}

# What an image is made from, as one sha256: the recipe, the release, the device, the image's name, the
# root partition's size, the Image Builder (its sha256), every package with its version (MANIFEST, from
# make manifest), and the files of FILES ($1). A newer package (a security fix) is a new input: rebuilt
image_inputs() {
	local IBN IBSUM
	IBN=$(ib_name "$TARGET")
	IBSUM=$(awk -v f="$IBN.tar.zst" '$2 == f || $2 == "*" f { print $1 }' "$BUILD/dl/$IBN.sha256sums" 2>/dev/null || true)
	[ -n "$IBSUM" ] || return 1
	{
		printf 'recipe %s\nopenwrt %s\ntarget %s\nprofile %s\nname %s\nrootfs %s\nimagebuilder %s\n' \
			"$RECIPE" "$VER" "$TARGET" "$IB_PROFILE" "$NAME" "$ROOTFS_MB" "$IBSUM"
		printf '%s\n' "$MANIFEST" | LC_ALL=C sort
		tree_sum "$1"
	} | sha256sum | cut -c1-64
}

# The images already made from these inputs ($1): the folder of build/images that holds them, a tab,
# their names. This version's folder first, else the newest; each file must still match its sha256.
# Nothing when there is none
find_made() {
	local D L T BT=-1 BEST=''
	for D in "$OUT"/*/; do
		D=${D%/}
		{ [ ! -L "$D" ] && [ "${D##*/}" != latest ] && [ -f "$D/.inputs" ]; } || continue
		L=$(awk -v fp="$1" '$1 == fp && NF == 3 { print $2 "  " $3 }' "$D/.inputs")
		[ -n "$L" ] || continue
		( cd "$D" && printf '%s\n' "$L" | sha256sum -c --status - ) 2>/dev/null || continue
		if [ "$D" = "$OUT/$VERSION" ]; then BEST=$D; break; fi
		T=$(stat -c %Y "$D/.inputs")
		if [ "$T" -gt "$BT" ]; then BT=$T BEST=$D; fi
	done
	[ -n "$BEST" ] || return 0
	printf '%s\t%s\n' "$BEST" "$(awk -v fp="$1" '$1 == fp && NF == 3 { printf "%s ", $3 }' "$BEST/.inputs")"
}

# The inputs of images now in folder $1: $2 = their inputs' sha256, then their names. Lines for these
# names, or for files no longer there, are replaced or dropped
inputs_record() {
	local V=$1 FP=$2 A B C N
	shift 2
	{
		if [ -f "$V/.inputs" ]; then
			awk -v names="$*" 'BEGIN { n = split(names, a, " "); for (i = 1; i <= n; i++) skip[a[i]] = 1 }
				NF == 3 && !($3 in skip)' "$V/.inputs" | while read -r A B C; do
				if [ -e "$V/$C" ]; then echo "$A $B $C"; fi
			done
		fi
		for N in "$@"; do echo "$FP $(sha256sum < "$V/$N" | cut -c1-64) $N"; done
	} > "$V/.inputs.part"
	mv "$V/.inputs.part" "$V/.inputs"
}

# What one image's build leaves behind, removed when it ends (built, used again, skipped or stopped):
# its staging folder (FILES) and, in the Image Builder, the unit's root filesystem, the filesystem
# images, the raw card images and the output folder. Each held the image's radio keys, and the next
# build makes them again from nothing anyway. The Image Builder itself and the kept packages stay
build_leftovers() {
	local IBD
	[ -z "${F:-}" ] || rm -rf "$F"
	[ -n "${TARGET:-}" ] || return 0
	IBD="$BUILD/$(ib_name "$TARGET")"
	[ -d "$IBD" ] || return 0
	rm -rf "${IBD:?}/bin" "$IBD"/build_dir/target-*/root-* "$IBD"/build_dir/target-*/root.orig-* \
		"$IBD"/build_dir/target-*/linux-*/root.* "$IBD"/build_dir/target-*/linux-*/tmp \
		"$IBD"/build_dir/target-*/linux-*/target-dir-*
}

# Build one image. Runs in a subshell: "exit 0" skips this device, any error stops the build.
build_one() (
	line_setup "$@"
	F="$BUILD/files-$NAMEROLE-$PROFILE"
	trap build_leftovers EXIT
	sparrows_files "$F"
	# Firmware the device needs and OpenWrt doesn't ship: fetched once, checked file by file
	if [ -n "$FW_FILES" ]; then
		C="$BUILD/firmware/$PROFILE"
		mkdir -p "$C" "$F/$FW_DIR"
		while read -r SUM FILE; do
			[ -n "$FILE" ] || continue
			fetch "$FW_URL/$FILE" "$C/$FILE" "$SUM" || die "$ROLE $PROFILE: firmware $FILE"
			install -m 644 "$C/$FILE" "$F/$FW_DIR/$FILE"
		done <<<"$FW_FILES"
	fi

	# --- Reticulum: Python wheels (tree/role.conf), fetched once, checked, unpacked into the image ---
	if [ -n "$WHEELS" ]; then
		C="$BUILD/wheels"
		mkdir -p "$C" "$F/usr/lib/sparrows/python"
		while read -r SUM URL; do
			[ -n "$URL" ] || continue
			W="$C/${URL##*/}"
			fetch "$URL" "$W" "$SUM" || die "$ROLE $PROFILE: Python wheel ${URL##*/}"
			python3 -I -m zipfile -e "$W" "$F/usr/lib/sparrows/python/"
		done <<<"$WHEELS"
	fi
	# --- Licences: each piece's own text, beside it in the image, in /usr/share/sparrows/licenses ---
	# A wheel brings its licence in its .dist-info; when it brings none (rns and lxmf today), the text
	# comes from licenses/<name>.txt. No licence text = no image: what we hand on carries its notice
	L="$F/usr/share/sparrows/licenses"
	mkdir -p "$L"
	[ -f "$HERE/../LICENSE" ] || die "No LICENSE next to sparrows-openwrt/: the project's own licence goes in every image"
	install -m 644 "$HERE/../LICENSE" "$L/sparrows-network.txt"
	cat > "$L/openwrt.txt" <<-EOT
		OpenWrt $VER, target $TARGET: this image is OpenWrt's own packages, unchanged, put together
		with OpenWrt's Image Builder. Each package keeps its licence: GPL-2.0 for Linux and most
		tools, other free licences for some packages.
		Their source code, for this exact release:
		  https://github.com/openwrt/openwrt/tree/v$VER   (and the package feeds it names)
		  https://downloads.openwrt.org/releases/$VER/
	EOT
	if [ -n "$FW_FILES" ]; then
		printf '%s\n' "Wi-Fi firmware in $FW_DIR, from the Raspberry Pi firmware-nonfree repository:" \
			"  ${FW_URL%/debian/*}" "under its maker's licence, kept in that repository. It may be used, not changed;" \
			"images that hold it are for the village's own units, never a public kit." > "$L/firmware.txt"
	fi
	if [ -d "$F/usr/lib/sparrows/python" ]; then
		for DI in "$F"/usr/lib/sparrows/python/*.dist-info; do
			N=${DI##*/}; N=${N%.dist-info}      # e.g. rns-1.6.1
			D=${N%-*}                           # e.g. rns
			mapfile -t LF < <(find "$DI" -type f \( -iname 'LICEN[CS]E*' -o -iname 'COPYING*' \) | sort)
			if [ "${#LF[@]}" -gt 0 ]; then
				cat "${LF[@]}" > "$L/$N.txt"
			elif [ -f "$HERE/licenses/$D.txt" ]; then
				install -m 644 "$HERE/licenses/$D.txt" "$L/$N.txt"
			else
				die "$ROLE $PROFILE: $N brings no licence text. Put it in licenses/$D.txt first"
			fi
		done
	fi
	{
		echo "The licences of the software in this unit, one file per piece. Each keeps its own licence."
		echo "Respect them: see the Sparrows Tao, \"Licences and thanks\"."
		echo
		echo "Reticulum (rns) and LXMF are under the Reticulum License. Never use them in a system"
		echo "built to harm people, never to make or train AI or machine-learning models, and keep"
		echo "their notice with every copy."
		echo
		( cd "$L" && ls -1 | grep -v -x index.txt )
	} > "$L/index.txt"
	for H in $LICENSES_TO; do mkdir -p "$F/$H" && cp -a "$L/." "$F/$H/"; done
	# The built handbook: offered by the page node, and the welcome page of a nest
	if [ -n "$HANDBOOK_TO" ]; then
		if [ -f "$HERE/../tao/index.html" ]; then
			for H in $HANDBOOK_TO; do install -D -m 644 "$HERE/../tao/index.html" "$F/$H"; done
		else
			echo "$ROLE $PROFILE: no ../tao/index.html next to the build tree, so no handbook file in the image" >&2
		fi
	fi
	# The kit, next to the handbook, with its checksum (the line sha256sum -c reads)
	if [ -n "$KIT_TO" ]; then
		if K=$(make_kit); then
			for H in $KIT_TO; do
				install -D -m 644 "$K" "$F/$H"
				printf '%s  %s\n' "$(sha256sum "$K" | cut -d' ' -f1)" "${H##*/}" > "$F/$H.sha256"
			done
		else
			echo "$ROLE $PROFILE: no kit in this image" >&2
		fi
	fi

	get_ib "$TARGET" || die "No Image Builder for $TARGET"
	cd "$BUILD/$(ib_name "$TARGET")"
	# The profile list. An Image Builder that doesn't run (a cut-off unpack, a moved folder) is unpacked
	# once more from the kept download, then said as such: never taken for a missing profile
	if ! INFO=$(make info 2>&1); then
		echo "$ROLE $PROFILE: the Image Builder doesn't run, unpacking it again from build/dl..." >&2
		cd "$BUILD" && get_ib "$TARGET" 1 && cd "$BUILD/$(ib_name "$TARGET")" || die "No Image Builder for $TARGET"
		INFO=$(make info 2>&1) || die "$ROLE $PROFILE: the Image Builder doesn't run (make info):"$'\n'"$(printf '%s\n' "$INFO" | tail -n 4)"
	fi
	printf '%s\n' "$INFO" | grep -q "^$IB_PROFILE:" || skip "$ROLE $PROFILE: no profile $IB_PROFILE in OpenWrt $VER $TARGET"
	[ -z "$DEV" ] || NAME="$NAME-$PROFILE"       # e.g. sparrows-feeder-rpi-zero-2-w-...-rpi-3-...
	# Image names: openwrt-<release>-<NAME>-<target>-<profile>-squashfs-factory.bin. Matched exactly, so
	# sparrows-feeder never picks up sparrows-feeder-ui, and no image of an earlier run passes for this one
	STEM="$NAME-${TARGET/\//-}-$IB_PROFILE"
	rm -f bin/targets/"$TARGET"/*-"$STEM"-*
	# Every package the image would hold, dependencies included, with its version: the Image Builder
	# lists them before building. For the hard rules below, and for this image's inputs
	MANIFEST=''
	if ! MANIFEST=$(make manifest PROFILE="$IB_PROFILE" PACKAGES="$PACKAGES" STRIP_ABI=1 2>"$BUILD/.manifest.err"); then
		MANIFEST=''
		if [ "$CHECK_RULES" = 1 ]; then
			cat "$BUILD/.manifest.err" >&2
			# Seen 2026-11-22: the laptop was on the Sparrows Wi-Fi, which has no Internet
			if grep -q 'wget: exited with error' "$BUILD/.manifest.err"; then
				die "$ROLE $PROFILE: OpenWrt's packages could not be downloaded. The Image Builder fetches the ones it doesn't have yet: connect this laptop to the Internet (not the Sparrows Wi-Fi) and build again"
			fi
			die "$ROLE $PROFILE: the Image Builder can't put these packages together (make manifest)"
		fi
	fi
	# The hard rules, checked by the machine. Seen 2026-11-20: luci-light brought a firewall back
	if [ "$CHECK_RULES" = 1 ]; then
		NO="$FORBIDDEN"; [ "$WITH_UI" = 1 ] || NO="$NO $FORBIDDEN_NO_UI"
		# A nest is the one unit that sends RAs and answers DNS (no DHCP), and serves the page.
		# Still no firewall, no PPP, no DHCPv6 server
		if [ "$NEST" = 1 ]; then NO=$(printf '%s\n' $NO | grep -v -x -e dnsmasq -e odhcpd-ipv6only -e uhttpd | tr '\n' ' '); fi
		BAD=$(printf '%s\n' "$MANIFEST" | awk -v no="$NO" 'BEGIN { split(no, a); for (i in a) f[a[i]] = 1 }
			($1 in f) { printf "%s ", $1 }')
		[ -z "$BAD" ] || die "$ROLE $PROFILE: the image would hold ${BAD}against the hard rules (no DHCP, RA, firewall or PPP on a station; no web interface unless asked). Fix the package lists in build.sh, or CHECK_RULES=0 to build it anyway"
	fi
	# SD-card devices: the root partition's size, which holds the system and, after it, the space where
	# the unit keeps its changes and data. OpenWrt's default is small (104 MB on a Pi): device.conf can
	# ask for more with ROOTFS_MB, up to the locked /home (HOME_START_MB)
	SIZE=()
	[ -z "$ROOTFS_MB" ] || SIZE=(ROOTFS_PARTSIZE="$ROOTFS_MB")
	V="$OUT/$VERSION"
	# Made already? The same inputs (packages and their versions, files, device, release) make the same
	# image: then the one made before is used again, and nothing is built (added 2026-12-09)
	FP='' MADE='' SRC=''
	if [ -n "$MANIFEST" ]; then FP=$(image_inputs "$F") || FP=''; fi
	[ -z "$FP" ] || MADE=$(find_made "$FP")
	IMGS=()
	if [ -n "$MADE" ]; then
		SRC=${MADE%%$'\t'*}
		for I in ${MADE#*$'\t'}; do IMGS+=("$SRC/$I"); done
		if [ "$SRC" = "$V" ]; then
			echo "$ROLE $PROFILE: nothing changed since this version's image was made: kept, not rebuilt"
		else
			echo "$ROLE $PROFILE: nothing changed since the image of ${SRC##*/}: used again, not rebuilt"
		fi
	else
		if ! make image PROFILE="$IB_PROFILE" PACKAGES="$PACKAGES" FILES="$F" EXTRA_IMAGE_NAME="$NAME" "${SIZE[@]}"; then
			# With the web interface, too big for the flash is the usual reason: skip it, build the others
			[ "$WITH_UI" = 0 ] || skip "$ROLE $PROFILE: no image with the web interface (too big?): build it without, or set ui to - in profiles.txt"
			die "$ROLE $PROFILE: make image failed (its messages are above)"
		fi
		# .bin for most routers, .img.gz for SD-card devices such as the Raspberry Pi. squashfs only
		# (ib_prepare): going back to the image's defaults (firstboot) needs it. An Image Builder that
		# makes ext4 or initramfs images anyway: they are left out (initramfs runs from RAM only)
		shopt -s nullglob
		for I in bin/targets/"$TARGET"/*-"$STEM"-*{.bin,.img.gz}; do
			case "$I" in *-ext4-*|*-initramfs-*) ;; *) IMGS+=("$I") ;; esac
		done
		shopt -u nullglob
		[ "${#IMGS[@]}" -gt 0 ] || die "$ROLE $PROFILE: make image gave no .bin or .img.gz"
	fi
	# Never past the locked /home: an update writes the whole image, and must stop before HOME_START_MB.
	# Checked on every image of a device that has one, whatever its role (a unit may change role)
	if [ -n "$HOME_START_MB" ]; then
		for I in "${IMGS[@]}"; do
			case "$I" in *.img.gz) ;; *) continue ;; esac
			E=$(img_end_mb "$I") || die "$ROLE $PROFILE: can't read the partition table of ${I##*/}"
			[ "$E" -le "$HOME_START_MB" ] || die "$ROLE $PROFILE: ${I##*/} ends at $E MiB, past the start of the locked /home ($HOME_START_MB MiB, devices/$PROFILE/device.conf). An update with it would overwrite /home: make ROOTFS_MB smaller"
		done
	fi
	# Into this version's folder, where they replace this device's earlier images (any release, with or
	# without -ui). Other devices' stay. An image used again is linked there, not copied: one file on
	# the disk for both folders (a copy where links can't be made)
	if [ "$SRC" != "$V" ]; then
		mkdir -p "$V"
		rm -f "$V"/*-"sparrows-$NAMEROLE"{,-ui}"${DEV:+-$PROFILE}-${TARGET/\//-}-$IB_PROFILE"-*
		for I in "${IMGS[@]}"; do
			if [ -n "$SRC" ]; then
				ln "$I" "$V/" 2>/dev/null || cp -p "$I" "$V/"
			else
				mv "$I" "$V/"
			fi
		done
	fi
	[ -z "$FP" ] || inputs_record "$V" "$FP" "${IMGS[@]##*/}"
	printf '%s\n' "${IMGS[@]##*/}" >> "$BUILD/.built"
	[ -z "$SRC" ] || printf '%s\n' "${IMGS[@]##*/}" >> "$BUILD/.reused"
)

# ---------------------------------------------------------------- outdated data (added 2026-12-09)

# What no build will use again, removed at the end of each build and by  ./build.sh clean  (CLEAN=0
# keeps it all; ./build.sh clean show  only lists it). Never what a build still uses, so nothing is
# downloaded or built again because of it:
# - build/images: for each device, its newest image and the one before it stay (to go back to), and
#   every image of a release (a folder named as a git tag). An older image of a device goes; a folder
#   left with no image goes too
# - the Image Builders, downloads and kept packages of OpenWrt releases older than the one built now
# - the kit of another version; Python wheels and firmware that nothing uses any more
# - unfinished downloads and unpacks (*.part), and staging folders an older build.sh left (with keys)
# - a layer that a newer one of the same kind replaced, once that newer one has enough signatures
# Prints what it removes, and the room given back. $1 = show: lists only, removes nothing
clean_outdated() {
	local KEEPW='' KEEPF='' D P
	if [ -f "$HERE/tree/role.conf" ]; then
		# shellcheck source=/dev/null
		KEEPW=$( WHEELS=''; . "$HERE/tree/role.conf"; printf '%s\n' "$WHEELS" | awk 'NF == 2 { n = split($2, a, "/"); print a[n] }' )
	fi
	for D in "$HERE"/devices/*/device.conf; do
		[ -f "$D" ] || continue
		P=${D%/device.conf}; P=${P##*/}
		# shellcheck source=/dev/null
		KEEPF="$KEEPF $( FW_FILES=''; . "$D"; printf '%s\n' "$FW_FILES" | awk -v p="$P" 'NF >= 2 { printf "%s/%s ", p, $2 }' )"
	done
	SPARROWS_TAGS=$(git -C "$HERE" tag --list 2>/dev/null || true) \
	python3 -I - "${1:-}" "$OUT" "$BUILD" "$LAYERS" "$VER" "$VERSION" "$HERE" "$(signers_needed)" "$KEEPW" "$KEEPF" <<'PY'
import os, re, shutil, stat, subprocess, sys
show, out, build, layers, ver, version, here, needed, keepw, keepf = sys.argv[1:11]
show = show == "show"
tags = set(os.environ.get("SPARROWS_TAGS", "").split())
keepw, keepf = set(keepw.split()), set(keepf.split())
REL = r"(\d+\.\d+\.\d+(?:-rc\d+)?)"
done, freed = [], 0

def rel_key(r):
    m = re.match(r"^(\d+)\.(\d+)\.(\d+)(?:-rc(\d+))?$", r)
    return (int(m[1]), int(m[2]), int(m[3]), int(m[4]) if m[4] else 10 ** 6) if m else None

counted = set()

def room(p):
    # What removing p gives back: files with no other link left (a linked image stays elsewhere). With
    # show, nothing is removed: a file already counted isn't counted again with its folder
    st = os.lstat(p)
    if not stat.S_ISDIR(st.st_mode):
        return st.st_blocks * 512 if st.st_nlink == 1 and not stat.S_ISLNK(st.st_mode) else 0
    n = 0
    for d, dirs, files in os.walk(p):
        for f in files:
            q = os.path.join(d, f)
            s = os.lstat(q)
            if q not in counted and s.st_nlink == 1 and not stat.S_ISLNK(s.st_mode):
                n += s.st_blocks * 512
    return n

def remove(p, why):
    global freed
    if not os.path.lexists(p):
        return
    freed += room(p)
    counted.add(p)
    done.append((p, why))
    if show:
        return
    if os.path.isdir(p) and not os.path.islink(p):
        shutil.rmtree(p)
    else:
        os.remove(p)

def ls(d):
    try:
        return sorted(os.listdir(d))
    except OSError:
        return []

cur = rel_key(ver)
old = lambda r: cur is not None and rel_key(r) is not None and rel_key(r) < cur

# OpenWrt releases older than the one built now; unfinished unpacks; staging folders
for n in ls(build):
    p = os.path.join(build, n)
    m = re.match(r"^openwrt-imagebuilder-%s-" % REL, n)
    if n.endswith(".part"):
        remove(p, "unfinished")
    elif m and old(m[1]):
        remove(p, "OpenWrt %s, older than %s" % (m[1], ver))
    elif re.match(r"^(files|layer-files)-", n):
        remove(p, "left by an earlier build")
for n in ls(os.path.join(build, "dl")):
    p = os.path.join(build, "dl", n)
    m = re.match(r"^(?:openwrt-imagebuilder-|overview-|packages-)%s(?:[-.]|$)" % REL, n)
    if n.endswith(".part"):
        remove(p, "unfinished")
    elif m and old(m[1]):
        remove(p, "OpenWrt %s, older than %s" % (m[1], ver))
for n in ls(os.path.join(build, "kit")):
    if n != "sparrows-kit-%s.tar.gz" % version:
        remove(os.path.join(build, "kit", n), "the kit of another version")
for n in ls(os.path.join(build, "wheels")):
    if n not in keepw:
        remove(os.path.join(build, "wheels", n), "no longer in tree/role.conf")
for prof in ls(os.path.join(build, "firmware")):
    pd = os.path.join(build, "firmware", prof)
    for n in ls(pd):
        if "%s/%s" % (prof, n) not in keepf:
            remove(os.path.join(pd, n), "no longer in devices/%s/device.conf" % prof)
    if not show and os.path.isdir(pd) and not ls(pd):
        os.rmdir(pd)

def sums_of(folder, name="SHA256SUMS"):
    s = {}
    try:
        for line in open(os.path.join(folder, name)):
            f = line.split()
            if len(f) == 2:
                s[f[1].lstrip("*")] = f[0]
    except OSError:
        pass
    return s

def drop_lines(folder, name, gone, col):
    # Rewrites a list file without the lines of the files gone, keeping its date (it orders the folders)
    p = os.path.join(folder, name)
    if show or not os.path.isfile(p):
        return
    st = os.stat(p)
    lines = [l for l in open(p) if not (len(l.split()) > col and l.split()[col].lstrip("*") in gone)]
    with open(p, "w") as f:
        f.writelines(lines)
    os.utime(p, (st.st_atime, st.st_mtime))

# Images: for each device, the newest two images that differ, every release image, and the newest folder
IMG = re.compile(r"\.(bin|img\.gz)$")
latest = os.path.join(out, "latest")
newest = os.path.realpath(latest) if os.path.islink(latest) else None
entries = []
for n in ls(out):
    p = os.path.join(out, n)
    if n == "latest" or os.path.islink(p):
        continue
    if os.path.isdir(p):
        names = [f for f in ls(p) if IMG.search(f) and os.path.isfile(os.path.join(p, f))]
        sums, inputs = sums_of(p), {}
        for line in open(os.path.join(p, ".inputs")) if os.path.isfile(os.path.join(p, ".inputs")) else []:
            f = line.split()
            if len(f) == 3:
                inputs[f[2]] = f[1]
        t = os.stat(os.path.join(p, "SHA256SUMS")).st_mtime if os.path.isfile(os.path.join(p, "SHA256SUMS")) \
            else max([os.stat(os.path.join(p, f)).st_mtime for f in names] or [os.stat(p).st_mtime])
        for f in names:
            st = os.stat(os.path.join(p, f))
            cid = sums.get(f) or inputs.get(f) or "%d:%d" % (st.st_dev, st.st_ino)
            entries.append((1, t, n, p, f, cid))
    elif IMG.search(n):
        # An image from before the version folders (2026-11-21), at the top of build/images: older than
        # any folder, whatever its date says
        entries.append((0, os.stat(p).st_mtime, "", out, n, None))
bykey = {}
for e in entries:
    bykey.setdefault(re.sub(r"^openwrt-%s-" % REL, "", e[4]), []).append(e)
gone = {}
for key, es in bykey.items():
    es.sort(key=lambda e: e[:3], reverse=True)
    kept_ids = []
    for _, t, n, p, f, cid in es:   # newest first
        cid = cid or os.path.join(p, f)
        # The newest folder and the releases are kept whole; their images count among the two kept
        held = os.path.realpath(p) == newest or (p != out and n in tags)
        if held or (cid not in kept_ids and len(kept_ids) < 2):
            if cid not in kept_ids:
                kept_ids.append(cid)
            continue
        why = "replaced by a newer image of this device" if cid not in kept_ids else "the same image is in a newer folder"
        remove(os.path.join(p, f), why)
        gone.setdefault(p, set()).add(f)
for p, fs in gone.items():
    if p == out:
        continue
    drop_lines(p, "SHA256SUMS", fs, 1)
    drop_lines(p, ".inputs", fs, 2)
    left = [f for f in ls(p) if f not in fs and f not in ("SHA256SUMS", ".inputs", ".inputs.part")]
    if not left:
        remove(p, "no image left in it")

# Layers: one replaced by a newer layer of its kind, once that one is signed by enough signers
def signed(path):
    try:
        return subprocess.run([sys.executable, "-I", os.path.join(here, "signer", "sparrows-sign"), "verify",
                               path, os.path.join(here, "keys", "signers"), needed],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False
lnewest = os.path.realpath(os.path.join(layers, "latest")) if os.path.islink(os.path.join(layers, "latest")) else None
folders = sorted((n for n in ls(layers) if re.match(r"^[0-9]{14}$", n) and not os.path.islink(os.path.join(layers, n))), reverse=True)
kinds = {}
for n in folders:
    for f in ls(os.path.join(layers, n)):
        if f.endswith(".layer"):
            kinds.setdefault(f, []).append(n)
lgone = {}
for f, ns in kinds.items():
    replaced = False
    for n in ns:                      # newest first
        p = os.path.join(layers, n, f)
        if replaced and os.path.realpath(os.path.join(layers, n)) != lnewest:
            remove(p, "replaced by a newer layer, signed")
            lgone.setdefault(n, set()).add(f)
        elif not replaced and signed(p):
            replaced = True
for n, fs in lgone.items():
    d = os.path.join(layers, n)
    drop_lines(d, "SHA256SUMS", fs, 1)
    if not [f for f in ls(d) if f.endswith(".layer") and f not in fs]:
        remove(d, "no layer left in it")

if done:
    print("\nOutdated, %s:" % ("would be removed (./build.sh clean removes it)" if show else "removed"))
    for p, why in done:
        r = os.path.relpath(p, here)
        print("  %s  (%s)" % (p if r.startswith("..") else r, why))
    print("  %s %.1f MB of disk" % ("That would give back" if show else "Given back:", freed / 1e6))
elif show:
    print("Nothing outdated.")
PY
}

# ---------------------------------------------------------------- menu (terminal only)

ask() { local a; read -r -p "$1" a </dev/tty; printf '%s' "$a"; }
# The same for a long pasted line (an approver line is about 1800 characters): with readline, so the
# terminal's line limit doesn't cut it (1024 characters on macOS)
ask_long() { local a; read -e -r -p "$1" a </dev/tty; printf '%s' "$a"; }
# The same, without showing what is typed
ask_secret() { local a; read -r -s -p "$1" a </dev/tty; echo >&2; printf '%s' "$a"; }

# Power at the radio: "-" (band off) or a whole number of dBm, 0 to 30 (no leading zero: 08 is octal)
ask_tx() {
	local v
	while :; do
		v=$(ask "$1")
		[[ "$v" =~ ^(-|[0-9]|[12][0-9]|30)$ ]] && { printf '%s' "$v"; return; }
		echo "  A number of dBm (0 to 30), or - if this band is not used." >&2
	done
}

# Manual mode: the use of each interface, asked one by one. Prints uses=ports,2.4,5,services
ask_uses() {
	local P U2 U5 S
	echo "Manual mode. Uses: wire, feeder (open Wi-Fi), flyway (link carrying batman-adv)," >&2
	echo "join (client of the Sparrows Wi-Fi), off. Several on one radio with +, e.g. flyway+feeder." >&2
	echo "Services: nest (RAs, DNS, welcome page, message store, Reticulum), reticulum, or none." >&2
	P=$(ask "Ethernet ports (wire or off): ")
	U2=$(ask "2.4 GHz radio (e.g. feeder, flyway+feeder, join, off): ")
	U5=$(ask "5 GHz radio (e.g. feeder, flyway, join, off): ")
	S=$(ask "Services (nest, reticulum, or Enter for none; both need an SD-card device): ")
	printf 'uses=%s,%s,%s,%s' "${P:-wire}" "${U2:-off}" "${U5:-off}" "${S:--}"
}

# OpenWrt's list of every device of a release, all targets in one file (the firmware selector's):
# fetched once per release into build/dl. Only used to find a device: the image itself comes from the
# target's Image Builder, whose signature is checked. Prints its path, or fails without Internet
device_list() {
	local L="$BUILD/dl/overview-$VER.json"
	if [ ! -s "$L" ]; then
		mkdir -p "$BUILD/dl"
		wget -q -O "$L.part" "https://downloads.openwrt.org/releases/$VER/.overview.json" && mv "$L.part" "$L" \
			|| { rm -f "$L.part"; return 1; }
	fi
	echo "$L"
}

# The devices Sparrows already knows: each folder of devices/ (the name and target its device.conf
# gives), then each other profile of profiles.txt. As profile <tab> target <tab> name <tab> the OpenWrt
# profile its image comes from (a name or a target may be empty)
known_devices() {
	local D P T N I
	for D in "$HERE"/devices/*/device.conf; do
		[ -f "$D" ] || continue
		P=${D%/device.conf}; P=${P##*/}
		IFS='|' read -r N T I _ <<<"$(device_info "$P")"
		printf '%s\t%s\t%s\t%s\n' "$P" "$T" "$N" "$I"
	done
	profiles | awk '{ print $3 "\t" $2 "\t\t" $3 }'
}

# The devices whose name or profile matches the words: those Sparrows knows (known_devices), then
# those of OpenWrt's list (LIST, the file device_list gives; empty without it). A word matches at the
# start of a word ("4" finds 4B, not the 4 in "64bit"); the words run together match too ("zero 2 w"
# finds Zero2W). OpenWrt's "3A+/3B/Zero2W" is a list of models: each is matched on its own. Prints
#   known <tab> target <tab> profile <tab> name
#   openwrt <tab> target <tab> profile <tab> name <tab> the known device on the same OpenWrt image, or -
#   nolist    (when OpenWrt's list was not there)
find_devices() {
	known_devices | python3 -I -c '
import json, re, sys
lst, query = sys.argv[1], sys.argv[2]
words = query.lower().split()
def squash(h):
    # the letters and digits of h, and where each word of h starts among them
    out, starts, prev = [], set(), False
    for ch in h.lower():
        if ch.isalnum():
            if not prev:
                starts.add(len(out))
            out.append(ch)
            prev = True
        else:
            prev = False
    return "".join(out), starts
together = "".join(re.sub(r"[^a-z0-9]", "", w) for w in words)
def match(hays):
    for h in hays:
        low = h.lower()
        if words and all(re.search(r"(?<![a-z0-9])" + re.escape(w), low) for w in words):
            return True
        if len(together) >= 3:
            sq, starts = squash(h)
            i = sq.find(together)
            while i >= 0:
                if i in starts:
                    return True
                i = sq.find(together, i + 1)
    return False
def titles(p):
    # each title of a profile: its name, and what matches it (the name, and each model of a
    # "3A+/3B/..." list on its own)
    out = []
    for t in p.get("titles", []):
        v, m, x = (t.get(k) or "" for k in ("vendor", "model", "variant"))
        full = t.get("title") or " ".join(s for s in (v, m, x) if s)
        hays = [full]
        if "/" in m:
            hays += [" ".join(s for s in (v, part, x) if s) for part in m.split("/") if part]
        out.append((full, hays))
    return out
ow = {}
if lst:
    data = json.load(open(lst))
    profs = data.get("profiles", [])
    if isinstance(profs, dict):
        profs = [dict(v, id=k) for k, v in profs.items()]
    for p in profs:
        ow.setdefault(p.get("id", ""), []).append(p)
known, order = {}, []
for row in sys.stdin.read().splitlines():
    f = (row.split("\t") + ["", "", "", ""])[:4]
    k = known.get(f[0])
    if k is None:
        known[f[0]] = {"profile": f[0], "target": f[1], "name": f[2], "ib": f[3] or f[0]}
        order.append(f[0])
    else:
        k["target"] = k["target"] or f[1]
        k["name"] = k["name"] or f[2]
out_known, out_ow = [], []
for pid in order:
    k = known[pid]
    hays = [pid, k["name"]]
    if k["ib"] == pid:                      # an OpenWrt profile used as it is: its OpenWrt names too
        for p in ow.get(pid, []):
            tl = titles(p)
            for full, h in tl:
                hays += h
            k["name"] = k["name"] or " / ".join(full for full, h in tl)
            k["target"] = k["target"] or p.get("target", "")
    if match([x for x in hays if x]):
        out_known.append((k["target"] or "?", pid, k["name"] or pid))
for pid, plist in ow.items():
    if pid in known:
        continue
    see = " / ".join(sorted(known[q]["name"] or q for q in order if known[q]["ib"] == pid and q != pid)) or "-"
    for p in plist:
        for full, h in titles(p) or [(pid, [])]:
            if match([pid] + h):
                out_ow.append((p.get("target", "?"), pid, full, see))
for t, i, n in sorted(set(out_known), key=lambda x: x[2].lower()):
    print("known", t, i, n, sep="\t")
for t, i, n, see in sorted(set(out_ow), key=lambda x: x[2].lower()):
    print("openwrt", t, i, n, see, sep="\t")
if not lst:
    print("nolist")
' "$1" "$2"
}

# Find a device in OpenWrt's list (or, without it, in the Image Builder of a target), then add it to
# profiles.txt
add_device() {
	local TARGET WORD FOUND N PROFILE R RS TX2 TX5 UIOK LINE WHY NEW='' SPEC='' MAP i LIST T P D K SEE CL LU LX
	echo
	WORD=$(ask "Part of the model name, e.g. cpe510, eap225, pi zero 2 w (several words: all must match): ")
	[ -n "$WORD" ] || { echo "Nothing added."; return; }
	LIST=$(device_list) || LIST=''
	mapfile -t FOUND < <(find_devices "$LIST" "$WORD" | grep -v '^nolist$' || true)
	if [ "${#FOUND[@]}" -gt 0 ] || [ -n "$LIST" ]; then
		[ "${#FOUND[@]}" -gt 0 ] || { echo "No device matching '$WORD' in OpenWrt $VER."; return; }
		if [ "${#FOUND[@]}" -gt 40 ]; then
			echo "${#FOUND[@]} devices match '$WORD': add a word (a model, a version) to narrow it down."; return
		fi
		[ -n "$LIST" ] || echo "OpenWrt's list could not be fetched (no Internet?): only the devices Sparrows knows."
		for i in "${!FOUND[@]}"; do
			IFS=$'\t' read -r K T P D SEE <<<"${FOUND[$i]}"
			[ "$K" = known ] && K='Sparrows' || K=''
			printf '  %2d) %-42s %-16s %-22s %s\n' $((i + 1)) "$D" "$T" "$P" "$K"
			[ "${SEE:--}" = - ] || printf '      for the %s: the line with that name\n' "$SEE"
		done
		N=$(ask "Which one? ")
		[[ "$N" =~ ^[0-9]+$ && "$N" -ge 1 && "$N" -le "${#FOUND[@]}" ]] || { echo "Nothing added."; return; }
		IFS=$'\t' read -r _ TARGET PROFILE D _ <<<"${FOUND[$((N - 1))]}"
		get_ib "$TARGET" || return 0
		ib_has_profile "$TARGET" "$(ib_profile "$PROFILE")" || \
			{ echo "$PROFILE is not in the $TARGET Image Builder ($VER). Nothing added."; return; }
	else
		# No list (no Internet, or a release without one): the old way, by target
		echo "OpenWrt's device list could not be fetched. The target is on the device's page of the OpenWrt"
		echo "Table of Hardware, e.g. ath79/generic, bcm27xx/bcm2711."
		TARGET=$(ask "Target: ")
		[[ "$TARGET" =~ ^[a-z0-9_-]+/[a-z0-9_-]+$ ]] || { echo "Not a target (form: name/subtarget)."; return; }
		get_ib "$TARGET" || return 0
		mapfile -t FOUND < <(cd "$BUILD/$(ib_name "$TARGET")" && make info 2>/dev/null \
			| sed -n 's/^\([A-Za-z0-9_.,-]*\):$/\1/p' | grep -i -F -- "${WORD%% *}" || true)
		[ "${#FOUND[@]}" -gt 0 ] || { echo "No model matching '$WORD' in $TARGET ($VER)."; return; }
		for i in "${!FOUND[@]}"; do printf '  %2d) %s\n' $((i + 1)) "${FOUND[$i]}"; done
		N=$(ask "Which one? ")
		[[ "$N" =~ ^[0-9]+$ && "$N" -ge 1 && "$N" -le "${#FOUND[@]}" ]] || { echo "Nothing added."; return; }
		PROFILE=${FOUND[$((N - 1))]}
	fi

	echo "Roles: $ROLES. Join roles with + to have both on one unit (e.g. tree+feeder)."
	RS=$(ask "Role(s) for this device (several with spaces), or m for manual mode: ")
	[ -n "$RS" ] || { echo "Nothing added."; return; }
	if [ "$RS" = m ]; then
		echo "Every unit of this kind carries the name, and a tree or a nest announces it: never a person's, a house's or a street's."
		RS=$(ask "A name for this kind of unit (letters, digits, -), e.g. garden: ")
		[[ "$RS" =~ ^[a-z][a-z0-9-]*$ ]] || { echo "Not a name. Nothing added."; return; }
		SPEC=$(ask_uses)
	fi

	echo "Power to set at the radio = the legal EIRP of your country - antenna gain. In the EU, for example:"
	echo "2.4 GHz 20 dBm EIRP; 5 GHz outdoor (ch 100-140) 30 dBm with TPC, 27 dBm without. - = band not used."
	TX2=$(ask_tx "2.4 GHz power in dBm, or -: ")
	TX5=$(ask_tx "5 GHz power in dBm, or -: ")
	case "$(ask "At least 16 MB of flash and 128 MB of RAM (web interface allowed)? [y/N] ")" in
		[yY]*) UIOK=ui ;; *) UIOK=- ;;
	esac
	# A LoRa board (RNode firmware) in its USB port, on a unit that runs Reticulum (a tree or a nest)
	IFS='|' read -r _ _ CL <<<"$(can "$PROFILE")"
	if [ -n "$CL" ]; then
		echo "This device has a USB port for a LoRa board (RNode firmware), on a unit that runs Reticulum."
		LU=$(ask "LoRa board: village (pocket radios), flyway (link to other villages), or Enter for none: ")
		if [ -n "$LU" ]; then
			echo "Power at the board = the legal ERP + 2.15 - antenna gain + cable loss, 22 at most. In the EU: 27 dBm ERP."
			LX=$(ask "Power at the board in dBm (Enter = 17, fine with an antenna up to 12 dBi in the EU): ")
			SPEC="${SPEC:+$SPEC }lora=$LU${LX:+,$LX}"
		fi
	fi

	for R in $RS; do
		WHY=$(bad_line "$R" "$TARGET" "$PROFILE" "$TX2" "$TX5" "$UIOK" "$SPEC")
		if [ -n "$WHY" ]; then
			echo "  $R not added: $WHY."
			continue
		fi
		if in_profiles "$R" "$PROFILE"; then
			echo "  $R $PROFILE is already in profiles.txt: left as it is."
			continue
		fi
		MAP=$(uses_of "$R" "$PROFILE" "$TX2" "$TX5" "$SPEC")
		echo "  $R on $PROFILE:"
		uses_long "$MAP"
		NEW="$NEW$(profile_line "$R" "$TARGET" "$PROFILE" "$TX2" "$TX5" "$UIOK" "$SPEC")"$'\n'
	done
	[ -n "$NEW" ] || return 0
	printf '\nTo add to profiles.txt:\n%s' "$NEW"
	case "$(ask "Add? [Y/n] ")" in [nN]*) echo "Nothing added."; return ;; esac
	append_lines "$NEW" "from the build menu"
	echo "Added. It is now in the list."
}

# Is this role (or manual name) on this profile already a line of profiles.txt?
in_profiles() { profiles | awk -v r="$1" -v p="$2" '$1 == r && $3 == p { f = 1 } END { exit !f }'; }

# The OpenWrt profile a device's image comes from: its own, or IB_PROFILE in devices/<it>/device.conf
ib_profile() { local I; IFS='|' read -r _ _ I _ <<<"$(device_info "$1")"; echo "$I"; }

# Does the target's Image Builder (fetched and checked once, kept) know this profile?
ib_has_profile() { ( cd "$BUILD/$(ib_name "$1")" && make info 2>/dev/null | grep -q -F -x -- "$2:" ); }

# One line of profiles.txt, in columns
profile_line() {
	local LINE
	LINE=$(printf '%-9s %-15s %-26s %-4s %-4s %-3s %s' "$1" "$2" "$3" "$4" "$5" "$6" "${*:7}")
	echo "${LINE%"${LINE##*[![:space:]]}"}"
}

# Lines added at the end of profiles.txt, under a comment that says when, how, and "not yet tested"
append_lines() {
	[ -z "$(tail -c 1 "$HERE/profiles.txt")" ] || echo >> "$HERE/profiles.txt"   # last line not cut short
	{ printf '# added %s %s: not yet tested\n' "$(date +%F)" "$2"; printf '%s' "$1"; } >> "$HERE/profiles.txt"
}

# One device line, checked and added without questions (./build.sh add, and the builder page). The
# target's Image Builder is fetched first, to check that OpenWrt has this profile in this release
add_line() {
	local R=${1:-} TARGET=${2:-} PROFILE=${3:-} TX2=${4:-} TX5=${5:-} UIOK=${6:-} SPEC="${*:7}" WHY MAP
	[ "$#" -ge 6 ] || die "Usage: ./build.sh add <role> <target> <profile> <tx2> <tx5> <ui|-> [uses=...] [lora=village|flyway[,dBm]]
  e.g. ./build.sh add feeder ath79/generic tplink_eap225-outdoor-v3 17 23 ui   (./build.sh find gives target and profile)"
	WHY=$(bad_line "$R" "$TARGET" "$PROFILE" "$TX2" "$TX5" "$UIOK" "$SPEC")
	[ -z "$WHY" ] || die "Not added: $WHY."
	if in_profiles "$R" "$PROFILE"; then echo "$R $PROFILE is already in profiles.txt: left as it is."; return 0; fi
	get_ib "$TARGET" || die "Not added: no OpenWrt $VER Image Builder for $TARGET."
	ib_has_profile "$TARGET" "$(ib_profile "$PROFILE")" || die "Not added: the $TARGET Image Builder ($VER) has no profile $(ib_profile "$PROFILE")."
	MAP=$(uses_of "$R" "$PROFILE" "$TX2" "$TX5" "$SPEC")
	echo "$R on $PROFILE:"
	uses_long "$MAP"
	append_lines "$(profile_line "$R" "$TARGET" "$PROFILE" "$TX2" "$TX5" "$UIOK" "$SPEC")"$'\n' "${ADDED_FROM:-with ./build.sh add}"
	echo "Added to profiles.txt, marked \"not yet tested\"."
}

# The lines whose role is R, alone or joined with +, or the manual line named R
lines_of_role() { awk -v r="$1" '{ n = split($1, p, "+"); for (i = 1; i <= n; i++) if (p[i] == r) { print; next } }'; }

# Sets CHOSEN to the picked device lines (and VER, if the release was changed)
menu() {
	local LINES CH T i R P X2 X5 U S PICK WORDS MAP
	while :; do
		mapfile -t LINES < <(profiles)
		echo
		echo "Sparrows images, OpenWrt $VER, web interface $( [ "$UI" = 1 ] && echo ON || echo off ). Devices in profiles.txt:"
		for i in "${!LINES[@]}"; do
			read -r R _ P X2 X5 U S <<<"${LINES[$i]}"
			[ "${U:--}" = ui ] && U=' +web' || U=''   # S: what follows ui, uses= and lora= together
			if MAP=$(uses_of "$R" "$P" "$X2" "$X5" "${S:-}"); then MAP=$(uses_short "$MAP"); else MAP="CAN'T BUILD: $MAP"; fi
			printf '  %2d) %-11s %-26s %s%s\n' $((i + 1)) "$R" "$P" "$MAP" "$U"
		done
		echo "   n) add a device that is not in the list (m there: manual mode, the use of each interface)"
		echo "   v) another OpenWrt release"
		echo "   w) web interface on/off (only where it fits)"
		echo "   s) write an SD-card image (Raspberry Pi, Radxa...) to a card (no build)"
		echo "   q) quit"
		CH=$(ask "Build: numbers and/or roles, with spaces (e.g. 1 3, or hedge). Enter = all: ")
		case "$CH" in
			''|all) CHOSEN=$(printf '%s\n' "${LINES[@]}"); return ;;
			q) exit 0 ;;
			w) if [ "$UI" = 1 ]; then UI=0; else UI=1; fi; continue ;;
			s) write_sd; continue ;;
			n) add_device; continue ;;
			v) T=$(ask "Release (now $VER), e.g. 25.12.6: ")
			   if [[ "$T" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?$ ]]; then VER=$T; else echo "Not a release number."; fi
			   continue ;;
		esac
		read -r -a WORDS <<<"$CH"
		if PICK=$(pick_lines "${WORDS[@]}") && [ -n "$PICK" ]; then CHOSEN=$PICK; return; fi
	done
}

# The lines of profiles.txt picked by number (as the menu and  ./build.sh uses  number them) or by role,
# each once even if picked twice. Fails, saying which, on a word that is neither
pick_lines() {
	local LINES T S PICK=() BAD=''
	mapfile -t LINES < <(profiles)
	for T in "$@"; do
		if [[ "$T" =~ ^[0-9]+$ ]] && [ "$((10#$T))" -ge 1 ] && [ "$((10#$T))" -le "${#LINES[@]}" ]; then
			PICK+=("${LINES[$((10#$T - 1))]}")
		elif S=$(printf '%s\n' "${LINES[@]}" | lines_of_role "$T") && [ -n "$S" ]; then
			mapfile -t -O "${#PICK[@]}" PICK <<<"$S"
		else
			BAD="$BAD '$T'"
		fi
	done
	[ -z "$BAD" ] || { echo "Not in the list:$BAD (numbers 1 to ${#LINES[@]}, or a role: $ROLES)" >&2; return 1; }
	[ "${#PICK[@]}" -eq 0 ] || printf '%s\n' "${PICK[@]}" | awk '!seen[$0]++'
}

# The number of a line of profiles.txt, as the menu shows it
line_number() { profiles | awk -v l="$1" '$0 == l { print NR; exit }'; }

# ---------------------------------------------------------------- SD card (Raspberry Pi)

# Disks that can be a card reader: removable, USB or MMC. Never a disk that holds /, /boot, /home,
# /usr, /var or swap. Prints: device <tab> size <tab> model
sd_disks() {
	lsblk -Jpo NAME,TYPE,RM,TRAN,SIZE,MODEL,MOUNTPOINT | python3 -c '
import json, sys
SYSTEM = {"/", "/boot", "/boot/efi", "/boot/firmware", "/home", "/usr", "/var", "[SWAP]"}
def mounts(d):
    m = {d.get("mountpoint")}
    for c in d.get("children") or []:
        m |= mounts(c)
    return m
for d in json.load(sys.stdin)["blockdevices"]:
    if d.get("type") != "disk" or mounts(d) & SYSTEM:
        continue
    if d.get("rm") in (True, 1, "1") or d.get("tran") == "usb" or "mmcblk" in d["name"]:
        print(d["name"], d.get("size") or "?", (d.get("model") or "").strip() or "-", sep="\t")
'
}

# The SD-card images there are to write: the factory .img.gz of the newest version, or any other
sd_images() {
	local IMGS i
	shopt -s nullglob
	IMGS=("$OUT"/latest/*factory*.img.gz)
	# Some SD-card boards have one image only, named sysupgrade (rockchip, e.g. Radxa): it is also the
	# card image. List it when there is no factory image beside it (seen 2026-11-28: it was missing)
	for i in "$OUT"/latest/*sysupgrade*.img.gz; do
		[ -e "${i/sysupgrade/factory}" ] || IMGS+=("$i")
	done
	[ "${#IMGS[@]}" -gt 0 ] || IMGS=("$OUT"/*/*factory*.img.gz "$OUT"/*.img.gz)
	shopt -u nullglob
	[ "${#IMGS[@]}" -eq 0 ] || printf '%s\n' "${IMGS[@]}"
}

# Unpacked on the fly, never to a file (a nest image is 1 GB). OpenWrt puts its metadata after the
# gzip data: gzip warns "trailing garbage" and exits 2, which is fine
unpack_img() { gzip -dc "$1" 2>/dev/null || [ $? -eq 2 ]; }

# A locked /home on a card? Read from the partitions themselves (sudo: lsblk's labels come from udev,
# which doesn't always know them). Prints its place in 512-byte sectors, "start size", or nothing.
# sudo is checked first: a refused sudo must never pass for "no /home here"
sd_home() {
	local P L
	"${SUDO[@]}" true || die "sudo did not run, so the card could not be read. Nothing written."
	while read -r P L; do
		[ "$L" = part ] || continue
		[ "$("${SUDO[@]}" blkid -p -s LABEL -o value "$P" 2>/dev/null)" = sparrows-home ] || continue
		echo "$(cat "/sys/class/block/${P#/dev/}/start") $(cat "/sys/class/block/${P#/dev/}/size")"
	done < <(lsblk -lnpo NAME,TYPE "$1")
}

# Write an SD-card image (.img.gz) to a card, in the terminal. Asks for the image, the reader, then the
# disk name. A card with a locked /home (label sparrows-home in its LUKS header, readable without the
# key) can have its system rewritten alone: /home and its partition entry stay as they were.
write_sd() {
	local IMGS DISKS N IMG DEV SIZE MODEL HOME_AT HSTART='' HSIZE='' KEEP=0 i
	[ -t 0 ] || die "Writing an SD card needs a terminal: it asks before erasing anything."
	if [ -n "${1:-}" ]; then
		IMGS=("$1")
	else
		mapfile -t IMGS < <(sd_images)
	fi
	[ "${#IMGS[@]}" -gt 0 ] || { echo "No .img.gz in $OUT/latest: build an SD-card image (Raspberry Pi, Radxa...) first."; return 0; }
	IMG=${IMGS[0]}
	if [ "${#IMGS[@]}" -gt 1 ]; then
		for i in "${!IMGS[@]}"; do printf '  %2d) %s\n' $((i + 1)) "${IMGS[$i]#"$OUT"/}"; done
		N=$(ask "Which image? ")
		[[ "$N" =~ ^[0-9]+$ && "$N" -ge 1 && "$N" -le "${#IMGS[@]}" ]] || { echo "Cancelled, nothing written."; return 0; }
		IMG=${IMGS[$((N - 1))]}
	fi
	[ -s "$IMG" ] || die "No such image: $IMG"

	ask "Put the SD card in its reader, then press Enter. " >/dev/null
	mapfile -t DISKS < <(sd_disks)
	[ "${#DISKS[@]}" -gt 0 ] || { echo "No card reader found (removable, USB or MMC). Check with: lsblk"; return 0; }
	echo "Card readers and USB disks:"
	for i in "${!DISKS[@]}"; do
		IFS=$'\t' read -r DEV SIZE MODEL <<<"${DISKS[$i]}"
		printf '  %2d) %-14s %8s  %s\n' $((i + 1)) "$DEV" "$SIZE" "$MODEL"
	done
	N=$(ask "Which one holds the card? (Enter = cancel): ")
	[[ "$N" =~ ^[0-9]+$ && "$N" -ge 1 && "$N" -le "${#DISKS[@]}" ]] || { echo "Cancelled, nothing written."; return 0; }
	IFS=$'\t' read -r DEV SIZE MODEL <<<"${DISKS[$((N - 1))]}"

	echo "Looking at the card (sudo asks for your password)..."
	HOME_AT=$(sd_home "$DEV") || exit 1      # sudo refused: stop here, never guess "no /home"
	read -r HSTART HSIZE <<<"$HOME_AT" || true
	echo
	if [ -n "$HSTART" ]; then
		echo "This card holds a locked /home (sparrows-home, from $((HSTART / 2048)) MiB): the unit's"
		echo "identities and the messages it keeps for people."
		echo "   k) keep it: rewrite the system only (the usual choice)"
		echo "   e) erase the whole card: /home and everything on it is lost for good"
		case "$(ask "k or e? (Enter = cancel): ")" in
			k) KEEP=1 ;;
			e) ;;
			*) echo "Cancelled, nothing written."; return 0 ;;
		esac
	fi
	if [ "$KEEP" = 1 ]; then
		echo "The system on $DEV ($SIZE, $MODEL) will be rewritten, /home kept:"
	else
		echo "EVERYTHING on $DEV ($SIZE, $MODEL) will be erased:"
	fi
	lsblk -po NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT "$DEV"
	echo "and replaced by: $(basename "$IMG")"
	[ "$(ask "To go on, type the disk name (${DEV#/dev/}): ")" = "${DEV#/dev/}" ] || { echo "Cancelled, nothing written."; return 0; }
	sd_write_core "$IMG" "$DEV" "$KEEP" "$HSTART" "$HSIZE"
}

# The writing itself, once the card is chosen and its name typed (the terminal above, or the page).
# KEEP=1: the system only, /home kept at HSTART (sectors, HSIZE long); KEEP=0: the whole card
sd_write_core() {
	local IMG=$1 DEV=$2 KEEP=$3 HSTART=${4:-} HSIZE=${5:-} BYTES P
	BYTES=$(unpack_img "$IMG" | wc -c) || die "Cannot unpack $IMG"
	[ "$BYTES" -gt 0 ] || die "Empty image: $IMG"
	if [ "$KEEP" = 1 ] && [ "$BYTES" -gt $((HSTART * 512)) ]; then
		die "This image ($((BYTES / 1048576)) MiB) would run into /home (from $((HSTART / 2048)) MiB). Nothing written."
	fi

	for P in $(lsblk -lnpo NAME "$DEV"); do
		if findmnt -rn -S "$P" >/dev/null; then "${SUDO[@]}" umount "$P"; fi
	done
	if [ "$KEEP" = 0 ]; then
		echo "Erasing the old partition table (sudo asks for your password)..."
		"${SUDO[@]}" wipefs -a -q "$DEV"
	fi
	echo "Writing $((BYTES / 1048576)) MiB (sudo asks for your password)..."
	unpack_img "$IMG" | "${SUDO[@]}" dd of="$DEV" bs=4M iflag=fullblock conv=fsync status=progress
	sync
	echo "Reading the card back..."
	"${SUDO[@]}" blockdev --flushbufs "$DEV"
	unpack_img "$IMG" | "${SUDO[@]}" cmp -n "$BYTES" - "$DEV" || die "The card does NOT match the image: write it again, or use another card."
	echo "OK: the card matches the image."
	if [ "$KEEP" = 1 ]; then
		# The image brought its own partition table, without /home: its entry goes back, same place
		printf 'start=%s, size=%s, type=83\n' "$HSTART" "$HSIZE" | \
			"${SUDO[@]}" sfdisk --append --no-reread --no-tell-kernel --wipe-partitions never -q "$DEV" || \
			die "/home's partition entry could not be put back. Its data is still there: the unit puts it back at first boot, or by hand: start=$HSTART size=$HSIZE (sectors)"
		"${SUDO[@]}" blockdev --rereadpt "$DEV" 2>/dev/null || true
		[ "$("${SUDO[@]}" blkid -p -O $((HSTART * 512)) -s LABEL -o value "$DEV" 2>/dev/null)" = sparrows-home ] || \
			die "/home is not where it was: check with  sudo blkid -p -O $((HSTART * 512)) $DEV"
		echo "OK: /home is kept, in its place."
	fi
	echo "You can take the card out."
}

# ---------------------------------------------------------------- locked /home (Pi units)

# A unit for ssh: root@<address> (fe80::...%eth0, or its village address), or as given with a user
ssh_to() { case "$1" in *@*) echo "$1" ;; *) echo "root@$1" ;; esac; }

# The unit's name, read over SSH with the admin key: the name its passphrase is kept under
unit_name() {
	local NAME
	# BatchMode can't answer ssh's "are you sure?" for a host it hasn't seen under this name
	# (seen 2026-11-22: root@tree-7cd0 failed while root@fe80::...%wlan0 was known)
	NAME=$(ssh -o BatchMode=yes "$1" 'uci -q get system.@system[0].hostname') || die "Can't log in to $1 with your key.
  Use the address you already log in with (e.g. fe80::...%wlan0), or log in once by hand
  (ssh $1) and answer yes to its host key, then run this again."
	[[ "$NAME" =~ ^[a-z][a-z0-9-]*$ ]] || die "Unexpected unit name '$NAME'."
	echo "$NAME"
}

# Set up a unit's /home: one passphrase per unit, made here (or chosen, 20 characters at least), shown
# once, kept in secrets/home/<unit>.key. It reaches the unit over SSH, on stdin: never on its card.
home_setup() {
	local T NAME F K K2
	[ -n "${1:-}" ] || die "Usage: ./build.sh home <unit address>   (e.g. fe80::...%eth0, or its village address)"
	[ -t 0 ] || die "Setting up /home needs a terminal: it shows the passphrase once."
	T=$(ssh_to "$1")
	NAME=$(unit_name "$T")
	ssh -o BatchMode=yes "$T" 'command -v sparrows-home >/dev/null' || \
		die "$NAME has no locked /home in its image (Pi nests and trees, built from 2026-11-22)."
	F="$HERE/secrets/home/$NAME.key"
	if [ -s "$F" ]; then
		echo "$NAME: its passphrase is already in secrets/home/$NAME.key, used again."
	else
		echo "$NAME gets its own passphrase for /home. It is never written on the unit's card."
		K=$(ask_secret "Type a passphrase (20 characters or more), or press Enter to make a random one: ")
		if [ -z "$K" ]; then
			K=$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40)
		else
			[ "${#K}" -ge 20 ] || die "Too short: 20 characters or more. Nothing done."
			K2=$(ask_secret "Again: ")
			[ "$K" = "$K2" ] || die "Not the same. Nothing done."
		fi
		( umask 077; mkdir -p "$HERE/secrets/home"; printf '%s\n' "$K" > "$F" )
		echo
		echo "Passphrase of $NAME's /home, shown this once:"
		echo
		echo "    $K"
		echo
		echo "A copy is in secrets/home/$NAME.key. Save it away from this laptop too (on paper, or in a"
		echo "password manager): without it, and with no approver, /home and what it holds are lost."
		if [ "$(ask "Type  saved  once it is saved: ")" != saved ]; then
			rm -f "$F"; die "Nothing done, and the passphrase is forgotten."
		fi
		K='' K2=''
	fi
	ssh "$T" sparrows-home setup < "$F"
	door_address "$T" "$NAME"
}

# What the approvers need from a unit: its door's address, for  sparrows-approve add <it>
door_address() {
	local D
	D=$(ssh -o BatchMode=yes "$1" 'sparrows-door id' 2>/dev/null) || { echo "$2 has no door (an image from before 2026-11-22)."; return 0; }
	echo
	echo "$2's door: $D"
	echo "Each approver, once:  sparrows-approve add $D $2"
}

# Seal the unit's unlock key for the approvers of its image, with its kept passphrase
home_approvers() {
	local T NAME F
	[ -n "${1:-}" ] || die "Usage: ./build.sh approvers <unit address>"
	T=$(ssh_to "$1")
	NAME=$(unit_name "$T")
	F="$HERE/secrets/home/$NAME.key"
	[ -s "$F" ] || die "No secrets/home/$NAME.key here: on the unit, sparrows-home approvers asks for the passphrase."
	ssh "$T" sparrows-home approvers < "$F"
	door_address "$T" "$NAME"
}

# Open a unit's /home with its kept passphrase (after a reboot it stays locked until someone does)
home_unlock() {
	local T NAME F
	[ -n "${1:-}" ] || die "Usage: ./build.sh unlock <unit address>"
	T=$(ssh_to "$1")
	NAME=$(unit_name "$T")
	F="$HERE/secrets/home/$NAME.key"
	[ -s "$F" ] || die "No secrets/home/$NAME.key here. On the unit, sparrows-unlock asks for the passphrase."
	ssh "$T" sparrows-home open < "$F"
}

# ---------------------------------------------------------------- light updates (layers)
# A layer is the Sparrows files of one kind of unit (one line of profiles.txt), with no OpenWrt package
# and no secret in it, signed. A unit checks it with sparrows-layer (common/files/usr/sbin), which also
# says what a layer may carry. The keys: signer/sparrows-sign (Sparrows Tao, "Light updates")

LAYERS="$HERE/build/layers"
sign_tool() { python3 -I "$HERE/signer/sparrows-sign" "$@"; }
need_sign_tool() {
	command -v python3 >/dev/null || die "Light updates need python3"
	( cd / && python3 -I -c 'import cryptography' ) 2>/dev/null || \
		die "Light updates need Python's cryptography package (Debian/Ubuntu: sudo apt install python3-cryptography)"
}

# This laptop's signer key: secrets/signer.key, its public half in keys/signers/<fingerprint>, which
# every image built from then on carries. A second signer runs this on their own laptop and gives the
# admin the public file
layer_key() {
	local FP
	need_sign_tool
	if [ -f "$HERE/secrets/signer.key" ]; then
		FP=$(sign_tool fp "$HERE/secrets/signer.key") || die "secrets/signer.key: not readable"
		echo "This laptop already has a signer key: $FP (secrets/signer.key)."
		[ -f "$HERE/keys/signers/$FP" ] || sign_tool pub "$HERE/secrets/signer.key" "$HERE/keys/signers" >/dev/null
	else
		( umask 077; mkdir -p "$HERE/secrets" )
		FP=$(sign_tool key "$HERE/secrets/signer.key" "$HERE/keys/signers") || die "No key made."
		echo "Signer key made: $FP"
		echo "  secrets/signer.key: the secret half. Back it up offline with secrets/: whoever holds it can sign"
		echo "  layers for every unit that trusts it."
	fi
	[ -f "$HERE/keys/signers/needed" ] || echo 1 > "$HERE/keys/signers/needed"
	echo "  keys/signers/$FP: the public half. $(signer_keys | wc -l) signer key(s), $(signers_needed) needed to sign a layer."
	echo "  Another signer: their own  ./build.sh layer key, then their keys/signers/<fingerprint> file into"
	echo "  yours, and keys/signers/needed set to how many must sign (2 with two signers or more)."
	echo "  Units trust these keys once they run an image built after this: build them once and update them."
}

# The layers of the lines given (numbers or roles, all lines when none), signed with this laptop's key,
# into the folder OUTD
layers_into() {
	local OUTD=$1 CHOSEN=$2 LINE ROLE TARGET PROFILE TX2 TX5 UIOK SPEC REST WHY BAD=''
	while read -r ROLE TARGET PROFILE TX2 TX5 UIOK SPEC REST; do
		WHY=$(bad_line "$ROLE" "$TARGET" "$PROFILE" "$TX2" "$TX5" "${UIOK:--}" "${SPEC:-}" "${REST:-}")
		[ -z "$WHY" ] || BAD="$BAD  $ROLE $TARGET $PROFILE: $WHY"$'\n'
	done <<<"$CHOSEN"
	[ -z "$BAD" ] || die "profiles.txt, line(s) to fix first:"$'\n'"${BAD%$'\n'}"
	mkdir -p "$OUTD" "$BUILD"
	while IFS= read -r LINE; do
		read -r ROLE TARGET PROFILE TX2 TX5 UIOK SPEC <<<"$LINE"
		layer_one "$OUTD" "$ROLE" "$TARGET" "$PROFILE" "$TX2" "$TX5" "${UIOK:--}" "${SPEC:-}" </dev/null
	done <<<"$CHOSEN"
}

# One layer: the line's Sparrows files, those a layer may carry (sparrows-layer allowed), signed
layer_one() (
	OUTD=$1; shift
	LAYER_ONLY=1
	line_setup "$@"
	F="$BUILD/layer-files-$NAMEROLE-$PROFILE"
	trap 'rm -rf "$F" "$F.list"' EXIT              # only the signed layer stays
	sparrows_files "$F"
	( cd "$F" && find . -type f | sed 's|^\./||' | LC_ALL=C sort ) | sh "$HERE/common/files/usr/sbin/sparrows-layer" allowed > "$F.list"
	sign_tool bundle "$F" "$F.list" "$STAMP" "$KIND" "$BASE_ID" "$VERSION" "$OUTD/$KIND.layer" "$HERE/secrets/signer.key" \
		|| die "$ROLE $PROFILE: no layer made"
)

# ./build.sh layer [numbers and roles]: the layers of this build, in build/layers/<number>/
layer_build() {
	local CHOSEN FP OUTD
	need_sign_tool
	[ -f "$HERE/secrets/signer.key" ] || die "No signer key on this laptop: ./build.sh layer key"
	FP=$(sign_tool fp "$HERE/secrets/signer.key") || die "secrets/signer.key: not readable"
	[ -f "$HERE/keys/signers/$FP" ] || die "This laptop's signer key ($FP) is not in keys/signers/: ./build.sh layer key"
	if [ "$#" -gt 0 ]; then CHOSEN=$(pick_lines "$@") || die "$USAGE"; else CHOSEN=$(profiles); fi
	[ -n "$CHOSEN" ] || die "Nothing to build."
	[[ "$COUNTRY" =~ ^[A-Z]{2}$ ]] || die "The country the units stand in is needed: COUNTRY=XX ./build.sh layer, or a line COUNTRY='XX' in local.conf"
	case "$VERSION" in
		*-dirty) echo "Files are changed and not committed: a second signer can't rebuild this layer. Commit first." ;;
		unversioned) die "Not a git checkout: a layer needs a version a second signer can rebuild." ;;
	esac
	OUTD="$LAYERS/$STAMP"
	echo "Layers of build $STAMP, version $VERSION, country $COUNTRY:"
	layers_into "$OUTD" "$CHOSEN"
	( cd "$OUTD" && sha256sum -- *.layer > SHA256SUMS )
	if [ -d "$LAYERS/latest" ] && [ ! -L "$LAYERS/latest" ]; then rm -rf "$LAYERS/latest"; fi
	if [ "${SPARROWS_LATEST:-link}" = copy ] || ! ln -sfn "$STAMP" "$LAYERS/latest" 2>/dev/null; then
		rm -rf "$LAYERS/latest"
		cp -Rl "$OUTD" "$LAYERS/latest" 2>/dev/null || { rm -rf "$LAYERS/latest"; cp -R "$OUTD" "$LAYERS/latest"; }
	fi
	echo
	echo "In build/layers/$STAMP (also build/layers/latest), signed by $FP."
	if [ "$(signers_needed)" -gt 1 ]; then
		echo "Units need $(signers_needed) signers: give this folder to the others, for  ./build.sh layer cosign <folder>"
	fi
	echo "Then:  ./build.sh layer send <unit>   (one unit, over SSH: it installs, reboots and checks itself)"
	echo "  or:  ./build.sh layer drop <nest or tree>   (kept there and passed on to the others)"
	if [ "${CLEAN:-1}" != 0 ]; then clean_outdated || echo "Removing outdated data stopped halfway: the layers are made."; fi
}

# A unit's kind and layer, asked over SSH with the admin key: "kind base number"
unit_layer() {
	ssh -o BatchMode=yes "$1" 'sparrows-layer info' 2>/dev/null
}

# ./build.sh layer send <unit> [file]: the layer of the unit's kind, installed over SSH. The unit checks
# it, keeps what it replaces, reboots, and puts it back if it is not as well as before within 10 minutes
layer_send() {
	local T INFO K N F
	[ -n "${1:-}" ] || die "Usage: ./build.sh layer send <unit address> [layer file]"
	need_sign_tool
	T=$(ssh_to "$1")
	INFO=$(unit_layer "$T") || die "$1: no answer with your key, or no sparrows-layer there (an image older than light updates: update it with a full image once)"
	read -r K _ N <<<"$INFO"
	F=${2:-"$LAYERS/latest/$K.layer"}
	[ -f "$F" ] || die "$1 is $K: no $F. Build it:  ./build.sh layer  (with this unit's line in profiles.txt)"
	sign_tool verify "$F" "$HERE/keys/signers" "$(signers_needed)" || die "$F: not signed by enough signers (./build.sh layer cosign)"
	echo "$1 is $K and runs layer $N. Sending it..."
	ssh -o BatchMode=yes "$T" 'sparrows-layer install -' < "$F"
}

# ./build.sh layer drop <nest or tree> [folder]: the layers of a folder (the newest by default), kept by
# a unit that passes them on: over Reticulum to the other nests and trees, over HTTP to the stations
layer_drop() {
	local T D=${2:-$LAYERS/latest} F N=0
	[ -n "${1:-}" ] || die "Usage: ./build.sh layer drop <nest or tree address> [folder of layers]"
	T=$(ssh_to "$1")
	compgen -G "$D/*.layer" >/dev/null || die "No layer in $D: ./build.sh layer"
	for F in "$D"/*.layer; do
		if ssh -o BatchMode=yes "$T" 'sparrows-layer store -' < "$F"; then N=$((N + 1)); fi
	done
	echo "$N layer(s) handed to $1."
}

# ./build.sh layer cosign <folder>: a second signer rebuilds the folder's layers from the same commit,
# with the same number, compares the signed lists, and only then adds a signature
layer_cosign() {
	local D=${1:-} F N V H TMP FP OK=0 CHOSEN
	[ -d "$D" ] && compgen -G "$D/*.layer" >/dev/null || die "Usage: ./build.sh layer cosign <folder of layers, as the first signer gave it>"
	need_sign_tool
	[ -f "$HERE/secrets/signer.key" ] || die "No signer key on this laptop: ./build.sh layer key"
	FP=$(sign_tool fp "$HERE/secrets/signer.key")
	F=$(compgen -G "$D/*.layer" | head -n 1)
	N=$(sign_tool manifest "$F" | sed -n 's/^number //p')
	V=$(sign_tool manifest "$F" | sed -n 's/^version //p')
	[[ "$N" =~ ^[0-9]{14}$ ]] && [ -n "$V" ] || die "$F: not readable"
	# The version must name this very commit, with nothing changed
	case "$V" in *-dirty) die "These layers were built from files not committed: they can't be rebuilt. Ask for a clean build." ;; esac
	if [[ "$V" =~ -g([0-9a-f]{7,40})$ ]]; then H=${BASH_REMATCH[1]}; else H=$(git -C "$HERE" rev-parse -q --verify "$V^{commit}" 2>/dev/null || true); fi
	[ -n "$H" ] && [[ "$(git -C "$HERE" rev-parse HEAD 2>/dev/null)" == "$H"* ]] || \
		die "These layers are version $V: check out that commit first (git checkout ${H:-<it>}), with nothing changed"
	[ -z "$(git -C "$HERE" status --porcelain -- . 2>/dev/null)" ] || die "Files are changed here and not committed: commit or put them aside first"
	TMP=$(mktemp -d)
	echo "Rebuilding layer $N, version $V, to compare..."
	CHOSEN=$(profiles)
	( STAMP=$N VERSION=$V; layers_into "$TMP" "$CHOSEN" >/dev/null ) || { rm -rf "$TMP"; die "Could not rebuild them here."; }
	for F in "$D"/*.layer; do
		if [ ! -f "$TMP/${F##*/}" ]; then
			echo "  ${F##*/}: not rebuilt here (is its line in your profiles.txt?): NOT signed"
		elif ! cmp -s <(sign_tool manifest "$F") <(sign_tool manifest "$TMP/${F##*/}"); then
			echo "  ${F##*/}: DIFFERS from what this commit builds (country? profiles.txt?): NOT signed"
			diff <(sign_tool manifest "$F") <(sign_tool manifest "$TMP/${F##*/}") | head -n 6 | sed 's/^/      /'
		elif sign_tool sign "$F" "$HERE/secrets/signer.key"; then
			OK=$((OK + 1))
		fi
	done
	rm -rf "$TMP"
	( cd "$D" && sha256sum -- *.layer > SHA256SUMS )
	echo "$OK layer(s) signed by $FP too."
}

# ./build.sh layer show [folder]: each layer of a folder (the newest by default): kind, number, signers
layer_show() {
	local D=${1:-$LAYERS/latest} F
	compgen -G "$D/*.layer" >/dev/null || die "No layer in $D"
	need_sign_tool
	for F in "$D"/*.layer; do
		echo "== ${F##*/}"
		sign_tool show "$F" | grep -v '^  '
		sign_tool verify "$F" "$HERE/keys/signers" "$(signers_needed)" || true
	done
}

layer_cmd() {
	case "${1:-}" in
		key)    layer_key ;;
		send)   shift; layer_send "$@" ;;
		drop)   shift; layer_drop "$@" ;;
		cosign) shift; layer_cosign "$@" ;;
		show)   shift; layer_show "$@" ;;
		-*|*/*) die "$USAGE" ;;
		*)      layer_build "$@" ;;
	esac
}

# ---------------------------------------------------------------- the builder page (builder/)

# The page: a small server on this laptop only (127.0.0.1), which runs this script for the page. It
# stays in the terminal it was started from: Ctrl+C there, or "Close" in the page, stops it
open_page() {
	command -v python3 >/dev/null || die "The builder page needs python3 (sudo apt install python3). Or: ./build.sh menu"
	[ -f "$HERE/builder/sparrows-builder.py" ] || die "No builder/ next to build.sh. Or: ./build.sh menu"
	exec python3 -I "$HERE/builder/sparrows-builder.py" "$@"
}

# ./build.sh find <words>: OpenWrt's devices whose name or profile holds every word
find_cli() {
	local LIST FOUND K T P D SEE
	[ -n "${1:-}" ] || die "Usage: ./build.sh find <part of the model name>, e.g. ./build.sh find eap225"
	LIST=$(device_list) || { LIST=''; echo "OpenWrt's device list could not be fetched (it needs Internet, not the Sparrows Wi-Fi): only the devices Sparrows knows."; }
	FOUND=$(find_devices "$LIST" "$1" | grep -v '^nolist$' || true)
	[ -n "$FOUND" ] || { echo "No device matching '$1' in OpenWrt $VER."; return 0; }
	while IFS=$'\t' read -r K T P D SEE; do
		[ "$K" = known ] && K='(known to Sparrows)' || K=''
		printf '%-44s %-18s %-24s %s\n' "$D" "$T" "$P" "$K"
		[ "${SEE:--}" = - ] || printf '    for the %s: use the line with that name\n' "$SEE"
	done <<<"$FOUND"
	echo "Then: ./build.sh add <role> <target> <profile> <tx2> <tx5> <ui|->   (roles: $ROLES)"
}

# For the builder page: short answers, one record per line, fields split by tabs. Not for a person to
# read. Each check is the one the terminal makes; a refusal is "code: words" on stderr, and exit 1
api() {
	local CMD=${1:-} LIST C
	[ "$#" -eq 0 ] || shift
	case "$CMD" in
		state)         api_state ;;
		check)         api_check "$@" ;;
		find)          LIST=$(device_list) || LIST=''
		               find_devices "$LIST" "$*" ;;
		roles)         api_roles "$@" ;;
		add)           ADDED_FROM="from the builder page" add_line "$@" ;;
		set-power)     api_set_power "$@" ;;
		set-country)   C=$(printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]')
		               [[ "$C" =~ ^[A-Z]{2}$ ]] || die "country: not two letters (ISO 3166)"
		               # local.conf keeps its other lines
		               { grep -v '^COUNTRY=' "$HERE/local.conf" 2>/dev/null || true; printf "COUNTRY='%s'\n" "$C"; } > "$HERE/local.conf.part"
		               mv "$HERE/local.conf.part" "$HERE/local.conf"
		               echo "$C" ;;
		set-key)       api_set_key "$@" ;;
		approvers)     api_approvers ;;
		add-approver)  api_add_approver ;;
		remove-approver) approvers_remove "$(printf '%s' "${1:-}" | tr 'A-F' 'a-f')"; echo ok ;;
		no-approvers)  api_no_approvers ;;
		make-approver) api_make_approver "$@" ;;
		add-admin-key) api_add_admin_key ;;
		make-ssh-key)  api_make_ssh_key ;;
		sd-images)     sd_images ;;
		sd-disks)      sd_disks ;;
		sd-look)       api_sd_look "$@" ;;
		sd-write)      api_sd_write "$@" ;;
		*)             die "api: unknown request '$CMD'" ;;
	esac
}

# Everything the page shows: the release, the country, the keys, the tools, each line of profiles.txt
# with what its interfaces do (or why it can't be built), and the images of the newest version
api_state() {
	local N=0 R T P X2 X5 U S REST WHY MAP PORTS U2 U5 RNS NEST LORA NEED LOCK F K V A C MISSING=''
	printf 'version\t%s\n' "$VERSION"
	printf 'openwrt\t%s\n' "$VER"
	printf 'country\t%s\n' "$COUNTRY"
	printf 'roles\t%s\n' "$ROLES"
	printf 'dir\t%s\n' "$HERE"
	N=$({ cat "$HERE"/keys/*.pub 2>/dev/null || true; } | awk 'NF >= 2 && $1 ~ /^(ssh-|ecdsa-|sk-)/' | wc -l)
	printf 'adminkeys\t%s\n' "$N"
	for K in flyway hedge lora; do
		F="$HERE/secrets/$K.key"
		if [ ! -e "$F" ]; then V=missing; elif radio_key_ok "$F" && { [ "$K" != lora ] || lora_key_ok "$F"; }; then V=ok; else V=bad; fi
		printf 'key\t%s\t%s\n' "$K" "$V"
	done
	if [ ! -f "$HERE/keys/approvers.txt" ]; then V=missing
	elif A=$(approver_keys 2>/dev/null); then V=$(printf '%s' "$A" | grep -c . || true)
	else V=bad; fi
	printf 'approvers\t%s\n' "$V"
	for C in wget zstd tar make gcc perl rsync python3 sha256sum gpgv git; do
		command -v "$C" >/dev/null || MISSING="$MISSING $C"
	done
	printf 'missing\t%s\n' "${MISSING# }"
	# The names of the devices Sparrows knows, for the page (devices/*/device.conf)
	for F in "$HERE"/devices/*/device.conf; do
		[ -f "$F" ] || continue
		K=${F%/device.conf}; K=${K##*/}
		IFS='|' read -r V _ <<<"$(device_info "$K")"
		[ -z "$V" ] || printf 'devname\t%s\t%s\n' "$K" "$V"
	done
	if git -C "$HERE" rev-parse >/dev/null 2>&1; then
		printf 'gituser\t%s\t%s\n' "$(git -C "$HERE" config user.name || true)" "$(git -C "$HERE" config user.email || true)"
	fi
	N=0
	while read -r R T P X2 X5 U S REST; do
		N=$((N + 1))
		WHY=$(bad_line "$R" "$T" "$P" "$X2" "$X5" "${U:--}" "${S:-}" "${REST:-}")
		if [ -n "$WHY" ]; then
			S=$(extra_uses "${S:-} ${REST:-}")
			printf 'line\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tbad\t%s\n' "$N" "$R" "$T" "$P" "$X2" "$X5" "${U:--}" "${S:--}" "$WHY"
			continue
		fi
		MAP=$(uses_of "$R" "$P" "$X2" "$X5" "${S:-} ${REST:-}")
		IFS='|' read -r PORTS U2 U5 RNS NEST LORA <<<"$MAP"
		NEED=''
		if has "$U5" flyway; then NEED="$NEED flyway"; fi
		if has "$U2" flyway; then NEED="$NEED hedge"; fi
		case "$LORA" in flyway,*) NEED="$NEED lora" ;; esac
		S=$(extra_uses "${S:-} ${REST:-}")
		LOCK=0
		if [ "$RNS" = 1 ] && grep -q '^HOME_START_MB=' "$HERE/devices/$P/device.conf" 2>/dev/null; then LOCK=1; fi
		NEED=${NEED# }
		printf 'line\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tok\t%s\t%s\t%s\n' "$N" "$R" "$T" "$P" "$X2" "$X5" "${U:--}" "${S:--}" "$MAP" "${NEED:--}" "$LOCK"
	done < <(profiles)
	if [ -d "$OUT/latest" ]; then
		printf 'latest\t%s\n' "$(readlink "$OUT/latest" || cat "$OUT/latest.txt" 2>/dev/null || echo latest)"
		for F in "$OUT"/latest/*.bin "$OUT"/latest/*.img.gz; do
			[ -f "$F" ] || continue
			K=$(awk -v f="${F##*/}" '$2 == f || $2 == "*" f { print $1 }' "$OUT/latest/SHA256SUMS" 2>/dev/null || true)
			printf 'image\t%s\t%s\t%s\n' "${F##*/}" "$(stat -c %s "$F")" "${K:--}"
		done
	fi
}

# A device line, checked as the build checks it: "ok <tab> what its interfaces do", or "bad <tab> why".
# Then "exists" when it is already in profiles.txt
api_check() {
	local WHY MAP
	WHY=$(bad_line "$@")
	if [ -n "$WHY" ]; then printf 'bad\t%s\n' "$WHY"; return 0; fi
	MAP=$(uses_of "$1" "$3" "$4" "$5" "${*:7}")
	printf 'ok\t%s\n' "$MAP"
	if in_profiles "$1" "$3"; then echo exists; fi
}

# A flyway's passphrase, made here (random) or given on stdin (the one the village already uses). One
# that is already there is replaced only when asked: the units in service keep the old one, and lose
# their link until they are updated with the new one
api_set_key() {
	local K=${1:-} HOW=${2:-} F V
	case "$K" in flyway|hedge|lora) ;; *) die "set-key: flyway, hedge or lora" ;; esac
	F="$HERE/secrets/$K.key"
	[ ! -e "$F" ] || [ "${3:-}" = replace ] || die "exists: secrets/$K.key is already there, not replaced"
	case "$HOW" in
		random) V=$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32) ;;
		given)  IFS= read -r V || true ;;
		*)      die "set-key: random or given" ;;
	esac
	( umask 077; mkdir -p "$HERE/secrets"; printf '%s\n' "$V" > "$F.part" )
	radio_key_ok "$F.part" || { rm -f "$F.part"; die "bad-key: one line of 8 to 63 printable ASCII characters (no accents)"; }
	[ "$K" != lora ] || lora_key_ok "$F.part" || { rm -f "$F.part"; die "bad-key: 8 to 63 letters and digits only"; }
	mv "$F.part" "$F"
	chmod -R go-rwx "$HERE/secrets" 2>/dev/null || true
	echo "secrets/$K.key"
}

# An admin's SSH public key, on stdin: kept as type and key only, since the comment at the end of a
# .pub file (often user@laptop) would name the admin. A private key is refused
api_add_admin_key() {
	local L T K N=''
	IFS= read -r L || true
	case "$L" in *PRIVATE*) die "private-key: a PRIVATE key. Nothing kept: give the .pub file" ;; esac
	read -r T K _ <<<"$L" || true
	{ [[ "${T:-}" =~ ^(ssh-|ecdsa-|sk-)[a-z0-9@.-]+$ ]] && [[ "${K:-}" =~ ^[A-Za-z0-9+/]{40,}=*$ ]]; } || \
		die "not-a-key: not an SSH public key (one line that starts with ssh-ed25519, ssh-rsa, ecdsa-... or sk-...)"
	mkdir -p "$HERE/keys"
	if { cat "$HERE"/keys/*.pub 2>/dev/null || true; } | awk -v k="$K" '$2 == k { f = 1 } END { exit !f }'; then echo already; return 0; fi
	[ ! -e "$HERE/keys/admin.pub" ] || { N=2; while [ -e "$HERE/keys/admin-$N.pub" ]; do N=$((N + 1)); done; N="-$N"; }
	printf '%s %s\n' "$T" "$K" > "$HERE/keys/admin$N.pub"
	echo "keys/admin$N.pub"
}

# A new SSH key for the admin, made here. Its passphrase comes on stdin (the page asks it twice), never
# on a command line: ssh-keygen, with no terminal (setsid), reads it there. ~/.ssh/id_ed25519 when there
# is none yet (ssh then uses it by itself), else ~/.ssh/sparrows_ed25519 (then -2, -3...): an existing
# key is never overwritten. Its public half goes into keys/ at once. Prints "made <tab> path", then
# "added <tab> keys/admin...pub" (or "added <tab> already")
api_make_ssh_key() {
	local PW D F N=1 TMP
	[ "${SPARROWS_CONTAINER:-}" != 1 ] || die "container: in the builder's container the key would be lost: make it on your computer"
	command -v ssh-keygen >/dev/null || die "no-ssh-keygen: ssh-keygen is missing (sudo apt install openssh-client)"
	command -v setsid >/dev/null || die "no-setsid: setsid is missing (util-linux)"
	IFS= read -r PW || true
	[ "${#PW}" -ge 10 ] && [ "${#PW}" -le 512 ] || die "passphrase: at least 10 characters"
	case "$PW" in *[[:cntrl:]]*) die "passphrase: one line of text" ;; esac
	D="$HOME/.ssh"
	mkdir -p "$D" && chmod 700 "$D"
	F="$D/id_ed25519"
	while [ -e "$F" ] || [ -e "$F.pub" ]; do
		F="$D/sparrows_ed25519"; [ "$N" = 1 ] || F="$F-$N"; N=$((N + 1))
	done
	# Made aside, then linked in place: ln refuses to replace a key that appeared meanwhile
	TMP=$(mktemp -d "$D/.sparrows-new.XXXXXX")
	printf '%s\n%s\n' "$PW" "$PW" | env -u DISPLAY -u WAYLAND_DISPLAY -u SSH_ASKPASS SSH_ASKPASS_REQUIRE=never \
		setsid -w ssh-keygen -q -t ed25519 -C sparrows-admin -f "$TMP/key" >/dev/null 2>&1 || true
	# A key that opens without a passphrase is never kept (ssh-keygen gives one when it reads nothing)
	if [ ! -s "$TMP/key" ] || [ ! -s "$TMP/key.pub" ] || ssh-keygen -y -P '' -f "$TMP/key" >/dev/null 2>&1; then
		rm -rf "$TMP"; die "keygen: ssh-keygen did not make a key with this passphrase. Nothing kept"
	fi
	if ! ln "$TMP/key" "$F" 2>/dev/null || ! ln "$TMP/key.pub" "$F.pub" 2>/dev/null; then
		rm -f "$F"; rm -rf "$TMP"; die "keygen: $F appeared meanwhile: try again"
	fi
	rm -rf "$TMP"
	printf 'made\t%s\n' "$F"
	printf 'added\t%s\n' "$(api_add_admin_key < "$F.pub")"
}

# The page's "what will it do?": each role on this device, with the powers it gets, or why it can't.
# The powers: those of its line in profiles.txt, else those of another line for this device, else 17
# and 23 dBm (the EU values of profiles.txt), a band device.conf gives no use set to -. A band the
# device can't use for this role is switched off, when the role still does its job without it.
#   device <tab> tx2 <tab> tx5 <tab> ui           (what a new line for this device gets)
#   role <tab> R <tab> ok <tab> tx2 <tab> tx5 <tab> MAP <tab> needs <tab> lock <tab> its line number, or -
#   role <tab> R <tab> bad <tab> code <tab> why
# code: need-<role> when this device's radios can't do that role (or that part of R), target, other
api_roles() {
	local T=${1:-} P=${2:-} R D2=17 D5=23 X2 X5 U UIOK=- L N WHY FIRST MAP C2 C5 NEED LOCK U2 U5 RNS i
	local CODE PART CANT='' CL LR
	[[ "$T" =~ ^[a-z0-9_-]+/[a-z0-9_-]+$ ]] || die "target: not name/subtarget"
	[[ "$P" =~ ^[A-Za-z0-9_][A-Za-z0-9_.,-]*$ ]] || die "profile: not a profile name"
	IFS='|' read -r _ _ _ C2 C5 <<<"$(device_info "$P")"
	[ -n "$C2" ] || D2=-
	[ -n "$C5" ] || D5=-
	L=$(profiles | awk -v p="$P" '$3 == p { print $4, $5, ($6 == "" ? "-" : $6); exit }')
	[ -z "$L" ] || read -r D2 D5 UIOK <<<"$L"
	IFS='|' read -r _ _ CL <<<"$(can "$P")"
	printf 'device\t%s\t%s\t%s\t%s\n' "$D2" "$D5" "$UIOK" "${CL:--}"
	for R in perch feeder hedge tree nest tree+feeder nest+feeder; do
		L=$(profiles | awk -v r="$R" -v p="$P" '$1 == r && $3 == p && $7 !~ /^uses=/ {
			print NR, $4, $5, ($6 == "" ? "-" : $6), ($7 ~ /^lora=/ ? substr($7, 6) : "-"); exit }')
		if [ -n "$L" ]; then read -r N X2 X5 U LR <<<"$L"; else N=- X2=$D2 X5=$D5 U=$UIOK LR=-; fi
		WHY=$(bad_line "$R" "$T" "$P" "$X2" "$X5" "$U"); FIRST=$WHY
		for i in 1 2; do
			{ [ -n "$WHY" ] && [ "$N" = - ]; } || break
			case "$WHY" in
				*"5 GHz radio can't"*)   X5=- ;;
				*"2.4 GHz radio can't"*) X2=- ;;
				*) break ;;
			esac
			WHY=$(bad_line "$R" "$T" "$P" "$X2" "$X5" "$U")
		done
		if [ -z "$WHY" ]; then
			MAP=$(uses_of "$R" "$P" "$X2" "$X5")
			role_kept "$R" "$MAP" || WHY=${FIRST:-"this device can't do what a $R does"}
		fi
		if [ -n "$WHY" ]; then
			# Why, in the page's words: the first part of R this device can't take (perch, feeder...)
			CODE=other
			case "$WHY" in
				"target '"*) CODE=target ;;
				*"radio can't"*|*"would do nothing"*|*"can't do what"*)
					CODE="need-${R%%+*}"
					for PART in ${R//+/ }; do if has "$CANT" "$PART"; then CODE="need-$PART"; break; fi; done ;;
			esac
			[ "$R" != "${R%+*}" ] || CANT="$CANT $R"
			printf 'role\t%s\tbad\t%s\t%s\n' "$R" "$CODE" "$WHY"
			continue
		fi
		IFS='|' read -r _ U2 U5 RNS _ <<<"$MAP"
		NEED=''
		if has "$U5" flyway; then NEED="$NEED flyway"; fi
		if has "$U2" flyway; then NEED="$NEED hedge"; fi
		NEED=${NEED# }
		LOCK=0
		if [ "$RNS" = 1 ] && grep -q '^HOME_START_MB=' "$HERE/devices/$P/device.conf" 2>/dev/null; then LOCK=1; fi
		printf 'role\t%s\tok\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$R" "$X2" "$X5" "$MAP" "${NEED:--}" "$LOCK" "$N" "$LR"
	done
}

# Does a unit still do what its role is for? perch: its 5 GHz flyway; hedge: its 2.4 GHz flyway;
# feeder: an open Wi-Fi; tree: Reticulum; nest: the nest's services
role_kept() {
	local PART U2 U5 RNS NEST
	IFS='|' read -r _ U2 U5 RNS NEST _ <<<"$2"
	for PART in ${1//+/ }; do
		case "$PART" in
			perch)  has "$U5" flyway || return 1 ;;
			hedge)  has "$U2" flyway || return 1 ;;
			feeder) has "$U2 $U5" feeder || return 1 ;;
			tree)   [ "$RNS" = 1 ] || return 1 ;;
			nest)   [ "$NEST" = 1 ] || return 1 ;;
		esac
	done
}

# The radio power of a line of profiles.txt (role and profile), checked as the build checks it. The
# rest of the file is kept as it is, comments included. Power is the village's choice: its country's
# limit minus the antenna's gain. $5, when given: its LoRa board, <use>,<dBm> (lora=), or - for none
api_set_power() {
	local R=${1:-} P=${2:-} X2=${3:-} X5=${4:-} NL=${5:-} L LL T U S WHY LN BODY C COLS DONE=0 OUTF="$HERE/profiles.txt.part"
	L=$(profiles | awk -v r="$R" -v p="$P" '$1 == r && $3 == p { print; exit }')
	[ -n "$L" ] || die "no-line: $R on $P is not in profiles.txt"
	read -r _ T _ _ _ U S <<<"$L"
	# The columns after ui: uses= as it is; lora= as it is, or the one given (- = none)
	LL=$(extra_lora "${S:-}")
	S=$(extra_uses "${S:-}")
	case "$NL" in '') ;; -) LL='' ;; *) LL=$NL ;; esac
	[ -z "$LL" ] || S="${S:+$S }lora=$LL"
	WHY=$(bad_line "$R" "$T" "$P" "$X2" "$X5" "${U:--}" "$S")
	[ -z "$WHY" ] || die "bad-line: $WHY"
	: > "$OUTF"
	while IFS= read -r LN || [ -n "$LN" ]; do
		BODY=${LN%%#*} C=''
		[ "$BODY" = "$LN" ] || C="#${LN#*#}"
		read -r -a COLS <<<"$BODY" || true
		if [ "$DONE" = 0 ] && [ "${#COLS[@]}" -ge 5 ] && [ "${COLS[0]}" = "$R" ] && [ "${COLS[2]}" = "$P" ]; then
			COLS[3]=$X2 COLS[4]=$X5
			LN="$(profile_line "${COLS[0]}" "${COLS[1]}" "${COLS[2]}" "$X2" "$X5" "${COLS[5]:--}" "$S")${C:+ $C}"
			DONE=1
		fi
		printf '%s\n' "$LN" >> "$OUTF"
	done < "$HERE/profiles.txt"
	mv "$OUTF" "$HERE/profiles.txt"
	echo "$X2 $X5${NL:+ $NL}"
}

# ---- approvers: keys/approvers.txt, one approver line each, then # and a note that stays on this computer

APPROVER_ID="$HOME/.sparrows-approver/identity"

# Can this computer be an approver? The approver's tool needs Reticulum (RNS) for python3. Asked from /,
# so that no RNS.py in the current folder answers in its place
approver_tool() ( cd / && python3 -E -c 'import RNS' >/dev/null 2>&1 )

# This computer's approver line (the identity sparrows-approve keeps): its key, and its post-quantum key
# when this computer's Python can make one. Or none, or unknown (an identity, but no Reticulum here to
# read it). Without Reticulum, identity.pub gives the key alone
my_approver_line() {
	local L=''
	[ -f "$APPROVER_ID" ] || { echo none; return; }
	if approver_tool; then L=$(python3 -E "$HERE/approver/sparrows-approve" id 2>/dev/null | tail -n 1 || true)
	else L=$(tr -d '[:space:]' < "$APPROVER_ID.pub" 2>/dev/null || true); fi
	approver_line "$L" || echo unknown
}
# Its key alone (128 hex), none or unknown
my_approver_key() { local L; L=$(my_approver_line); echo "${L%% *}"; }

# An approver line added to keys/approvers.txt, with its note. Already there: a line with a post-quantum
# key takes the place of the old one (its note kept); a line without one changes nothing
approvers_add() {
	local F="$HERE/keys/approvers.txt" K=${1%% *}
	mkdir -p "$HERE/keys"
	[ -f "$F" ] || ( umask 077; : > "$F" )
	if awk -v k="$K" '{ sub(/#.*/, "") } tolower($1) == k { f = 1 } END { exit !f }' "$F"; then
		[[ "$1" == *" pq1:"* ]] || return 0
		( umask 077; awk -v k="$K" -v l="$1" '{ x = $0; n = ""; i = index(x, "#"); if (i) { n = substr(x, i); x = substr(x, 1, i - 1) }
			split(x, a, " ") } tolower(a[1]) == k { print l (n == "" ? "" : "  " n); next } { print }' "$F" > "$F.part" )
		mv "$F.part" "$F"
		return 0
	fi
	[ -z "$(tail -c 1 "$F")" ] || echo >> "$F"
	if [ -n "${2:-}" ]; then printf '%s  # %s\n' "$1" "$2" >> "$F"; else printf '%s\n' "$1" >> "$F"; fi
}

# A key taken out of keys/approvers.txt (the other lines kept as they are)
approvers_remove() {
	local F="$HERE/keys/approvers.txt"
	[ -f "$F" ] || return 0
	( umask 077; awk -v k="$1" '{ l = $0; sub(/#.*/, "", l); n = split(l, a, " ") } n == 0 || tolower(a[1]) != k' "$F" > "$F.part" )
	mv "$F.part" "$F"
}

# The approvers, for the page: the list's place, this computer's own key, whether this computer can be
# one, and each line of the list with its note
#   file <tab> path    mine <tab> key|none|unknown    minepq <tab> 1 when this computer has a post-quantum key
#   tool <tab> ok|no-rns|container    rns <tab> version
#   appr <tab> key <tab> note <tab> 1 when it is this computer's key <tab> ok|bad (not a line) <tab> 1 when post-quantum
api_approvers() {
	local F="$HERE/keys/approvers.txt" L=none M T V
	printf 'file\t%s\n' "$F"
	printf 'exists\t%s\n' "$([ -f "$F" ] && echo 1 || echo 0)"
	if [ "${SPARROWS_CONTAINER:-}" = 1 ]; then T=container
	elif approver_tool; then T=ok L=$(my_approver_line)
	else T=no-rns L=$(my_approver_line); fi
	M=${L%% *}
	V=$(grep -o 'rns-[0-9][0-9.]*-' "$HERE/tree/role.conf" 2>/dev/null | head -n 1 || true); V=${V#rns-}; V=${V%-}
	printf 'mine\t%s\nminepq\t%s\ntool\t%s\nrns\t%s\n' "$M" "$([ "$L" != "$M" ] && echo 1 || echo 0)" "$T" "$V"
	[ -f "$F" ] || return 0
	awk -v m="$M" '{ k = $0; n = ""; i = index(k, "#"); if (i) { n = substr(k, i + 1); k = substr(k, 1, i - 1) }
		c = split(k, a, " "); if (c == 0) next
		gsub(/\t/, " ", n); gsub(/^ +| +$/, "", n); k = tolower(a[1]); p = (c > 1 ? a[2] : "")
		ok = (k ~ /^[0-9a-f]+$/ && length(k) == 128 && c <= 2 && (p == "" || (p ~ "^pq1:[A-Za-z0-9+/]+$" && length(p) == 1668)))
		print "appr\t" k "\t" n "\t" (k == m ? 1 : 0) "\t" (ok ? "ok" : "bad") "\t" (p == "" ? 0 : 1) }' "$F"
}

# An approver's line on stdin (sparrows-approve id), then a note on the next line. A Sideband identity
# backup, a PRIVATE key, is refused and nothing is kept
api_add_approver() {
	local K='' N=''
	IFS= read -r K || true
	IFS= read -r N || true
	K=${K//[[:space:]]/}
	[[ ! "$K" =~ ^[A-Z2-7]{100,}=*$ ]] || die "private-key: a Sideband identity backup, a PRIVATE key. Nothing kept: make a new identity in Sideband if it went anywhere"
	K=$(approver_line "$K") || die "not-a-key: not an approver line (sparrows-approve id: 128 hex characters, then maybe pq1:...). Nothing kept"
	N=$(printf '%s' "$N" | tr -d '\000-\037\177'); N=${N:0:60}
	approvers_add "$K" "$N"
	echo ok
}

# "No approvers": an empty list, so /home is opened by hand only (a list already there is kept)
api_no_approvers() {
	mkdir -p "$HERE/keys"
	[ -f "$HERE/keys/approvers.txt" ] || ( umask 077; : > "$HERE/keys/approvers.txt" )
	echo ok
}

# This computer as an approver: its identity made by sparrows-approve (once), its key added to the list.
# With "new": a new identity. The old one is kept aside (identity.old-<date>) and its key leaves the
# list: stations already running with it are opened by it only until they are updated
api_make_approver() {
	local OLD='' L
	[ "${SPARROWS_CONTAINER:-}" != 1 ] || die "container: in the builder's container the identity would be lost: make it on your computer"
	approver_tool || die "no-rns: Reticulum is not installed for python3 on this computer"
	if [ "${1:-}" = new ] && [ -f "$APPROVER_ID" ]; then
		OLD=$(my_approver_key)
		mv "$APPROVER_ID" "$APPROVER_ID.old-$(date +%Y%m%d-%H%M%S)"
		rm -f "$APPROVER_ID.pub"
	fi
	L=$(python3 -E "$HERE/approver/sparrows-approve" id 2>/dev/null | tail -n 1 || true)
	L=$(approver_line "$L") || die "approver: sparrows-approve id gave no key"
	[[ ! "$OLD" =~ ^[0-9a-f]{128}$ ]] || approvers_remove "$OLD"
	approvers_add "$L" "this computer"
	echo "${L%% *}"
}

# A card reader of sd_disks, or a refusal: the page can only ever name one of those
is_reader() { sd_disks | awk -F'\t' -v d="$1" '$1 == d { f = 1 } END { exit !f }'; }

# What is on a card: its partitions as lsblk shows them, then where its locked /home starts (sudo)
api_sd_look() {
	local DEV=${1:-} H A B
	is_reader "$DEV" || die "not-a-reader: $DEV is not a card reader or USB disk"
	lsblk -po NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT "$DEV" | sed 's/^/table\t/'
	H=$(sd_home "$DEV") || exit 1
	if [ -n "$H" ]; then read -r A B <<<"$H"; printf 'home\t%s\t%s\n' "$A" "$B"; else printf 'home\tnone\n'; fi
}

# The page's "Write": the same checks and the same writing as  ./build.sh sd. MODE: keep (rewrite the
# system, keep /home), erase (the user saw the /home and chose to erase it), new (the user saw no /home:
# if one is there now, it was not seen, so nothing is written). TYPED: the disk name the user typed
api_sd_write() {
	local IMG=${1:-} DEV=${2:-} MODE=${3:-} TYPED=${4:-} R O H HSTART='' HSIZE='' KEEP=0
	R=$(realpath -e -- "$IMG" 2>/dev/null) && O=$(realpath -e -- "$OUT" 2>/dev/null) || die "no-image: no such image"
	case "$R" in "$O"/*.img.gz) ;; *) die "no-image: not an SD-card image of build/images" ;; esac
	is_reader "$DEV" || die "not-a-reader: $DEV is not a card reader or USB disk"
	[ "$TYPED" = "${DEV#/dev/}" ] || die "name-differs: the name typed is not ${DEV#/dev/}. Nothing written"
	H=$(sd_home "$DEV") || exit 1
	read -r HSTART HSIZE <<<"$H" || true
	case "$MODE" in
		keep)  [ -n "$HSTART" ] || die "no-home: this card has no locked /home to keep. Nothing written"; KEEP=1 ;;
		erase) ;;
		new)   [ -z "$HSTART" ] || die "home-found: this card holds a locked /home that was not shown before. Nothing written: look at the card again" ;;
		*)     die "mode: keep, erase or new" ;;
	esac
	sd_write_core "$R" "$DEV" "$KEEP" "$HSTART" "$HSIZE"
}

# ---------------------------------------------------------------- main

ARG="${1:-}"
MENU=0
CHOSEN=''
USAGE="Usage: ./build.sh [page|menu|all|uses] | ./build.sh <numbers and roles> | ./build.sh sd [image.img.gz]
  | ./build.sh find <words> | ./build.sh add <line> | ./build.sh home|unlock|approvers <unit address>
  | ./build.sh layer [numbers and roles] | ./build.sh layer key|send|drop|cosign|show ...
  | ./build.sh clean [show]"
# No word, in a terminal: the builder page on a desktop, the menu elsewhere (SSH, a console)
if [ -z "$ARG" ] && [ -t 0 ] && [ -t 1 ]; then
	if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v python3 >/dev/null && [ -f "$HERE/builder/sparrows-builder.py" ]; then
		ARG=page
	else
		ARG=menu
	fi
fi
case "$ARG" in
	'')    CHOSEN=$(profiles) ;;
	page)  [ "$#" -eq 0 ] || shift; open_page "$@" ;;
	menu)  { [ -t 0 ] && [ -t 1 ]; } || die "The menu needs a terminal."
	       MENU=1; menu ;;
	all|uses) CHOSEN=$(profiles) ;;
	find)  shift; find_cli "$*"; exit 0 ;;
	add)   shift; add_line "$@"; exit 0 ;;
	api)   shift; api "$@"; exit 0 ;;
	sd)    write_sd "${2:-}"; exit 0 ;;
	home)  home_setup "${2:-}"; exit 0 ;;
	unlock) home_unlock "${2:-}"; exit 0 ;;
	approvers) home_approvers "${2:-}"; exit 0 ;;
	layer) shift; layer_cmd "$@"; exit 0 ;;
	clean) [ -z "${2:-}" ] || [ "${2:-}" = show ] || die "Usage: ./build.sh clean [show]"
	       clean_outdated "${2:-}"; exit 0 ;;
	-*|*/*) die "$USAGE" ;;
	*)     CHOSEN=$(pick_lines "$@") || die "$USAGE" ;;
esac
[ -n "$CHOSEN" ] || die "Nothing to build."

# Every chosen line checked before anything is downloaded
BAD=''
while read -r ROLE TARGET PROFILE TX2 TX5 UIOK SPEC REST; do
	WHY=$(bad_line "$ROLE" "$TARGET" "$PROFILE" "$TX2" "$TX5" "${UIOK:--}" "${SPEC:-}" "${REST:-}")
	[ -z "$WHY" ] || BAD="$BAD  $ROLE $TARGET $PROFILE: $WHY"$'\n'
done <<<"$CHOSEN"
[ -z "$BAD" ] || die "profiles.txt, line(s) to fix first:"$'\n'"${BAD%$'\n'}"

# What each port and radio will do, shown before anything is built
echo
echo "OpenWrt $VER. To build, and what each interface will do:"
while IFS= read -r LINE; do
	read -r ROLE TARGET PROFILE TX2 TX5 UIOK SPEC <<<"$LINE"
	W=''; [ "$UI" = 1 ] && [ "${UIOK:--}" = ui ] && W='  + web interface'
	printf '  %2s) %s\n' "$(line_number "$LINE")" "$ROLE on $PROFILE ($TARGET)$( [ -z "$(extra_uses "${SPEC:-}")" ] || echo ', manual')$W"
	uses_long "$(uses_of "$ROLE" "$PROFILE" "$TX2" "$TX5" "${SPEC:-}")"
	C=$(covered_by "$PROFILE")
	if [ -n "$C" ]; then
		echo "    WARNING: $PROFILE is OpenWrt's image for several boards. Is this unit one of: ${C% }?"
		echo "    Then build its own line instead: built as $PROFILE, it gets no name from its own MAC, none of"
		echo "    the firmware and drivers of its device file, no locked /home and no door."
	fi
done <<<"$CHOSEN"
# Every nest image gets the same village address scheme: say so once
if printf '%s\n' "$CHOSEN" | lines_of_role nest | grep -q . ; then
	echo "  Nests: Android needs a non-ULA prefix; the image uses 2001:db8:1::/64, the BENCH range (nest/files)."
fi
[ "$ARG" != uses ] || exit 0
# The country: asked once in a terminal, then kept in local.conf
if [ -z "$COUNTRY" ] && [ -t 0 ]; then
	echo "  Which country will these units stand in? Its radio rules apply to them."
	COUNTRY=$(ask "  Two letters, ISO 3166 (e.g. FR, DE, US, BR, IN): " | tr '[:lower:]' '[:upper:]')
	[[ "$COUNTRY" =~ ^[A-Z]{2}$ ]] && printf "COUNTRY='%s'\n" "$COUNTRY" > "$HERE/local.conf" && echo "  Kept in local.conf."
fi
[[ "$COUNTRY" =~ ^[A-Z]{2}$ ]] || die "The country the units stand in is needed: COUNTRY=XX ./build.sh (two letters, ISO 3166), or a line COUNTRY='XX' in local.conf"
echo "  Country: $COUNTRY. The radios use 2.4 GHz channel 1 (6 where a device fixes it) and 5 GHz 108 and 132"
echo "  (outdoor, radar checks). Check that $COUNTRY allows them, and the power in profiles.txt, before a unit goes up."
echo "  Version: $VERSION"
case "$VERSION" in
	*-dirty) echo "  Files are changed and not committed: these images can't be found in git later. Commit first to give them a version." ;;
	unversioned) echo "  Not a git checkout: these images have no version." ;;
esac
if [ -n "$(signer_keys)" ]; then
	echo "  Light updates: $(signer_keys | wc -l) signer key(s) from keys/signers/, $(signers_needed) needed to sign a layer"
else
	echo "  No signer key in keys/signers/: these units can't take light updates (./build.sh layer key, then build)"
fi
[ "$CHECK_SIG" = 1 ] || echo "  Skipped on purpose: the check of OpenWrt's signature (CHECK_SIG=0)"
[ "$CHECK_RULES" = 1 ] || echo "  Skipped on purpose: the check of the packages against the hard rules (CHECK_RULES=0)"
identity_check
# Approvers of the locked /home: asked once, if an image to build has one and the list doesn't exist yet
if [ ! -f "$HERE/keys/approvers.txt" ]; then
	LOCKS=0
	while read -r ROLE TARGET PROFILE TX2 TX5 UIOK SPEC; do
		IFS='|' read -r _ _ _ RNS _ <<<"$(uses_of "$ROLE" "$PROFILE" "$TX2" "$TX5" "${SPEC:-}")"
		if [ "$RNS" = 1 ] && grep -q '^HOME_START_MB=' "$HERE/devices/$PROFILE/device.conf" 2>/dev/null; then LOCKS=1; fi
	done <<<"$CHOSEN"
	if [ "$LOCKS" = 1 ]; then
		if [ -t 0 ]; then mkdir -p "$HERE/keys"; ask_approvers
		else echo "  No keys/approvers.txt: Pi units built now open their /home by hand only."; fi
	fi
elif [ -n "$(approver_keys 2>/dev/null)" ]; then
	echo "  Approvers of the locked /home: $(approver_keys | wc -l) from keys/approvers.txt, $(approver_keys | grep -c ' pq1:' || true) of them post-quantum"
fi
if [ "$MENU" = 1 ]; then
	case "$(ask "Go? [Y/n] ")" in [nN]*) exit 0 ;; esac
fi

compgen -G "$HERE/keys/*.pub" >/dev/null || die "Put admin SSH public keys in keys/*.pub first"
MISSING=''
for C in wget zstd tar make gcc perl rsync python3 sha256sum $( [ "$CHECK_SIG" = 0 ] || echo gpgv ); do
	command -v "$C" >/dev/null || MISSING="$MISSING $C"
done
# build.sh is written for a Debian or Ubuntu laptop (Sparrows Tao, "Build"): the packages are Debian's
[ -z "$MISSING" ] || die "Missing on this machine:$MISSING. On Debian or Ubuntu:
  sudo apt install build-essential file libncurses-dev zlib1g-dev gawk git gettext libssl-dev xsltproc rsync wget unzip python3 xz-utils zstd gpgv
(other distributions: the Image Builder's page on openwrt.org)"
mkdir -p "$BUILD" "$OUT"
case "$BUILD" in *[[:space:]]*) die "The build folder $BUILD has a space in its path, which the Image Builder can't handle. Set SPARROWS_BUILD=<a folder without spaces>" ;; esac
[ "$BUILD" = "$HERE/build" ] || echo "This folder's path has a space: the Image Builder works in $BUILD (images still go to $OUT)."
: > "$BUILD/.built"; : > "$BUILD/.skipped"; : > "$BUILD/.reused"

I=0 N=$(printf '%s\n' "$CHOSEN" | grep -c .)
while IFS= read -r LINE; do
	read -r ROLE TARGET PROFILE TX2 TX5 UIOK SPEC <<<"$LINE"
	I=$((I + 1))
	echo
	echo "=== Image $I of $N: line $(line_number "$LINE"), $ROLE on $PROFILE ($TARGET)"
	build_one "$ROLE" "$TARGET" "$PROFILE" "$TX2" "$TX5" "${UIOK:--}" "${SPEC:-}" </dev/null
done <<<"$CHOSEN"

echo
if [ -s "$BUILD/.skipped" ]; then
	echo "Skipped:"
	sed 's/^/  /' "$BUILD/.skipped"
	echo
fi
[ -s "$BUILD/.built" ] || die "No image was built."
# This version's checksums, for the kit and for anyone who checks an image: SHA256SUMS in its folder
( cd "$OUT/$VERSION" && shopt -s nullglob && IMGS=(*.bin *.img.gz) && sha256sum -- "${IMGS[@]}" > SHA256SUMS )
# build/images/latest: a link to the newest version's folder, and latest.txt names it. Where a link
# can't be followed (a Windows folder shared with the builder's container: SPARROWS_LATEST=copy), a copy
# made of links to the same files where it can be, so it takes no room
if [ -d "$OUT/latest" ] && [ ! -L "$OUT/latest" ]; then rm -rf "$OUT/latest"; fi
if [ "${SPARROWS_LATEST:-link}" = copy ] || ! ln -sfn "$VERSION" "$OUT/latest" 2>/dev/null; then
	rm -rf "$OUT/latest"
	cp -Rl "$OUT/$VERSION" "$OUT/latest" 2>/dev/null || { rm -rf "$OUT/latest"; cp -R "$OUT/$VERSION" "$OUT/latest"; }
fi
echo "$VERSION" > "$OUT/latest.txt"
echo "Version $VERSION, in $OUT/$VERSION (also $OUT/latest):"
( cd "$OUT/$VERSION" && while read -r I; do sha256sum -- "$I"; done < "$BUILD/.built" )
if [ -s "$BUILD/.reused" ]; then
	echo "Of these, $(grep -c . "$BUILD/.reused") file(s) used again, not rebuilt: nothing that goes into them changed."
fi

if grep -q -e '-ui-' "$BUILD/.built"; then
	echo
	echo "Web interface (images with -ui): it only listens on the unit itself. From your laptop:"
	echo "  ssh -N -L 8080:127.0.0.1:80 root@<station address>    then open http://localhost:8080"
	echo "  The first time, set the root password over SSH:  passwd   (SSH itself stays keys only)"
fi

if grep -q '\.img\.gz$' "$BUILD/.built"; then
	echo
	echo "Pi images: a unit with a locked /home stays locked after an update until  ./build.sh unlock <unit>"
	echo "(or sparrows-unlock on the unit). A card is written with  ./build.sh sd, which keeps /home."
fi

# What no build will use again (clean_outdated). The images are made already: a failure here loses none
if [ "${CLEAN:-1}" != 0 ]; then
	clean_outdated || echo "Removing outdated data stopped halfway: nothing built is lost. ./build.sh clean show  says what is left."
fi

if [ "$MENU" = 1 ] && grep -q '\.img\.gz$' "$BUILD/.built"; then
	echo
	case "$(ask "Write an SD-card image (Raspberry Pi, Radxa...) to a card now? [y/N] ")" in [yY]*) write_sd ;; esac
fi
