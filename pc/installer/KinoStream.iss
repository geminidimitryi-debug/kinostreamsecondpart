#ifndef AppVersion
  #define AppVersion "2.0.0"
#endif

[Setup]
AppId={{8D6B4F6B-7E4A-4C61-B9A1-5F2B0D9F7C21}
AppName=KinoStream
AppVersion={#AppVersion}
AppPublisher=KinoStream
DefaultDirName={autopf}\KinoStream
DefaultGroupName=KinoStream
AllowNoIcons=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\dist
OutputBaseFilename=KinoStream-Setup-win32-x64
Compression=lzma2/normal
SolidCompression=yes
WizardStyle=modern
SetupIconFile=..\assets\icon.ico
UninstallDisplayIcon={app}\KinoStream.exe
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "..\dist\KinoStream-win32-x64\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\KinoStream"; Filename: "{app}\KinoStream.exe"
Name: "{group}\{cm:UninstallProgram,KinoStream}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\KinoStream"; Filename: "{app}\KinoStream.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\KinoStream.exe"; Description: "{cm:LaunchProgram,KinoStream}"; Flags: nowait postinstall skipifsilent
