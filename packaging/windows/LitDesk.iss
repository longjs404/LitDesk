; LitDesk Windows 安装包（Inno Setup 6）。CI 里用：ISCC /DAppVersion=2.1.1 /DBuildNumber=12 LitDesk.iss
; 安装到当前用户目录，不需要管理员权限；和 LitDesk 1.0 互不影响，可以同时装着。
#ifndef AppVersion
  #define AppVersion "2.1.1"
#endif
#ifndef BuildNumber
  #define BuildNumber "0"
#endif

[Setup]
AppId={{D32AA02D-EEBF-4E62-AC76-76AE39BBE870}
AppName=LitDesk
AppVersion={#AppVersion}.{#BuildNumber}
AppVerName=LitDesk {#AppVersion} (build {#BuildNumber})
AppPublisher=longjs404
DefaultDirName={localappdata}\Programs\LitDesk2
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
OutputDir=..\..\dist
OutputBaseFilename=LitDesk-Setup-{#AppVersion}
SetupIconFile=..\..\app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\LitDesk.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "..\..\app\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Registry]
; litdesk:// 链接（ResearchNote、HydroSpeak、ReviewMe 里点开文献或对比用）。应用启动时也会按实际位置登记一次，卸载时一并删除。
Root: HKCU; Subkey: "Software\Classes\litdesk"; ValueType: string; ValueName: ""; ValueData: "URL:LitDesk Protocol"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\litdesk"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\litdesk\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\LitDesk.exe"",0"
Root: HKCU; Subkey: "Software\Classes\litdesk\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\LitDesk.exe"" ""%1"""

[Icons]
Name: "{autoprograms}\LitDesk"; Filename: "{app}\LitDesk.exe"; AppUserModelID: "Longjs.LitDesk"
Name: "{autodesktop}\LitDesk"; Filename: "{app}\LitDesk.exe"; Tasks: desktopicon; AppUserModelID: "Longjs.LitDesk"

[Run]
Filename: "{app}\LitDesk.exe"; Description: "Launch LitDesk"; Flags: nowait postinstall skipifsilent
