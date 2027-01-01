#define AppName "Nagigram"
; 版本号口径：CalVer 日期版 / 序号版（见 src\lib\core\app_version.dart）
; 日期版只有日期（2026.12.26）；序号版在日期后加 .N（N = 当天第 N 版，如 2026.12.26.1）。
#define AppVersion "2027.01.01"
#define AppFull "2027.01.01.11"
#define AppVer4 "2027.01.01.11"
#define AppExeName "Nagigram.exe"
#define SrcDir "D:\Nagigram\程序"

[Setup]
AppId={{A7C4E912-2026-1224-NGRM-B8E2F1A4D6C3}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Rinagi
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=D:\Nagigram\dist
OutputBaseFilename=Nagigram-Setup-{#AppFull}-x64
Compression=lzma2
SolidCompression=yes
CloseApplications=force
RestartApplications=yes
ArchitecturesInstallIn64BitMode=x64
SetupIconFile=D:\Nagigram\_setup\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
WizardStyle=modern
VersionInfoVersion={#AppVer4}
VersionInfoProductName={#AppName}
VersionInfoProductVersion={#AppVer4}
VersionInfoCompany=Rinagi
VersionInfoDescription={#AppName} 安装程序
VersionInfoCopyright=Copyright (C) 2026 Rinagi

[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加快捷方式："

[Files]
Source: "{#SrcDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "启动 {#AppName}"; Flags: nowait postinstall skipifsilent

[Code]
// ==== 重复安装：自动静默卸载旧版 → 全新安装（避免旧 DLL / 旧界面逻辑残留）====
function GetUninstallString(): String;
var
  sUnInstPath: String;
  sUnInstallString: String;
begin
  // 本程序 AppId = {A7C4E912-2026-1224-NGRM-B8E2F1A4D6C3}，卸载信息固定在 <AppId>_is1
  sUnInstPath := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{A7C4E912-2026-1224-NGRM-B8E2F1A4D6C3}_is1';
  sUnInstallString := '';
  if not RegQueryStringValue(HKCU, sUnInstPath, 'UninstallString', sUnInstallString) then
    RegQueryStringValue(HKLM, sUnInstPath, 'UninstallString', sUnInstallString);
  Result := sUnInstallString;
end;

function IsUpgrade(): Boolean;
begin
  Result := GetUninstallString() <> '';
end;

procedure UnInstallOldVersion();
var
  sUnInstallString: String;
  iResultCode: Integer;
begin
  sUnInstallString := GetUninstallString();
  if sUnInstallString <> '' then begin
    sUnInstallString := RemoveQuotes(sUnInstallString);
    Exec(sUnInstallString, '/SILENT /NORESTART /SUPPRESSMSGBOXES', '', SW_HIDE, ewWaitUntilTerminated, iResultCode);
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then begin
    if IsUpgrade() then
      UnInstallOldVersion();
  end;
end;





