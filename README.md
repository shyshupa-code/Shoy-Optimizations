# shoy 9 – Windows-Optimierung, Task Manager, Dienste & Autostart

Komplette Neuentwicklung von shoy in **C# / .NET 8 / WPF (MVVM)**. Ergebnis ist **eine einzige `shoy.exe`**
(self-contained, Single-File, ohne Konsolenfenster, mit UAC-Abfrage beim Start). Die alte PowerShell-Version liegt unverändert in `legacy/`.

> **Ehrlicher Stand:** Der Quellcode wurde in einer Linux-Umgebung ohne Windows und ohne .NET-SDK geschrieben und **statisch geprüft**.
> Er wurde dort **nicht kompiliert und nicht ausgeführt**. Die echte Prüfung (Build, 42 Unit-Tests, Selbsttest auf Windows) übernimmt der
> GitHub-Workflow in diesem Repository. Bis ein Lauf grün ist, ist **nichts davon als „funktioniert“ bestätigt**. Siehe `docs/STATUS.md`.

## EXE bauen lassen (GitHub Actions) – Schritt für Schritt

1. Auf <https://github.com> anmelden und **New repository** wählen (Name z. B. `shoy`, gern *Private*).
2. Im neuen Repository: **Add file → Upload files** und den **gesamten Inhalt dieses Ordners** hineinziehen
   (auch den Ordner `.github` – prüfe danach, dass `.github/workflows/build.yml` im Repository sichtbar ist). Dann **Commit changes**.
3. Oben auf **Actions** klicken. Der Lauf **„Build shoy.exe“** startet automatisch (sonst: *Run workflow*). Dauer ca. 5–10 Minuten.
4. Nach dem Lauf die fertige **`shoy.exe`** holen:
   * unter **Releases → „shoy Build N“** (einfachster Weg, enthält auch `shoy-setup-9.0.0.exe`, `SHA256.txt`, `selftest.txt`, `TWEAKS.md`), oder
   * im Lauf unten unter **Artifacts → shoy-windows-x64**.
5. Doppelklick auf `shoy.exe` → Windows fragt per **UAC** nach Administratorrechten → fertig. Es ist nichts zu installieren.
6. **Falls der Lauf rot ist:** Lauf öffnen, den roten Schritt aufklappen, die Fehlermeldung kopieren und weitergeben. Beim ersten Lauf
   sind Kompilierfehler wahrscheinlich, weil ich ohne Compiler gearbeitet habe.

Windows SmartScreen kann bei einer unsignierten EXE warnen („Weitere Informationen → Trotzdem ausführen“). Code-Signing ist nicht enthalten.

## Was der Workflow prüft (`.github/workflows/build.yml`)

| Schritt | Zweck |
|---|---|
| `dotnet build` | Kompiliert die Anwendung inkl. XAML |
| `dotnet test` | 42 Testfälle: Katalog (82 Tweaks), Engine Apply/Undo, Registry-Sicherung, Schutzlogik, Löschschutz, Live-Systemdaten |
| `dotnet publish` | Single-File, self-contained, win-x64 |
| `shoy.exe --selftest` | Prüft auf echtem Windows: CPU/RAM/Prozesse/Dienste/WMI/powercfg/schtasks, Schutz kritischer Prozesse, vollständiger Tweak-Durchlauf |
| `shoy.exe --dump-tweaks` | Erzeugt `TWEAKS.md` mit allen Tweaks, Risiken und Änderungen |
| Start-Test + Screenshot | Fenster startet ohne Absturz; `screenshot.png` (kann auf Runnern schwarz sein) |
| Inno Setup | Optionaler Installer `shoy-setup-9.0.0.exe` |

## Funktionen

* **Dashboard** – CPU, RAM, GPU (3D), Datenträger-Aktivität, CPU/GPU-Modell, Windows-Version, Laufzeit, Prozesse/Threads, Netzwerk, Laufwerke. Alles echte Windows-Daten.
* **Systemoptimierung** – alle **82 Tweaks** aus shoy 8.1 mit Beschreibung, Risikostufe, Vorschau „Das ändert dieser Tweak“, **Anwenden und Rückgängig**.
  5 Profile (Minimal, Standard, Gaming, Schlank, Maximal-sicher). Gefährliche Tweaks sind **standardmäßig gesperrt** und nie Teil eines Profils.
* **Task Manager** – Live-Prozessliste (CPU, RAM, Datenträger, Threads), Suche, Sortierung, Details, Beenden/Prozessbaum, Priorität, Schutz kritischer Prozesse; Leistungsansicht mit Live-Diagrammen.
* **Dienste** – alle Dienste, Start/Stopp/Neustart, Starttyp ändern, Originalwert wiederherstellen, geschützte Dienste.
* **Autostart** – Run-Schlüssel und Startordner, Ein/Aus wie im Windows-Task-Manager, Entfernen mit Sicherung und Wiederherstellen.
* **Systeminformationen** – Hardware, OS, Datenträger, Netzwerk, Eingabegeräte (live per WMI), Export.
* **Tools** – Bereinigung (Positivliste), Speicheranalyse, Netzwerktest, Energiepläne, Spiele-Profile, Windows Update, DNS, SFC/DISM, Standby-Liste, Wiederherstellungspunkt.
* **Einstellungen** – Akzentfarbe, Update-Intervall, Freischaltung gefährlicher Tweaks, 0,5-ms-Timer, automatische Standby-Bereinigung.

## Sicherheitskonzept

* **Sicherung vor jeder Änderung:** Der Originalzustand (Registrywerte, Dienst-Starttypen, Aufgabenstatus, Energiewerte …) wird vor dem Anwenden in `%SystemDrive%\shoy\state\<tweak>.json` gespeichert. **Rückgängig stellt diesen echten Ursprungszustand wieder her**, nicht nur einen Standardwert.
* **Bestätigung** vor jeder Änderung mit Liste aller Änderungen; gefährliche Tweaks doppelt.
* **Schutzlisten:** kritische Windows-Prozesse (lsass, csrss, svchost, dwm, MsMpEng, Anti-Cheat …) und Dienste (RPC, Audio, Netzwerk, Defender, Update …) werden nie beendet bzw. deaktiviert.
* **Löschschutz:** Bereinigung nur in einer Positivliste von Cache-/Temp-Ordnern; Laufwerkswurzeln, Windows-, Programm- und Benutzerordner sind nie betroffen; Junctions werden nicht verfolgt.
* **Admin:** `requireAdministrator` im Manifest → UAC beim Start, kein PowerShell-Neustart, keine Konsole. Einstellungen und Sicherungen liegen unter `%SystemDrive%\shoy` (wie in 8.1) und bleiben erhalten.
* **Fehlerbehandlung:** Globale Handler protokollieren (`%SystemDrive%\shoy\logs`) statt abzustürzen; alle Hintergrundaufgaben laufen mit Zeitlimit.

## Projektstruktur

```
src/Shoy.Core   UI-freie Logik: Tweaks, Engine, Dienste, Prozesse, Autostart, Monitor, Selbsttest
src/Shoy        WPF-Oberfläche (MVVM): Views, ViewModels, Theme, Controls, Branding
tests/Shoy.Tests  xUnit-Tests (laufen im Workflow auf Windows)
installer       Inno-Setup-Skript + Bilder
docs            Status, Analyse, Feature-Matrix, Branding-Generator
legacy          Originale PowerShell-Version 8.1 (unverändert)
```

Lokal bauen (Windows, .NET 8 SDK): `dotnet publish src/Shoy/Shoy.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -o publish`

## Weitere Dokumente

* `docs/STATUS.md` – was geprüft ist und was nicht (bitte lesen)
* `docs/FEATURE-MATRIX.md` – jede Funktion von 8.1: portiert, ersetzt oder noch offen
* `docs/ANALYSE.md` – Befunde der Analyse von shoy 8.1
