; shoy Installer (Inno Setup 6). Wird vom GitHub-Workflow gebaut: erwartet ..\publish\shoy.exe
#define AppName "shoy"
#define AppVersion "9.0.0"

[Setup]
AppId={{B8E0C2F4-6F1D-4C0A-9E7A-5D2A7C1E9F31}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=shoy
DefaultDirName={autopf}\shoy
DefaultGroupName=shoy
DisableProgramGroupPage=yes
OutputDir=output
OutputBaseFilename=shoy-setup-{#AppVersion}
SetupIconFile=..\src\Shoy\Assets\shoy.ico
UninstallDisplayIcon={app}\shoy.exe
WizardImageFile=wizard.bmp
WizardSmallImageFile=wizard_small.bmp
WizardStyle=modern
Compression=lzma2
SolidCompression=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64

#if FileExists(AddBackslash(CompilerPath) + "Languages\German.isl")
[Languages]
Name: "german"; MessagesFile: "compiler:Languages\German.isl"
#endif

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\publish\shoy.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\shoy"; Filename: "{app}\shoy.exe"
Name: "{autodesktop}\shoy"; Filename: "{app}\shoy.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\shoy.exe"; Description: "shoy starten"; Flags: nowait postinstall skipifsilent
