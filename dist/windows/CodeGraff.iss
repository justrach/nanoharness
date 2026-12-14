; ISCC receives the verified portable folder, version and output from package-windows.ps1.
[Setup]
AppId=CodeGraff.Desktop
AppName=CodeGraff
AppVersion={#PackageVersion}
AppPublisher=CodeGraff
VersionInfoVersion={#PackageVersion}
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
; windows_update.zig replaces the entire app directory on restart. Keep
; the legacy install name and keep the uninstall log outside that swap.
DefaultDirName={localappdata}\Programs\Codegraff Harness
DisableDirPage=yes
UsePreviousAppDir=no
DisableProgramGroupPage=yes
UninstallFilesDir={localappdata}\Programs\Codegraff Harness Uninstall
UninstallDisplayIcon={app}\harness.ico
SourceDir={#StageDir}
SetupIconFile=harness.ico
WizardStyle=modern
SolidCompression=yes

[Files]
Source: "*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{userprograms}\CodeGraff"; Filename: "{app}\harness.exe"; WorkingDir: "{localappdata}\Programs"; IconFilename: "{app}\harness.ico"

[Run]
Filename: "{app}\harness.exe"; WorkingDir: "{localappdata}\Programs"; Description: "Open CodeGraff"; Flags: nowait postinstall skipifsilent
