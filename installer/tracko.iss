; Tracko Windows installer (Inno Setup 6)
; Is file ko project ki root ke "installer" folder mein rakho:
;   poultrypro\installer\tracko.iss
; Banane ke liye pehle "flutter build windows --release" chalao.

#define MyAppName "Tracko"
#define MyAppVersion "1.0.3"
#define MyAppExe "poultrypro.exe"

[Setup]
; Ye ID kabhi mat badalna — isi se naya setup purane Tracko ko upgrade karta hai.
AppId={{8A54E6C3-E99A-4BBE-B6CE-5F398B73D9EA}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=Tracko
AppPublisherURL=https://trackoapp.in
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
; Per-user install: admin password nahi maangta, isliye in-app silent update chalta hai.
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\build\installer
OutputBaseFilename=tracko-windows-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={app}\{#MyAppExe}
CloseApplications=yes
RestartApplications=no

[Tasks]
Name: "desktopicon"; Description: "Desktop par shortcut banao"; GroupDescription: "Shortcuts:"

[Files]
; .lib / .exp / .pdb sirf build ke kaam ki files hain, chalne mein zaroorat nahi.
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Excludes: "*.lib,*.exp,*.pdb,*.ilk"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExe}"; Tasks: desktopicon

[Run]
; Silent update mein ye nahi chalta (app khud dobara khul jati hai).
Filename: "{app}\{#MyAppExe}"; Description: "Tracko kholo"; Flags: nowait postinstall skipifsilent
