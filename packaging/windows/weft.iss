#ifndef Version
  #error Pass /DVersion=<version>
#endif
#ifndef Bin
  #error Pass /DBin=<absolute path to the release binaries>
#endif

[Setup]
AppId={{6F3B8C2E-5A41-4D7E-9B0C-2E8F1A7D4C90}
AppName=Weft
SetupMutex=WeftSetup
AppVersion={#Version}
AppPublisher=Weft
AppPublisherURL=https://github.com/qateralong/weft
AppUpdatesURL=https://github.com/qateralong/weft/releases
SetupArchitecture=x64
UseSetupLdr=x64
MinVersion=10.0
PrivilegesRequired=admin
DefaultDirName={autopf}\Weft
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableFinishedPage=yes
DisableStartupPrompt=yes
ShowLanguageDialog=auto
UninstallDisplayIcon={app}\weft-gui.exe
OutputBaseFilename=weft-{#Version}-x64-setup
SetupIconFile=..\..\crates\weft-gui\icons\icon.ico
WizardStyle=modern
Compression=lzma2/fast
SolidCompression=no
CloseApplications=yes
RestartApplications=no
ChangesEnvironment=yes
SetupLogging=yes
UninstallLogging=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Files]
Source: "{#Bin}\weftd.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Bin}\weft.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Bin}\weft-gui.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Bin}\wintun.dll"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Weft"; Filename: "{app}\weft-gui.exe"; WorkingDir: "{app}"

[Registry]
Root: HKLM; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "Weft"; ValueData: """{app}\weft-gui.exe"" --hidden"; Flags: uninsdeletevalue
Root: HKLM; Subkey: "Software\Weft\Setup"; Flags: uninsdeletekeyifempty

[UninstallRun]
Filename: "{app}\weftd.exe"; Parameters: "service cleanup"; Flags: runhidden skipifdoesntexist; RunOnceId: "WeftCleanup"

[Code]
const
  WeftUpgradeCode = '{6F3B8C2E-5A41-4D7E-9B0C-2E8F1A7D4C90}';
  EnvKey = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment';
  SetupKey = 'Software\Weft\Setup';
  UninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall';
  ErrorServiceDoesNotExist = 1060;
  ErrorNoMoreItems = 259;
  ServiceQueryStatus = $0004;
  ServiceStop = $0020;
  ServiceStartPending = 2;
  ServiceStopPending = 3;
  ServiceStopped = 1;

type
  TServiceStatus = record
    ServiceType, CurrentState, ControlsAccepted, Win32ExitCode: Cardinal;
    ServiceExitCode, CheckPoint, WaitHint: Cardinal;
  end;

function MsiEnumRelatedProducts(UpgradeCode: String; Reserved, Index: Cardinal;
  ProductCode: String): Cardinal;
  external 'MsiEnumRelatedProductsW@msi.dll stdcall delayload';

function OpenSCManager(MachineName, DatabaseName: NativeUInt; Access: Cardinal): NativeUInt;
  external 'OpenSCManagerW@advapi32.dll stdcall';
function OpenService(Manager: NativeUInt; ServiceName: String; Access: Cardinal): NativeUInt;
  external 'OpenServiceW@advapi32.dll stdcall';
function QueryServiceStatus(Service: NativeUInt; var Status: TServiceStatus): Boolean;
  external 'QueryServiceStatus@advapi32.dll stdcall';
function ControlService(Service: NativeUInt; Control: Cardinal; var Status: TServiceStatus): Boolean;
  external 'ControlService@advapi32.dll stdcall';
function CloseServiceHandle(Handle: NativeUInt): Boolean;
  external 'CloseServiceHandle@advapi32.dll stdcall';

var
  RestartPreviousService, InstallationFinished: Boolean;

function LaunchWeft: Boolean;
var
  Index: Integer;
begin
  Result := not WizardSilent;
  for Index := 1 to ParamCount do
    if CompareText(ParamStr(Index), '/LAUNCHWEFT') = 0 then
      Result := True;
end;

procedure StopPreviousService;
var
  Manager, Service: NativeUInt;
  Status: TServiceStatus;
  ErrorCode, Attempts: Integer;
  StopRequested: Boolean;
begin
  StopRequested := False;
  Manager := OpenSCManager(0, 0, 1);
  if Manager = 0 then
    RaiseException('Could not open Windows Service Control Manager: ' + SysErrorMessage(DLLGetLastError));
  try
    Service := OpenService(Manager, 'weftd', ServiceQueryStatus or ServiceStop);
    if Service = 0 then begin
      ErrorCode := DLLGetLastError;
      if ErrorCode = ErrorServiceDoesNotExist then
        Exit;
      RaiseException('Could not open the Weft service: ' + SysErrorMessage(ErrorCode));
    end;
    try
      for Attempts := 1 to 300 do begin
        if not QueryServiceStatus(Service, Status) then
          RaiseException('Could not query the Weft service: ' + SysErrorMessage(DLLGetLastError));
        if Status.CurrentState = ServiceStopped then
          Exit;
        if not StopRequested and (Status.CurrentState <> ServiceStopPending) and
           (Status.CurrentState <> ServiceStartPending) then begin
          if not ControlService(Service, 1, Status) then
            RaiseException('Could not stop the Weft service: ' + SysErrorMessage(DLLGetLastError));
          StopRequested := True;
          RestartPreviousService := True;
        end;
        Sleep(100);
      end;
      RaiseException('Timed out waiting for the Weft service to stop.');
    finally
      CloseServiceHandle(Service);
    end;
  finally
    CloseServiceHandle(Manager);
  end;
end;

function HasPreviousMsi: Boolean;
var
  Subkeys: TArrayOfString;
  Index: Integer;
  Key, Name, Publisher: String;
  Installer: Cardinal;
begin
  Result := False;
  if not RegGetSubkeyNames(HKLM, UninstallKey, Subkeys) then
    Exit;
  for Index := 0 to GetArrayLength(Subkeys) - 1 do begin
    Key := UninstallKey + '\' + Subkeys[Index];
    if RegQueryDWordValue(HKLM, Key, 'WindowsInstaller', Installer) and (Installer = 1) and
       RegQueryStringValue(HKLM, Key, 'DisplayName', Name) and (Name = 'Weft') and
       RegQueryStringValue(HKLM, Key, 'Publisher', Publisher) and (Publisher = 'Weft') then begin
      Result := True;
      Exit;
    end;
  end;
end;

procedure RemovePreviousMsi;
var
  ProductCode: String;
  MsiResult: Cardinal;
  ExitCode: Integer;
begin
  if not HasPreviousMsi then begin
    Log('No previous Weft MSI registration. Skipping Windows Installer.');
    Exit;
  end;
  if not FileExists(ExpandConstant('{sys}\msi.dll')) then
    RaiseException('The old Weft MSI is still installed. Remove it before installing this version.');
  repeat
    SetLength(ProductCode, 39);
    MsiResult := MsiEnumRelatedProducts(WeftUpgradeCode, 0, 0, ProductCode);
    if MsiResult = ErrorNoMoreItems then
      Exit;
    if MsiResult <> 0 then
      RaiseException('Could not check the previous Weft MSI: ' + SysErrorMessage(MsiResult));
    SetLength(ProductCode, 38);
    if not Exec(ExpandConstant('{sys}\msiexec.exe'), '/x ' + ProductCode + ' /qn /norestart',
      '', SW_HIDE, ewWaitUntilTerminated, ExitCode) then
      RaiseException('Could not launch the previous Weft MSI uninstaller: ' + SysErrorMessage(ExitCode));
    if (ExitCode = 3010) or (ExitCode = 1641) then
      RaiseException('Restart Windows to finish removing the old Weft MSI, then run Setup again.');
    if ExitCode <> 0 then
      RaiseException('Could not remove the previous Weft MSI. Windows Installer returned ' + IntToStr(ExitCode) + '.');
    Log('Removed the previous Weft MSI: ' + ProductCode);
  until False;
end;

procedure RunServiceCommand(Action: String);
var
  ExitCode: Integer;
begin
  if not ExecAndLogOutput(ExpandConstant('{app}\weftd.exe'), 'service ' + Action, '', SW_HIDE,
    ewWaitUntilTerminated, ExitCode, nil) then
    RaiseException('Could not start weftd.exe: ' + SysErrorMessage(ExitCode));
  if ExitCode <> 0 then
    RaiseException('Weft service ' + Action + ' failed with exit code ' + IntToStr(ExitCode) + '.');
end;

function PathEntry(Path, Directory: String): Integer;
begin
  Result := Pos(';' + Lowercase(Directory) + ';', ';' + Lowercase(Path) + ';');
end;

procedure AddToPath;
var
  Path, Directory: String;
begin
  Directory := ExpandConstant('{app}');
  Path := '';
  RegQueryStringValue(HKLM, EnvKey, 'Path', Path);
  if PathEntry(Path, Directory) <> 0 then
    Exit;
  if (Path <> '') and (Path[Length(Path)] <> ';') then
    Path := Path + ';';
  if not RegWriteStringValue(HKLM, SetupKey, 'AddedToPath', Directory) then
    RaiseException('Could not record the Weft PATH entry.');
  if not RegWriteExpandStringValue(HKLM, EnvKey, 'Path', Path + Directory) then
    RaiseException('Could not add Weft to the system PATH.');
end;

procedure RemoveFromPath;
var
  Path, Directory: String;
  Entry: Integer;
begin
  if RegQueryStringValue(HKLM, SetupKey, 'AddedToPath', Directory) and
     RegQueryStringValue(HKLM, EnvKey, 'Path', Path) then begin
    Entry := PathEntry(Path, Directory);
    if Entry > 0 then begin
      if Entry + Length(Directory) > Length(Path) then
        if Entry > 1 then
          Entry := Entry - 1;
      Delete(Path, Entry, Length(Directory) + 1);
      if not RegWriteExpandStringValue(HKLM, EnvKey, 'Path', Path) then
        RaiseException('Could not remove Weft from the system PATH.');
    end;
    RegDeleteValue(HKLM, SetupKey, 'AddedToPath');
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  try
    StopPreviousService;
  except
    Result := GetExceptionMessage;
  end;
end;

procedure CurStepChanged(Step: TSetupStep);
var
  Gui: String;
  ExitCode: Integer;
begin
  if Step = ssInstall then
    RemovePreviousMsi;
  if Step = ssPostInstall then begin
    RunServiceCommand('install');
    AddToPath;
    InstallationFinished := True;
  end;
  if (Step = ssDone) and InstallationFinished and LaunchWeft then begin
    Gui := ExpandConstant('{app}\weft-gui.exe');
    if not ExecAsOriginalUser(Gui, '', ExpandConstant('{app}'), SW_SHOWNORMAL, ewNoWait, ExitCode) then
      RaiseException('Could not open Weft: ' + SysErrorMessage(ExitCode));
    Log('Started Weft GUI: ' + Gui);
  end;
end;

function GetCustomSetupExitCode: Integer;
begin
  if InstallationFinished then
    Result := 0
  else
    Result := 1;
end;

procedure DeinitializeSetup;
var
  ExitCode: Integer;
begin
  if RestartPreviousService and not InstallationFinished then
    Exec(ExpandConstant('{sys}\sc.exe'), 'start weftd', '', SW_HIDE, ewWaitUntilTerminated, ExitCode);
end;

procedure CurUninstallStepChanged(Step: TUninstallStep);
begin
  if Step = usUninstall then begin
    RunServiceCommand('uninstall');
    RemoveFromPath;
  end;
end;
