# Feature-Matrix: shoy 8.1 → shoy 9

Legende: ✅ portiert · 🔁 ersetzt (andere, funktionierende Umsetzung) · ⏳ noch nicht portiert (Original liegt in `legacy/`) · ➕ neu

| Funktion in 8.1 | shoy 9 | Anmerkung |
|---|---|---|
| 82 Tweaks mit Apply/Undo | ✅ | IDs 1:1 geprüft (Unit-Test). Undo stellt jetzt den echten Vorzustand her. |
| Profile Balanced / Competitive / Laptop | 🔁 | Profile Minimal / Standard / Gaming / Schlank / Maximal-sicher; Laptop-Logik steckt in den Tweaks (Kern-Parking, Throttling, Dienste werden am Laptop übersprungen). |
| „Full restore“ + Snapshot mit .reg-Export | 🔁 | „Alle Tweaks zurücksetzen“ + Zustandsdatei je Tweak + Wiederherstellungspunkt. Keine .reg-Exporte. |
| Restore Point „shoy“ | ✅ | Tweak `restore`, Dashboard, Tools |
| Dashboard mit CPU/RAM/GPU/Disk/Netz | ✅ | Echte Messwerte, neues Layout |
| Live-PC-Modell (Animation) | ⏳ | durch Ring-Anzeigen und Diagramme ersetzt |
| Intro-Animation | ⏳ | bewusst weggelassen |
| Specs-Seite | ✅ | Systeminformationen |
| Storage-Seite | ✅ | Laufwerke (Dashboard) + Bereinigung + Speicheranalyse |
| Processes-Seite (Gruppen, Gap-Analyse) | 🔁 | Task Manager. Gruppierung und „warum bleibt es“-Analyse ⏳ |
| Checkup (Score, Fixes, Ping/Jitter) | 🔁 | Netzwerktest (Ping, Jitter, Verlust, DNS) in Tools; Score/Fix-Liste ⏳ |
| Vorher/Nachher-Bericht | ⏳ | Dashboard/Task Manager zeigen Live-Werte |
| Input Engine (Geräteerkennung, devices.json) | 🔁 | Eingabegeräte in Systeminformationen; Datenbank/Bewertung ⏳ |
| Debloat-Seite (App-Auswahl) | 🔁 | Tweaks `rmapps`/`bloat` (gesperrt, nicht umkehrbar); Einzelauswahl ⏳ |
| Config → Fixes (WU-Reset, Netzwerk, SFC, Explorer) | ✅ | Tools |
| Config → DNS | ✅ | Tools (Cloudflare/Google/Automatisch) |
| Config → Windows-Features installieren | ⏳ | |
| Updates-Seite (Standard/Nur Sicherheit/Aus) | ✅ | Tools (Aus = nur Richtlinie) |
| System-Seite (Gerätetyp, Wiederherstellung) | ✅ | Systeminformationen + Tools |
| Tuning: GPU pro Spiel, hohe CPU-Priorität pro Spiel | ✅ | Tools → Spiele-Profile (entfernbar) |
| Tuning: Shader-Cache leeren, DNS leeren, Netzwerk-Reset, SFC, DISM | ✅ | Bereinigung / Tools |
| Tuning: NVIDIA Power Limit / Takt sperren | ✅ | Tweaks `gpupl`, `gpulock` (gesperrt). Statusanzeige in Systeminformationen. Preset „90 %“ ⏳ |
| Tuning: Spiel einmal mit hoher Priorität starten | ⏳ | |
| Live-Helfer: 0,5-ms-Timer | ✅ | Einstellungen |
| Live-Helfer: Standby-RAM-Cleaner | ✅ | Einstellungen + Tools |
| Live-Helfer: Smart Background Debloat | ⏳ | |
| Live-Helfer: Aggressive Game Boost (Prozesse schließen) | ⏳ | bewusst nicht portiert (Risiko) |
| Akzentfarbe | ✅ | 6 Farben |
| Hintergrund Dark/Black/Gray/Light | ⏳ | nur Dark Mode |
| Autostart bereinigen | ✅ | Tweak `startup` + ➕ vollständige Autostart-Verwaltung |
| Task Manager | ➕ | |
| Dienste-Verwaltung | ➕ | |
| Autostart-Verwaltung | ➕ | |
| Neues Logo / Icon / Installer | ➕ | |

⏳-Einträge wurden **nicht entfernt, sondern noch nicht portiert**; die Originalimplementierung liegt in `legacy/shoy_v8_1_powershell/shoy.ps1`.
