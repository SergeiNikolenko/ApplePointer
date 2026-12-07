#define AppVersion GetEnv("APPLEPOINTER_VERSION")
#define PackageDir GetEnv("APPLEPOINTER_WINDOWS_PACKAGE")
#define OutputDirName GetEnv("APPLEPOINTER_RELEASE_DIR")

[Setup]
AppId={{62396499-0329-4FB5-847A-DA6DA098251C}
AppName=ApplePointer
AppVersion={#AppVersion}
AppPublisher=Sergei Nikolenko
AppPublisherURL=https://github.com/SergeiNikolenko/ApplePointer
AppSupportURL=https://github.com/SergeiNikolenko/ApplePointer/issues
AppUpdatesURL=https://github.com/SergeiNikolenko/ApplePointer/releases/latest
DefaultDirName={localappdata}\Programs\ApplePointer
DefaultGroupName=ApplePointer
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.19041
CloseApplications=yes
AppMutex=Local\ApplePointer
UninstallDisplayIcon={app}\ApplePointer.exe
SetupIconFile=ApplePointer.ico
OutputDir={#OutputDirName}
OutputBaseFilename=ApplePointer-{#AppVersion}-windows-x64-setup
Compression=lzma2
WizardStyle=modern

[Files]
Source: "{#PackageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\ApplePointer"; Filename: "{app}\ApplePointer.exe"

[Tasks]
Name: "autostart"; Description: "Start ApplePointer when signing in to Windows"; GroupDescription: "Additional options:"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "ApplePointer"; ValueData: """{app}\ApplePointer.exe"""; Tasks: autostart; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "ApplePointer"; Tasks: not autostart; Flags: uninsdeletevalue

[Run]
Filename: "{app}\ApplePointer.exe"; Description: "Launch ApplePointer"; Flags: nowait postinstall skipifsilent
