; Instalador profesional ZeroDeploy Builder. Compilar con scripts/build-release.ps1
#ifndef MyAppVersion
  #define MyAppVersion "5.2.6"
#endif
#ifndef StageDir
  #define StageDir "..\artifacts\stage"
#endif
#ifndef OutputDir
  #define OutputDir "..\artifacts"
#endif
#define MyAppName "ZeroDeploy Builder"
#define MyAppPublisher "ZeroDeploy"
#define MyAppExeName "ZeroDeploy.Builder.exe"

[Setup]
AppId={{4E21B7C0-6A12-4F8D-9B3E-112233445502}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\ZeroDeploy
DefaultGroupName={#MyAppName}
AllowNoIcons=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=ZeroDeploy-Setup-{#MyAppVersion}
SetupIconFile=..\Assets\zerodeploy.ico
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
SetupLogging=yes
UninstallDisplayName={#MyAppName}
UninstallDisplayIcon={app}\{#MyAppExeName}
VersionInfoVersion={#MyAppVersion}
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription=ZeroDeploy Builder - despliegue Windows por USB
; Firma: activar en CI con SignTool aprobado; nunca guardar certificado/clave en repo.
; SignTool=zerodeploy
; SignedUninstaller=yes

[Languages]
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Dirs]
Name: "{commonappdata}\ZeroDeploy\Profiles"; Permissions: users-modify
Name: "{commonappdata}\ZeroDeploy\Logs"; Permissions: users-modify
Name: "{commonappdata}\ZeroDeploy\Cache"; Permissions: users-modify

[Files]
Source: "{#StageDir}\Builder\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\DeployEngine\*"; DestDir: "{app}\DeployEngine"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\ZeroDeployPack\*"; DestDir: "{app}\ZeroDeployPack"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\Presets\*"; DestDir: "{app}\Presets"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\Assets\*"; DestDir: "{app}\Assets"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\apps.json"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\GUIA_DE_USO.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\LEEME-PRUEBA-USB.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\THIRD-PARTY-NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"; IconFilename: "{app}\{#MyAppExeName}"
Name: "{group}\Guía de uso"; Filename: "{app}\GUIA_DE_USO.md"
Name: "{group}\Desinstalar {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"; IconFilename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: filesandordirs; Name: "{app}\DeployEngine\__pycache__"
; Perfiles/logs en ProgramData se conservan al desinstalar para no perder configuración.

[Code]
function InitializeSetup(): Boolean;
begin
  Result := True;
  { Cliente self-contained: no requiere .NET. ADK/WinPE lo detecta Builder y
    ofrece instalación oficial Microsoft con UAC solo al crear USB. }
end;
