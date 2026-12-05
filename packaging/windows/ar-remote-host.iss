; Inno Setup Installer Script for AR Remote Desktop Host (Windows x64)
#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif

[Setup]
AppId={{8D6D4D7B-5C3A-4E12-9F0A-7F0A1B2C3D4E}
AppName=AR Remote Desktop Host
AppVersion={#AppVersion}
AppPublisher=AR Remote Desktop
AppPublisherURL=https://github.com/arifianilhamnrr/ar-remote-desktop
DefaultDirName={autopf}\AR Remote Desktop Host
DefaultGroupName=AR Remote Desktop
OutputDir=..\..\dist
OutputBaseFilename=AR-Remote-Host-{#AppVersion}-windows-x64-setup
Compression=lzma2/ultra64
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
PrivilegesRequired=lowest

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional shortcuts:"

[Files]
Source: "..\..\target\release\ar-host-ui.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\target\release\ar-host.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\AR Remote Desktop Host"; Filename: "{app}\ar-host-ui.exe"
Name: "{group}\Uninstall AR Remote Desktop Host"; Filename: "{uninstallexe}"
Name: "{autodesktop}\AR Remote Desktop Host"; Filename: "{app}\ar-host-ui.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\ar-host-ui.exe"; Description: "Launch AR Remote Desktop Host"; Flags: nowait postinstall skipifsilent
