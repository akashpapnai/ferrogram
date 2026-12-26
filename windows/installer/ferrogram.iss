#ifndef MyAppVersion
  #define MyAppVersion "1.0.0"
#endif
#ifndef OutputBaseFilename
  #define OutputBaseFilename "ferrogram-v1.0.0-windows-x64-setup"
#endif

[Setup]
AppId={{0ECDBE20-53A6-466F-B169-87644D747C26}
AppName=FerroGram
AppVersion={#MyAppVersion}
AppPublisher=FerroGram
DefaultDirName={autopf}\FerroGram
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\..\out
OutputBaseFilename={#OutputBaseFilename}
SetupIconFile=..\..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\ferrogram.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\FerroGram"; Filename: "{app}\ferrogram.exe"
Name: "{autodesktop}\FerroGram"; Filename: "{app}\ferrogram.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\ferrogram.exe"; Description: "{cm:LaunchProgram,FerroGram}"; Flags: nowait postinstall skipifsilent
