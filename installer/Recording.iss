; Per-user installer. Notes stay in Documents\PureNote (or legacy Documents\Recording) and are not removed on uninstall.

#include "..\release\version.iss"
#ifndef BuildDir
  #define BuildDir "..\app\build\windows\x64\runner\Release"
#endif
#ifndef PublishDir
  #define PublishDir "..\dist\codex-" + AppVersion + "-build" + Str(AppBuild)
#endif

[Setup]
AppId={{B7E1C4A2-9F3D-4C6E-8A1B-2D5E6F708192}
AppName=PureNote
AppVersion={#AppVersion}
VersionInfoVersion={#AppVersion}.{#AppBuild}
AppPublisher=PureNote
DefaultDirName={localappdata}\Programs\PureNote
DefaultGroupName=PureNote
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir={#PublishDir}
OutputBaseFilename=PureNote-windows-setup
SetupIconFile=..\app\windows\runner\resources\app_icon.ico
Compression=lzma2/ultra64
LZMADictionarySize=65536
LZMANumFastBytes=273
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\PureNote.exe
; The complete payload is installed on every upgrade. An appended log can
; contain the pre-move directory and remove the user's junction on uninstall.
UninstallLogMode=overwrite
SetupLogging=yes

[Files]
Source: "{#BuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\PureNote"; Filename: "{app}\PureNote.exe"
Name: "{autodesktop}\PureNote"; Filename: "{app}\PureNote.exe"

[Run]
Filename: "{app}\PureNote.exe"; Description: "Open PureNote"; Flags: nowait postinstall skipifsilent

[Code]
const
  FILE_FLAG_BACKUP_SEMANTICS = $02000000;
  FILE_FLAG_OPEN_REPARSE_POINT = $00200000;
  FSCTL_GET_REPARSE_POINT = $000900A8;
  IO_REPARSE_TAG_MOUNT_POINT = $A0000003;

type
#if VER < 0x07000000
  NativeUInt = Cardinal;
#endif
  TMountPoint = record
    Tag: DWORD;
    DataLength, Reserved: Word;
    NameOffset, NameLength, DisplayOffset, DisplayLength: Word;
    PathBuffer: array[0..8183] of Word;
  end;

function OpenDirectory(Name: String; Access, Share: DWORD; Security: NativeUInt;
  Disposition, Flags: DWORD; Template: THandle): THandle;
  external 'CreateFileW@kernel32.dll stdcall';
function ReadLink(Handle: THandle; Code: DWORD; Input: NativeUInt; InputBytes: DWORD;
  var Data: TMountPoint; Capacity: DWORD; var Bytes: DWORD; Overlapped: NativeUInt): Boolean;
  external 'DeviceIoControl@kernel32.dll stdcall';
function CloseDirectory(Handle: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';
function DriveType(Root: String): DWORD;
  external 'GetDriveTypeW@kernel32.dll stdcall';

function ExistingDirectory(const Dir: String): String;
var
  H: THandle;
  Data: TMountPoint;
  Bytes: DWORD;
  I: Integer;
  Target: String;
begin
  Result := Dir;
  { Read the junction itself. Only consider local drive paths, never volume
    mounts, symbolic links, remote names or arbitrary reparse point types. }
  H := OpenDirectory(Dir, 0, 7, 0, 3,
    FILE_FLAG_BACKUP_SEMANTICS or FILE_FLAG_OPEN_REPARSE_POINT, 0);
  if H = THandle(-1) then Exit;
  try
    if not ReadLink(H, FSCTL_GET_REPARSE_POINT, 0, 0, Data, 16384, Bytes, 0) then Exit;
  finally
    CloseDirectory(H);
  end;
  if (Bytes < 16) or (Bytes > 16384) or (Data.DataLength + 8 <> Bytes) or
     (Data.Tag <> IO_REPARSE_TAG_MOUNT_POINT) or
     (Data.NameOffset mod 2 <> 0) or (Data.NameLength mod 2 <> 0) or
     (16 + Data.NameOffset + Data.NameLength > Bytes) then Exit;
  SetLength(Target, Data.NameLength div 2);
  for I := 1 to Length(Target) do
    Target[I] := Chr(Data.PathBuffer[Data.NameOffset div 2 + I - 1]);
  if (Copy(Target, 1, 4) <> '\??\') or (Pos(#0, Target) <> 0) then Exit;
  Delete(Target, 1, 4);
  if Length(Target) <= 3 then Exit;
  if (Pos(Uppercase(Target[1]), 'ABCDEFGHIJKLMNOPQRSTUVWXYZ') = 0) or
     (Copy(Target, 2, 2) <> ':\') or
     (DriveType(Copy(Target, 1, 3)) <> 3) then Exit;
  Result := Target;
end;

procedure InitializeWizard;
var
  Selected, Physical: String;
begin
  Selected := WizardDirValue;
  Physical := ExistingDirectory(Selected);
  if (CompareText(Selected, Physical) <> 0) and
     (FileExists(AddBackslash(Physical) + 'PureNote.exe') or
      FileExists(AddBackslash(Physical) + 'recording.exe')) and
     FileExists(AddBackslash(Physical) + 'unins000.exe') and
     FileExists(AddBackslash(Physical) + 'unins000.dat') then begin
    Log('PureNote: using the existing physical installation directory');
    WizardForm.DirEdit.Text := Physical;
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  LegacyExe, NewExe: String;
begin
  if CurStep = ssPostInstall then begin
    NewExe := ExpandConstant('{app}\PureNote.exe');
    LegacyExe := ExpandConstant('{app}\recording.exe');
    if FileExists(NewExe) and FileExists(LegacyExe) then begin
      if DeleteFile(LegacyExe) then
        Log('PureNote: removed legacy recording.exe binary after in-place upgrade')
      else
        Log('PureNote: legacy recording.exe could not be removed immediately');
    end;
  end;
end;
