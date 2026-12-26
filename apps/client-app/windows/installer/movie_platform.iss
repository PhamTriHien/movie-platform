#ifndef AppVersion
  #define AppVersion "1.0.33"
#endif

#define AppName "Rạp Phim Trực Tuyến"
#define AppPublisher "Movie Platform"
#define AppExeName "movie_client_app.exe"
#define BuildDir "..\..\build\windows\x64\runner\Release"

[Setup]
AppId={{6D4D5E89-3B2E-4F92-9A5E-8B5D9E4A1B7C}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
DefaultDirName={localappdata}\Programs\MoviePlatform
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\build\windows\installer
OutputBaseFilename=movie-platform-setup-x64-{#AppVersion}
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[CustomMessages]
AdditionalShortcuts=Biểu tượng bổ sung:
CreateDesktopShortcut=Tạo biểu tượng trên Màn hình nền (Desktop)
LaunchApp=Khởi chạy %1 sau khi cài đặt

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopShortcut}"; GroupDescription: "{cm:AdditionalShortcuts}"; Flags: unchecked

[Files]
Source: "{#BuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Classes\movieplatform"; ValueType: string; ValueName: ""; ValueData: "URL:Movie Platform Protocol"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\movieplatform"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\movieplatform\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExeName}"",0"
Root: HKCU; Subkey: "Software\Classes\movieplatform\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExeName}"" ""%1"""
Root: HKCU; Subkey: "Software\MoviePlatform\WindowState"; Flags: dontcreatekey uninsdeletekey
Root: HKCU; Subkey: "Software\MoviePlatform"; Flags: dontcreatekey uninsdeletekeyifempty

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchApp,{#StringChange(AppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
