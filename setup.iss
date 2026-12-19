
[Setup]
AppId=Buffer.Clipboard
AppName=Clip
AppVersion=0.9.7
AppPublisher=native.
DefaultDirName={localappdata}\Programs\Buffer
DefaultGroupName=Clip
DisableProgramGroupPage=yes
DisableWelcomePage=no
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
WizardStyle=modern
WizardImageFile=assets\setup-side.bmp
WizardSmallImageFile=assets\setup-mark.bmp
SetupIconFile=assets\buffer.ico
UninstallDisplayIcon={app}\buffer.ico
OutputDir=dist
OutputBaseFilename=Clip-Setup-0.9.7
Compression=lzma2
SolidCompression=yes

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Files]
Source: "vendor\native-desktop\LICENSE"; DestDir: "{app}"; DestName: "gpui-apache.txt"; Flags: ignoreversion
Source: "target\release\rust-clipboard.exe"; DestDir: "{app}"; DestName: "Buffer.exe"; Flags: ignoreversion
Source: "assets\buffer.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "assets\Inter-OFL.txt"; DestDir: "{app}"; DestName: "Inter-LICENSE.txt"; Flags: ignoreversion

[Tasks]
Name: "startup"; Description: "Запускать Clip вместе с Windows"; Flags: unchecked
Name: "desktopicon"; Description: "Создать ярлык на рабочем столе"; Flags: unchecked

[Icons]
Name: "{autoprograms}\Clip"; Filename: "{app}\Buffer.exe"; IconFilename: "{app}\buffer.ico"
Name: "{autodesktop}\Clip"; Filename: "{app}\Buffer.exe"; IconFilename: "{app}\buffer.ico"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "Buffer"; ValueData: """{app}\Buffer.exe"" --background"; Tasks: startup; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "Buffer"; Flags: uninsdeletevalue

[Run]
Filename: "{app}\Buffer.exe"; Parameters: "--native-register"; Flags: runhidden waituntilterminated
Filename: "{app}\Buffer.exe"; Description: "Открыть Clip"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{app}\Buffer.exe"; Parameters: "--native-unregister"; Flags: runhidden waituntilterminated; RunOnceId: "native-clip-unregister"

[Messages]
WelcomeLabel1=Установка Clip
WelcomeLabel2=Нажми Ctrl+Alt+V и выбери запись. Если захочешь открыть Clip по Win+V, включи это в настройках.

[Code]
var
  RestartAfterUpdate: Boolean;

function OpenProcess(Access: Cardinal; Inherit: Boolean; ProcessId: Cardinal): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function WaitForSingleObject(Handle: THandle; Milliseconds: Cardinal): Cardinal;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function InitializeSetup(): Boolean;
var
  ProcessId: Integer;
  ParentHandle: THandle;
begin
  Result := True;
  if ExpandConstant('{param:BUFFERUPDATE|0}') <> '1' then Exit;
  ProcessId := StrToIntDef(ExpandConstant('{param:BUFFERPID|0}'), 0);
  if ProcessId <= 0 then begin
    Result := False;
    Exit;
  end;
  ParentHandle := OpenProcess($00100000, False, ProcessId);
  if ParentHandle <> 0 then begin
    Result := WaitForSingleObject(ParentHandle, 20000) = 0;
    CloseHandle(ParentHandle);
  end;
  RestartAfterUpdate := Result;
end;

procedure DeinitializeSetup();
var
  AppFile: String;
  ResultCode: Integer;
begin
  if not RestartAfterUpdate then Exit;
  AppFile := AddBackslash(ExpandConstant('{param:DIR|}')) + 'Buffer.exe';
  if FileExists(AppFile) then
    { --background keeps Clip hidden at startup. SW_HIDE would override its first
      explicit ShowWindow, so the first hotkey after an update would not show the panel. }
    Exec(AppFile, '--background', ExtractFileDir(AppFile), SW_SHOWNORMAL, ewNoWait, ResultCode);
end;
