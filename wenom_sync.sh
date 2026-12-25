#!/bin/bash
#
# wenom_sync.sh - Synchronisiert den SVWS-Server per Cron-Job mit dem WebNotenManager (WeNoM).
#
# Das Script liest eine Konfigurationsdatei mit einem Eintrag pro Schule (Schema) und Benutzer
# und ruft für jeden Eintrag die Synchronisation über die REST-Schnittstelle des SVWS-Servers auf.
# Eine ausführliche Anleitung befindet sich in der Datei docs/index.md.
#
# Aufruf:  wenom_sync.sh [-c Konfigurationsdatei] [-n] [-q] [-v] [-h]
#   -c   Pfad zur Konfigurationsdatei (Standard: /etc/svws/wenom-sync.conf oder $WENOM_SYNC_CONF)
#   -n   Testlauf: zeigt nur an, was synchronisiert würde
#   -q   nur Fehler ausgeben (für Cron-Mails); Erfolge gehen nur an syslog
#   -v   ausführliche Ausgabe (Log-Meldungen des Servers werden auch bei Erfolg ausgegeben)
#   -h   Hilfe
#
# Rückgabewert: 0 = alle Synchronisationen erfolgreich, 1 = mindestens ein Fehler, 2 = Aufruf-/Konfigurationsfehler

set -u

# Optionale .env laden (Standard: neben dem Script, oder $WENOM_SYNC_ENV). Enthält z.B. SVWS_URL.
ENVFILE="${WENOM_SYNC_ENV:-$(dirname "$(readlink -f "$0")")/.env}"
if [ -r "$ENVFILE" ]; then
	# Die Datei wird als Shell-Code gelesen: nur laden, wenn sie vertrauenswürdig ist.
	read -r env_owner env_perm < <(stat -c '%u %a' "$ENVFILE")
	if { [ "$env_owner" = "$(id -u)" ] || [ "$env_owner" = 0 ]; } && [ $(( 8#$env_perm & 8#022 )) -eq 0 ]; then
		# Jeder Fehler in der Datei (z.B. fehlende Anführungszeichen) führt zum Abbruch.
		trap 'echo "FEHLER: Die Datei $ENVFILE enthält einen Fehler, Abbruch (Werte mit Leerzeichen oder Sonderzeichen in einfache Anführungszeichen setzen)." >&2; exit 2' ERR
		set -eE -a; . "$ENVFILE"; set +eE +a; trap - ERR
		[ $(( 8#$env_perm & 8#077 )) -eq 0 ] || echo "WARNUNG: '$ENVFILE' ist für andere Benutzer lesbar (chmod 600 empfohlen)." >&2
	else
		echo "WARNUNG: '$ENVFILE' wird ignoriert (muss dem Benutzer oder root gehören und darf für andere nicht beschreibbar sein)." >&2
	fi
fi

CONF="${WENOM_SYNC_CONF:-/etc/svws/wenom-sync.conf}"
DRYRUN=0
VERBOSE=0
QUIET=0
TIMEOUT="${WENOM_SYNC_TIMEOUT:-900}"     # Maximale Dauer pro Synchronisation in Sekunden
CURL_OPTS="${WENOM_SYNC_CURL_OPTS:-}"    # z.B. "--cacert /etc/svws/ca.pem"
URL="${SVWS_URL:-}"

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }
log()   { local msg; msg="$(date '+%F %T') $*"; { [ "$QUIET" = 0 ] || [[ "$*" == FEHLER* || "$*" == Beendet* ]]; } && echo "$msg"; command -v logger >/dev/null && logger -t wenom-sync -- "$*"; }

while getopts "c:nqvh" opt; do
	case "$opt" in
		c) CONF="$OPTARG" ;;
		n) DRYRUN=1 ;;
		q) QUIET=1 ;;
		v) VERBOSE=1 ;;
		h) usage; exit 0 ;;
		*) usage; exit 2 ;;
	esac
done

command -v curl >/dev/null || { echo "curl wird benötigt." >&2; exit 2; }
# Fallback ohne Konfigurationsdatei: ein einzelner Eintrag aus SVWS_SCHEMA, SVWS_USER, SVWS_PASSWORD
# (und optional SVWS_CONNECTION, Standard "alle") aus der Umgebung bzw. .env.
if [ ! -r "$CONF" ] && [ -n "${SVWS_SCHEMA:-}" ] && [ -n "${SVWS_USER:-}" ] && [ -n "${SVWS_PASSWORD:-}" ]; then
	CONF=$(mktemp); CONF_TMP="$CONF"
	printf '%s:%s:%s:%s\n' "$SVWS_SCHEMA" "$SVWS_USER" "${SVWS_CONNECTION:-alle}" "$SVWS_PASSWORD" > "$CONF"
fi
[ -r "$CONF" ] || { echo "Konfigurationsdatei '$CONF' nicht lesbar." >&2; exit 2; }

# Die Datei enthält Kennwörter: Warnung, falls andere Benutzer sie lesen dürfen.
perm=$(stat -c '%a' "$CONF" 2>/dev/null || echo 600)
[ "${perm: -2}" = "00" ] || echo "WARNUNG: '$CONF' ist für andere Benutzer lesbar (chmod 600 empfohlen)." >&2

# Parallele Läufe verhindern (z.B. wenn eine Synchronisation länger als das Cron-Intervall dauert)
exec 9>>"${TMPDIR:-/tmp}/wenom-sync.$(id -u).lock"
flock -n 9 || { log "Ein anderer Lauf ist noch aktiv, Abbruch."; exit 0; }

TMP=$(mktemp); ERR=$(mktemp); trap 'rm -f "$TMP" "$ERR" "${CONF_TMP:-}"' EXIT

# Führt einen GET-Request aus. Die Zugangsdaten werden über stdin an curl übergeben,
# damit sie nicht in der Prozessliste auftauchen. Ergebnis: HTTP-Code auf stdout, Body in $TMP.
http_get() {
	local user="$1" pass="$2" path="$3" cred
	cred="$user:$pass"; cred="${cred//\\/\\\\}"; cred="${cred//\"/\\\"}"
	# shellcheck disable=SC2086
	printf 'user = "%s"\n' "$cred" | curl -sS --max-time "$TIMEOUT" $CURL_OPTS -K - \
		-o "$TMP" -w '%{http_code}' "${URL%/}$path" 2>"$ERR" || true
}

# Prüft, ob die Antwort ein OperationResponse mit success=true ist.
is_success() {
	if command -v jq >/dev/null; then jq -e '.success == true' "$TMP" >/dev/null 2>&1
	else grep -Eq '"success"[[:space:]]*:[[:space:]]*true' "$TMP"; fi
}

print_log() {
	if command -v jq >/dev/null; then jq -r '.log[]? // empty' "$TMP" 2>/dev/null | sed 's/^/    /'
	else head -c 4000 "$TMP"; echo; fi
}

errors=0; count=0

while IFS= read -r line || [ -n "$line" ]; do
	line="${line%$'\r'}"
	[[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue

	# Globale Einstellung: URL=https://...
	if [[ "$line" =~ ^[[:space:]]*URL=(.*)$ ]]; then URL="${BASH_REMATCH[1]}"; continue; fi

	# Eintrag: schema:benutzer:verbindung:kennwort  (das Kennwort darf Doppelpunkte enthalten)
	IFS=: read -r schema user verbindung pass <<< "$line"
	if [ -z "$schema" ] || [ -z "$user" ] || [ -z "${pass:-}" ]; then
		log "FEHLER: Ungültige Zeile in $CONF (erwartet schema:benutzer:verbindung:kennwort)"; errors=$((errors+1)); continue
	fi
	if ! [[ "$schema" =~ ^[A-Za-z0-9_.-]+$ ]] || [[ "$schema" == *..* ]]; then
		log "FEHLER: Ungültiger Schemaname '$schema'"; errors=$((errors+1)); continue
	fi
	[ -n "$URL" ] || { echo "Keine URL konfiguriert (URL=... in der Konfiguration oder \$SVWS_URL)." >&2; exit 2; }
	# Kennwörter nie unverschlüsselt übertragen (Ausnahme nur bewusst: WENOM_SYNC_ALLOW_HTTP=1)
	if [[ "$URL" != https://* && "${WENOM_SYNC_ALLOW_HTTP:-0}" != 1 ]]; then
		echo "Die URL muss mit https:// beginnen (Basic-Auth sendet das Kennwort sonst im Klartext)." >&2; exit 2
	fi
	verbindung="${verbindung:-alle}"

	# Verbindungs-IDs bestimmen
	ids=()
	if [ "$verbindung" = "alle" ]; then
		command -v jq >/dev/null || { log "FEHLER [$schema]: Für 'alle' wird jq benötigt, oder eine Verbindungs-ID angeben."; errors=$((errors+1)); continue; }
		code=$(http_get "$user" "$pass" "/db/$schema/enm/connections")
		if [ "$code" != "200" ]; then
			log "FEHLER [$schema/$user]: Verbindungen konnten nicht gelesen werden (HTTP $code) $(head -c 300 "$ERR")"; errors=$((errors+1)); continue
		fi
		mapfile -t ids < <(jq -r '.[].id | select(type == "number") | floor' "$TMP" 2>/dev/null)
		[ "${#ids[@]}" -gt 0 ] || { log "HINWEIS [$schema]: Keine WeNoM-Verbindung hinterlegt."; continue; }
	elif [[ "$verbindung" =~ ^[0-9]+$ ]]; then
		ids=("$verbindung")
	else
		log "FEHLER [$schema]: Ungültige Verbindungs-ID '$verbindung' (Zahl oder 'alle')"; errors=$((errors+1)); continue
	fi

	for id in "${ids[@]}"; do
		count=$((count+1))
		if [ "$DRYRUN" = 1 ]; then log "TESTLAUF [$schema/$user]: würde Verbindung $id synchronisieren"; continue; fi
		code=$(http_get "$user" "$pass" "/db/$schema/enm/connection/$id/synchronize")
		if [ "$code" = "200" ] && is_success; then
			log "OK [$schema/$user] Verbindung $id synchronisiert"
			[ "$VERBOSE" = 1 ] && [ "$QUIET" = 0 ] && print_log
		else
			case "$code" in
				000) why="Server nicht erreichbar: $(head -c 300 "$ERR")" ;;
				401) why="Anmeldung fehlgeschlagen (Benutzer/Kennwort bzw. WeNoM-Zugangsdaten)" ;;
				403) why="Benutzer hat keine Kompetenz NOTENMODUL_ADMINISTRATION" ;;
				404) why="Schema oder Verbindung nicht gefunden" ;;
				502) why="Fehler bei der Verbindung zum WeNoM-Server" ;;
				*)   why="Unerwartete Antwort" ;;
			esac
			log "FEHLER [$schema/$user] Verbindung $id: HTTP $code - $why"
			print_log >&2
			errors=$((errors+1))
		fi
	done
done < "$CONF"

rm -f "$ERR"
[ "$count" -gt 0 ] || [ "$errors" -gt 0 ] || log "HINWEIS: Keine Einträge in $CONF gefunden."
[ "$errors" -eq 0 ] || { log "Beendet mit $errors Fehler(n)."; exit 1; }
exit 0
