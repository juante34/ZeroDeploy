#define MyAppName "ZeroDeploy Datto RMM Packager"
#define MyAppVersion "1.0.0"
#define MyAppPublisher "ZeroDeploy"
#define MyAppExeName "ZeroDeploy.Builder.exe"

[Setup]
AppId={{7A93D2E1-8C44-4B19-A0E5-998877665502}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\ZeroDeploy Datto
DefaultGroupName={#MyAppName}
AllowNoIcons=yes
PrivilegesRequired=admin
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\Release
OutputBaseFilename=ZeroDeploy-Datto-Setup
SetupIconFile=..\Assets\zerodeploy.ico
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
SetupLogging=yes

[Languages]
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\ZeroDeploy.Builder.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\Presets\Generic\apps.json"; DestDir: "{app}"; DestName: "apps.json"; Flags: ignoreversion
Source: "..\GUIA_DE_USO.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\Assets\zerodeploy.ico"; DestDir: "{app}\Assets"; Flags: ignoreversion
Source: "..\Assets\zerodeploy-default.png"; DestDir: "{app}\Assets"; Flags: ignoreversion
Source: "..\DattoComponent\*"; DestDir: "{app}\DattoComponent"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\DeployEngine\*"; DestDir: "{app}\DeployEngine"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\Installers\System\install-windows-updates.ps1"; DestDir: "{app}\Installers\System"; Flags: ignoreversion
Source: "..\ZeroDeployPack\PostInstall\ZeroDeploy.UI.exe"; DestDir: "{app}\ZeroDeployPack\PostInstall"; Flags: ignoreversion
Source: "..\Presets\Generic\apps.json"; DestDir: "{app}\ZeroDeployPack\PostInstall"; DestName: "apps.json"; Flags: ignoreversion
Source: "..\ZeroDeployPack\PostInstall\Debloat-Win11.ps1"; DestDir: "{app}\ZeroDeployPack\PostInstall"; Flags: ignoreversion
Source: "..\ZeroDeployPack\PostInstall\Cleanup-ZeroDeploy.ps1"; DestDir: "{app}\ZeroDeployPack\PostInstall"; Flags: ignoreversion
Source: "..\ZeroDeployPack\PostInstall\Installers\System\install-windows-updates.ps1"; DestDir: "{app}\ZeroDeployPack\PostInstall\Installers\System"; Flags: ignoreversion
Source: "..\ZeroDeployPack\PostInstall\Assets\zerodeploy.ico"; DestDir: "{app}\ZeroDeployPack\PostInstall\Assets"; Flags: ignoreversion
Source: "..\ZeroDeployPack\PostInstall\Assets\zerodeploy-default.png"; DestDir: "{app}\ZeroDeployPack\PostInstall\Assets"; Flags: ignoreversion
Source: "..\ZeroDeployPack\WinPE\*"; DestDir: "{app}\ZeroDeployPack\WinPE"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Parameters: "--mode datto"
Name: "{group}\Componente Datto RMM"; Filename: "{app}\DattoComponent"
Name: "{group}\Guía de Uso"; Filename: "{app}\GUIA_DE_USO.md"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Parameters: "--mode datto"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Parameters: "--mode datto"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent shellexec
