# Analyse von shoy 8.1 (PowerShell)

Untersucht wurde `shoy.ps1` (11.503 Zeilen, 336 Funktionen, 82 Tweaks, 13 Seiten, 275 benannte UI-Elemente).

## Befunde

| # | Befund | Konsequenz |
|---|---|---|
| 1 | Ein einziges 647-KB-Skript, gestartet über `start_shoy.bat` mit `powershell.exe -ExecutionPolicy Bypass`. Relaunch mit `-Verb RunAs` versteckt Fehler (Hidden-Fenster). | Migration auf kompilierte .NET-8-App; UAC über Manifest. |
| 2 | Hintergrund-Läufe injizieren Funktionstexte in Runspaces; vier Funktionen (`Update-Ui`, `Write-Log`, `Show-Toast`, `Get-Ui`) sind dort bewusst doppelt als Stubs definiert. Fragil. | Saubere Trennung UI/Logik, `async/await`, ein Log. |
| 3 | Statisch konsistent: XAML gültig, Klammern balanciert, alle 171 `Get-Ui`/`FindName`-Referenzen existieren, alle 83 benannten Buttons werden verwendet. | Kein Hinweis auf strukturelle Fehler; Laufzeitverhalten unbekannt. |
| 4 | README: auch 8.1 wurde **nie auf Windows ausgeführt**. | Keine Garantie, dass Altfunktionen liefen. |
| 5 | Totcode: `if ($false)`-Wallpaper-Blöcke, Hintergrundbild nicht mehr vorhanden. | Nicht übernommen. |
| 6 | Tweaks mit hohem Risiko waren Teil des Profils „Max“ (Spectre/Meltdown aus, Memory Integrity aus, Defender-Ausschlüsse, Browser-Site-Isolation aus, ~80 Dienste, Appx-Entfernung, Aufgaben-Wildcards). | Als **Gefährlich** eingestuft, gesperrt, nie in Profilen, doppelte Bestätigung. |
| 7 | „Rückgängig“ setzte teils feste Windows-Standardwerte statt des echten Vorzustands. Überlappende Werte (z. B. NetworkThrottlingIndex in zwei Tweaks) konnten sich gegenseitig falsch zurücksetzen. | Snapshot je Tweak; gemeinsame Werte (`DwordShared`) setzen immer den Standard. |
| 8 | Fehlte: echter Task Manager, Diensteverwaltung, Autostart-Verwaltung (nur Bereinigen). | Neu entwickelt. |
| 9 | `webthreatdefsvc` (Defender-Webschutz) stand in der Liste „Vendor-Dienste“. | Aus der Liste entfernt (Sicherheitsfunktion). |
| 10 | `windowedopt`/`vrr` schreiben denselben Registrywert. | Unabhängige Merge-/Entfernen-Logik statt Snapshot. |

## Bewusste Abweichungen von 8.1

* Gefährliche Tweaks (siehe oben) sind **nicht mehr in Profilen** (`svcextra`, `svcultra`, `taskswild`, `rmapps`, `bloat`, `browserprocs`, außerdem `msiusb`, `mitigations`, `memint`, `gpupl`, `gpulock`, `defexcl`).
* `browserprocs` (Site-Isolation aus) ist neu als **Gefährlich** eingestuft.
* `svcvendor` ohne `webthreatdefsvc`.
* Update-Modus „Aus“ setzt nur die Richtlinie; Update-Dienste werden nicht deaktiviert.
* `network`: Ethernet-Treiberoptionen über die Registry der Netzwerkkarte (gesichert) statt per PowerShell-Cmdlet; WLAN-Optionen weiterhin per `Set-NetAdapterAdvancedProperty` (versteckt, gesichert).
