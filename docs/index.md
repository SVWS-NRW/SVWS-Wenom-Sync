---
title: Automatische Synchronisation mit dem WeNoM
---

# Automatische Synchronisation mit dem WebNotenManager (WeNoM) per Cron-Job

Das Script [`wenom_sync.sh`](https://github.com/SVWS-NRW/SVWS-Wenom-Sync/blob/master/wenom_sync.sh) startet die Synchronisation, die sonst im SVWS-Client per Button ausgelöst wird, automatisch.
Es unterstützt **mehrere Schulen (Schemata)** und **mehrere Benutzer** in einer Konfigurationsdatei, z. B. für Dienstleister, die viele Schulen betreuen.

## Voraussetzungen

- Der SVWS-Server ist per HTTPS erreichbar.
- In jedem Schema ist unter *Notenmodul* eine Verbindung zum WeNoM eingerichtet (URL und Client Secret). Diese Daten liegen im SVWS-Server, das Script benötigt sie nicht.
- Auf dem Rechner, auf dem das Script läuft: `bash`, `curl`, `flock` (Paket `util-linux`) und `jq`.
  `jq` wird nur für die Einstellung `alle` benötigt (siehe unten). Mit fester Verbindungs-ID läuft das Script auch ohne `jq`.

## 1. Benutzer für die Synchronisation anlegen

Pro Schule (Schema) wird im SVWS-Client ein eigener technischer Benutzer angelegt, z. B. `wenom-sync`:

1. *Schule → Benutzerverwaltung → Benutzer hinzufügen*
2. Ein starkes, zufälliges Kennwort vergeben.
3. Dem Benutzer **nur** die Kompetenz **`NOTENMODUL_ADMINISTRATION`** zuweisen (direkt oder über eine Benutzergruppe). Weitere Rechte sind nicht nötig. Admin-Rechte sollten bewusst *nicht* vergeben werden.

Hat ein Dienstleister mehrere Schulen, kann pro Schema derselbe Benutzername verwendet werden. Die Benutzer sind je Schema getrennt.

## 2. Konfigurationsdatei anlegen

Vorlage: [`wenom-sync.conf.example`](https://github.com/SVWS-NRW/SVWS-Wenom-Sync/blob/master/wenom-sync.conf.example)

```bash
sudo mkdir -p /etc/svws
sudo cp wenom-sync.conf.example /etc/svws/wenom-sync.conf
sudo chown <cron-benutzer> /etc/svws/wenom-sync.conf
sudo chmod 600 /etc/svws/wenom-sync.conf     # enthält Kennwörter!
```

Aufbau:

```
URL=https://svws.example.de

# schema:benutzer:verbindung:kennwort
gymnasium_musterstadt:wenom-sync:alle:GeheimesKennwort1
realschule_beispiel:sync-realschule:1:AnderesKennwort2
gesamtschule_test:sync-a:1:Kennwort3
gesamtschule_test:sync-b:2:Kennwort4
```

| Feld | Bedeutung |
|------|-----------|
| `URL=` | Basis-URL des SVWS-Servers, ohne Schema-Namen und ohne `/` am Ende. Alternativ über die Umgebungsvariable `SVWS_URL`. |
| `schema` | Name des Datenbankschemas der Schule (erlaubt: Buchstaben, Ziffern, `_`, `.`, `-`). |
| `benutzer` | SVWS-Benutzer mit der Kompetenz `NOTENMODUL_ADMINISTRATION`. |
| `verbindung` | ID der WeNoM-Verbindung **oder** `alle` (leer = `alle`). Bei `alle` liest das Script die Verbindungen der Schule aus und synchronisiert jede einzelne. |
| `kennwort` | Steht am Zeilenende und darf Doppelpunkte enthalten. |

Leere Zeilen und Zeilen mit `#` am Anfang werden ignoriert. Pro Schule dürfen beliebig viele Zeilen stehen (z. B. mehrere Benutzer oder mehrere Verbindungen).
Die Einträge werden nacheinander abgearbeitet. Ein Fehler bei einer Schule stoppt die anderen nicht.

Die ID einer Verbindung findest du im SVWS-Client in der Notenmodul-Verwaltung oder per
`curl -u benutzer https://svws.example.de/db/<schema>/enm/connections` (das Kennwort wird abgefragt und erscheint so nicht in der Prozessliste oder der Shell-Historie).

## 3. Testen

```bash
chmod +x wenom_sync.sh
sudo cp wenom_sync.sh /usr/local/bin/wenom_sync.sh

wenom_sync.sh -c /etc/svws/wenom-sync.conf -n      # Testlauf, es wird nichts synchronisiert
wenom_sync.sh -c /etc/svws/wenom-sync.conf -v      # echter Lauf mit ausführlichem Log
```

Optionen:

| Option | Wirkung |
|--------|---------|
| `-c Datei` | Konfigurationsdatei (Standard: `/etc/svws/wenom-sync.conf` oder `$WENOM_SYNC_CONF`) |
| `-n` | Testlauf, zeigt nur an, was synchronisiert würde |
| `-q` | gibt nur Fehler aus (für Cron-Mails), Erfolge gehen nur an syslog |
| `-v` | gibt auch bei Erfolg die Log-Meldungen des Servers aus |
| `-h` | Hilfe |

Umgebungsvariablen (auch in der `.env` möglich): `SVWS_URL`, `SVWS_SCHEMA`, `SVWS_USER`, `SVWS_PASSWORD`, `SVWS_CONNECTION`, `WENOM_SYNC_ENV`, `WENOM_SYNC_CONF`, `WENOM_SYNC_TIMEOUT` (Sekunden pro Synchronisation, Standard 900), `WENOM_SYNC_CURL_OPTS` (z. B. `--cacert /etc/svws/ca.pem` bei eigener Zertifizierungsstelle).

Rückgabewerte: `0` = alles erfolgreich, `1` = mindestens eine Synchronisation fehlgeschlagen, `2` = Aufruf- oder Konfigurationsfehler.

## 4. Cron-Job einrichten

`crontab -e` des Benutzers, der die Konfigurationsdatei lesen darf:

```cron
MAILTO=admin@example.de
# werktags alle 15 Minuten zwischen 6 und 20 Uhr
*/15 6-20 * * 1-5  /usr/local/bin/wenom_sync.sh -c /etc/svws/wenom-sync.conf >> /var/log/wenom-sync.log 2>&1
```

Hinweise:

- Das Script verhindert selbst parallele Läufe (`flock`). Dauert eine Synchronisation länger als das Intervall, wird der nächste Lauf übersprungen.
- Meldungen gehen an die Standardausgabe und zusätzlich an syslog (`journalctl -t wenom-sync` bzw. `/var/log/syslog`).
- Soll Cron nur bei Fehlern eine Mail senden, `-q` verwenden und die Umleitung in die Log-Datei weglassen (`MAILTO` setzen). Erfolgsmeldungen gehen dann nur an syslog.
- Bei vielen Schulen ein größeres Intervall wählen. Alle Einträge laufen nacheinander, die Gesamtdauer ist die Summe der Einzelläufe.

### Alternative: Einzelner Eintrag per `.env`

Für einen schnellen Test oder eine einzelne Schule geht es auch ohne Konfigurationsdatei. Das Script lädt automatisch eine Datei `.env`, die neben `wenom_sync.sh` liegt (anderer Pfad: `WENOM_SYNC_ENV=/pfad/.env`). Vorlage: [`.env.example`](https://github.com/SVWS-NRW/SVWS-Wenom-Sync/blob/master/.env.example)

```bash
cp .env.example .env
chmod 600 .env          # enthält ein Kennwort!
```

```bash
SVWS_URL=https://svws.example.de
SVWS_SCHEMA=gymnasium_musterstadt
SVWS_USER=wenom-sync
SVWS_PASSWORD='GeheimesKennwort1'   # Sonderzeichen in einfache Anführungszeichen
SVWS_CONNECTION=alle                # Verbindungs-ID oder "alle"
```

Sind `SVWS_SCHEMA`, `SVWS_USER` und `SVWS_PASSWORD` gesetzt und gibt es keine lesbare Konfigurationsdatei, wird genau dieser eine Eintrag synchronisiert. Eine vorhandene Konfigurationsdatei hat Vorrang. Die `.env` ist über `.gitignore` von Git ausgeschlossen.

### Selbstsigniertes Zertifikat (z. B. Testserver)

Bei einem selbstsignierten Zertifikat meldet `curl` `SSL certificate problem: self-signed certificate`. Statt die Prüfung abzuschalten, wird das Zertifikat des Servers als vertrauenswürdig angegeben:

```bash
openssl s_client -connect svws.example.de:443 -servername svws.example.de </dev/null | openssl x509 -outform PEM > /etc/svws/ca.pem
```

In der `.env` oder der Umgebung: `WENOM_SYNC_CURL_OPTS='--cacert /etc/svws/ca.pem'` (in der `.env` mit Anführungszeichen)

## Fehlersuche

| Meldung | Ursache |
|---------|---------|
| `HTTP 000 – Server nicht erreichbar` | URL falsch, Server nicht erreichbar oder TLS-Zertifikat nicht vertrauenswürdig (siehe „Selbstsigniertes Zertifikat“). |
| `HTTP 401` | Benutzer/Kennwort falsch **oder** die Anmeldung des SVWS-Servers beim WeNoM ist fehlgeschlagen (Client Secret prüfen). Die Log-Zeilen unter der Fehlermeldung zeigen, welcher Fall vorliegt. |
| `HTTP 403` | Dem Benutzer fehlt die Kompetenz `NOTENMODUL_ADMINISTRATION`. |
| `HTTP 404` | Schema oder Verbindungs-ID existiert nicht. |
| `HTTP 502` | Der WeNoM-Server ist nicht erreichbar oder meldet einen Fehler. |
| `Für 'alle' wird jq benötigt` | `jq` installieren oder eine feste Verbindungs-ID eintragen. |

## Sicherheit

- Konfigurationsdatei mit `chmod 600` schützen. Das Script warnt, falls sie für andere lesbar ist.
- Die Zugangsdaten werden `curl` über stdin übergeben und erscheinen daher nicht in der Prozessliste.
- Pro Schule einen eigenen Benutzer mit minimalen Rechten verwenden. Kennwörter regelmäßig erneuern.
- Das Script verlangt HTTPS und bricht bei `http://` ab (Ausnahme nur für Tests: `WENOM_SYNC_ALLOW_HTTP=1`). Auf TLS-Prüfung (`-k`) sollte verzichtet werden.
- Eine `.env` wird als Shell-Code gelesen. Das Script lädt sie nur, wenn sie dem ausführenden Benutzer oder root gehört und für andere nicht beschreibbar ist. Das Verzeichnis des Scripts sollte ebenfalls nur für vertrauenswürdige Benutzer beschreibbar sein.
- Das Zertifikat eines selbstsignierten Servers sollte über einen vertrauenswürdigen Weg (nicht über ein unsicheres Netz) bezogen werden.
