# SVWS-Wenom-Sync

Scripte und Anleitung für IT-Dienstleister und Schulträger, um die Synchronisation zwischen dem
[SVWS-Server](https://github.com/SVWS-NRW/SVWS-Server) und dem WebNotenManager (WeNoM) automatisch,
z. B. per Cron-Job, anzustoßen. Das ersetzt den Button *Synchronisieren* im SVWS-Client.

## Inhalt

| Datei | Zweck |
|-------|-------|
| [`wenom_sync.sh`](wenom_sync.sh) | Bash-Script, das die Synchronisation über die REST-Schnittstelle des SVWS-Servers auslöst |
| [`wenom-sync.conf.example`](wenom-sync.conf.example) | Vorlage für die Konfiguration mit mehreren Schulen und Benutzern |
| [`.env.example`](.env.example) | Vorlage für eine einzelne Schule per `.env` (z. B. zum Testen) |
| [`docs/index.md`](docs/index.md) | Ausführliche Anleitung (als GitHub Pages vorgesehen) |

## Schnellstart

Voraussetzungen: `bash`, `curl`, `flock` und `jq` (`jq` nur für die Einstellung `alle`).

1. Im SVWS-Client pro Schule einen Benutzer mit **nur** der Kompetenz `NOTENMODUL_ADMINISTRATION` anlegen.
2. Konfiguration anlegen:
   ```bash
   cp .env.example .env && chmod 600 .env     # eine Schule, oder
   sudo cp wenom-sync.conf.example /etc/svws/wenom-sync.conf && sudo chmod 600 /etc/svws/wenom-sync.conf   # mehrere Schulen
   ```
3. Testen:
   ```bash
   ./wenom_sync.sh -n      # Testlauf, synchronisiert nichts
   ./wenom_sync.sh -v      # echter Lauf mit ausführlichem Log
   ```
4. Als Cron-Job einrichten, z. B. werktags alle 15 Minuten:
   ```cron
   */15 6-20 * * 1-5  /usr/local/bin/wenom_sync.sh -q -c /etc/svws/wenom-sync.conf
   ```

Alle Details (Optionen, Fehlersuche, Sicherheit, selbstsignierte Zertifikate) stehen in der [Anleitung](docs/index.md).

## Sicherheit

`.env` und Konfigurationsdateien enthalten Kennwörter und sind über `.gitignore` von Git ausgeschlossen.
Bitte nie einchecken und mit `chmod 600` schützen.

## Lizenz

Siehe [LICENSE](LICENSE).
