# Status: was ist geprüft, was nicht?

## Geprüft (statisch, in der Entwicklungsumgebung)
* Alle XAML-, csproj-, Manifest- und YAML-Dateien sind wohlgeformt.
* Alle 61 C#-Dateien: Klammern/Strings/Kommentare balanciert, kein ungültiges Zeichenliteral.
* Eigener Scope-Prüfer (CS0128/CS0136) über alle Dateien: 0 Treffer (ein echter Fehler wurde dabei gefunden und behoben; der Prüfer erkennt den Fehlertyp nachweislich).
* `using`-Abgleich und Mitglieder-Prüfung aller statischen Aufrufe: 0 Probleme.
* XAML: `x:Class` ↔ Code-Behind, alle Ressourcenschlüssel vorhanden, alle Binding-Pfade haben eine passende Eigenschaft.
* Die 82 Tweak-IDs entsprechen exakt denen von shoy 8.1; Profil-Zuordnung bis auf 6 bewusst entfernte gefährliche Tweaks identisch.
* Das Logo wurde gerendert und bei 16–512 px angesehen.

## NICHT geprüft (hier nicht möglich: kein Windows, kein .NET-SDK, kein Netzwerk)
* **Kompilierung** (Compiler-Fehler sind beim ersten Lauf wahrscheinlich).
* **Unit-Tests, Selbsttest, Single-File-Veröffentlichung, Installer.**
* **Aussehen und Verhalten der Oberfläche** (Layout, Animationen, Titelleiste/Maximieren, DataGrid-Verhalten).
* **UAC-Abfrage** und alle Windows-spezifischen Aufrufe (WMI, powercfg, schtasks, sc, netsh, bcdedit, fsutil, nvidia-smi, PowerShell-Cmdlets).
* Verhalten auf Laptops, mit AMD/Intel-GPU, in Domänen- oder VM-Umgebungen.

Der GitHub-Workflow deckt Build, Tests, Selbsttest, Veröffentlichung und einen Start-Test ab. Die Ergebnisse (`selftest.txt`, `TestResults/*.trx`) liegen als Artefakt bei.
Alles, was er nicht abdeckt (Optik, Tweaks auf echter Hardware), muss auf deinem PC getestet werden – **mit Wiederherstellungspunkt**.

## Bekannte Grenzen
* GPU-Auslastung benötigt Windows 10 1709+ und WDDM-2-Treiber (sonst „nicht verfügbar“). VRAM per WMI ist auf 4 GB begrenzt.
* Datenträger-Aktivität pro Prozess ist ein Näherungswert (Lese-/Schreibbytes seit der letzten Messung).
* Der Autostart erfasst Run-Schlüssel und Startordner, keine Anmelde-Aufgaben.
* Wenn sich ein anderer Administrator-Account per UAC anmeldet, zeigen `HKCU`-Tweaks auf dessen Profil.
* Die EXE ist nicht signiert (SmartScreen-Hinweis).
