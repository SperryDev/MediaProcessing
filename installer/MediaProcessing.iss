; MediaProcessing installer (Inno Setup 6). Built by scripts/build-installer.ps1 from artifacts/package.
; Per-user install: no elevation and no HKLM or HKCU writes from the script. Inno records its own uninstall entry for the user.

#ifndef AppVersion
#define AppVersion "1.0.0"
#endif

[Setup]
AppId={{6B1D4E2A-3C8F-4A7B-9E05-2F7C1A9D8E40}
AppName=MediaProcessing
AppVersion={#AppVersion}
AppPublisher=SperryDev
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DefaultDirName={localappdata}\Programs\MediaProcessing
DisableProgramGroupPage=yes
DisableDirPage=yes
UninstallDisplayName=MediaProcessing {#AppVersion}
OutputDir=..\artifacts\installer
OutputBaseFilename=MediaProcessing-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes

[Files]
Source: "..\artifacts\package\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Code]
// The install downloads the detection models and builds the art and scene models into %LOCALAPPDATA%\MediaProcessing\models.
// It runs after the files are copied, in the console so that its progress shows.
procedure CurStepChanged(CurStep: TSetupStep);
var
  ResultCode: Integer;
begin
  if CurStep = ssPostInstall then
  begin
    WizardForm.StatusLabel.Caption := 'Downloading and building models...';
    if not Exec(ExpandConstant('{app}\MediaProcessing.Cli.exe'), 'install', '', SW_SHOW, ewWaitUntilTerminated, ResultCode) or (ResultCode <> 0) then
      MsgBox('The models could not be installed (exit code ' + IntToStr(ResultCode) + '). Run "MediaProcessing.Cli install" from the install folder.', mbError, MB_OK);
  end;
end;
