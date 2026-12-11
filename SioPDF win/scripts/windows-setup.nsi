Unicode true
Name "SioPDF"
OutFile "${SETUP}"
InstallDir "$LOCALAPPDATA\Programs\SioPDF"
InstallDirRegKey HKCU "Software\Folio PDF" "InstallLocation"
RequestExecutionLevel user
SetCompressor /SOLID lzma
ShowInstDetails show

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "nsDialogs.nsh"
!include "x64.nsh"

!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Folio PDF"
!define MUI_ICON "${ICON}"
!define MUI_UNICON "${ICON}"
!define MUI_ABORTWARNING
!define MUI_DIRECTORYPAGE_TEXT_TOP "Choose a folder for SioPDF. Browse to a new or empty folder, or keep your existing SioPDF installation folder."
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_TEXT "Open SioPDF"
!define MUI_FINISHPAGE_RUN_FUNCTION LaunchFolio
!define MUI_FINISHPAGE_SHOWREADME
!define MUI_FINISHPAGE_SHOWREADME_TEXT "Show me how to pin SioPDF to the taskbar"
!define MUI_FINISHPAGE_SHOWREADME_NOTCHECKED
!define MUI_FINISHPAGE_SHOWREADME_FUNCTION ShowPinInstructions

VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "SioPDF"
VIAddVersionKey "FileDescription" "SioPDF Windows Setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "SioPDF"

Var DesktopCheckbox
Var DesktopState
Var Launched

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
Page custom ShortcutPage ShortcutPageLeave
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${IfNot} ${IsNativeAMD64}
  ${AndIfNot} ${IsNativeARM64}
    MessageBox MB_OK|MB_ICONSTOP "SioPDF x64 requires 64-bit Windows."
    Abort
  ${EndIf}
  SetShellVarContext current
  StrCpy $DesktopState ${BST_CHECKED}
  ReadRegStr $0 HKCU "Software\Folio PDF" "InstallLocation"
  ${If} $0 != ""
    ${If} ${FileExists} "$0\Uninstall SioPDF.exe"
    ${OrIf} ${FileExists} "$0\Uninstall Folio PDF.exe"
      ${IfNot} ${FileExists} "$DESKTOP\SioPDF.lnk"
      ${AndIfNot} ${FileExists} "$DESKTOP\Folio PDF.lnk"
        StrCpy $DesktopState ${BST_UNCHECKED}
      ${EndIf}
    ${EndIf}
  ${EndIf}
FunctionEnd

Function .onVerifyInstDir
  ReadRegStr $0 HKCU "Software\Folio PDF" "InstallLocation"
  ${If} $0 != ""
  ${AndIf} ${FileExists} "$0\Uninstall SioPDF.exe"
    ${If} $0 == $INSTDIR
      Return
    ${EndIf}
    Abort
  ${EndIf}
  ${If} $0 != ""
  ${AndIf} ${FileExists} "$0\Uninstall Folio PDF.exe"
    ${If} $0 == $INSTDIR
      Return
    ${EndIf}
    Abort
  ${EndIf}
  ClearErrors
  FindFirst $0 $1 "$INSTDIR\*"
  ${If} ${Errors}
    Return
  ${EndIf}
  ${DoWhile} $1 != ""
    ${If} $1 != "."
    ${AndIf} $1 != ".."
      FindClose $0
      Abort
    ${EndIf}
    FindNext $0 $1
    ${If} ${Errors}
      ${ExitDo}
    ${EndIf}
  ${Loop}
  FindClose $0
FunctionEnd

Function ShortcutPage
  !insertmacro MUI_HEADER_TEXT "Shortcuts" "Choose how you want to find SioPDF after installation."
  nsDialogs::Create 1018
  Pop $0
  ${If} $0 == error
    Abort
  ${EndIf}
  ${NSD_CreateLabel} 0 0 100% 22u "Setup adds SioPDF to the Start menu."
  Pop $0
  ${NSD_CreateCheckbox} 0 32u 100% 12u "Create a desktop shortcut"
  Pop $DesktopCheckbox
  ${NSD_SetState} $DesktopCheckbox $DesktopState
  nsDialogs::Show
FunctionEnd

Function ShortcutPageLeave
  ${NSD_GetState} $DesktopCheckbox $DesktopState
FunctionEnd

Function LaunchFolio
  ${If} $Launched != "yes"
    SetOutPath "$INSTDIR"
    ExecShell "open" "$INSTDIR\SioPDF.exe"
    StrCpy $Launched "yes"
  ${EndIf}
FunctionEnd

Function ShowPinInstructions
  Call LaunchFolio
  MessageBox MB_OK|MB_ICONINFORMATION "When SioPDF appears on the Windows taskbar, right-click its icon and choose Pin to taskbar."
FunctionEnd

Section "Install"
  Call .onVerifyInstDir
  ${If} ${FileExists} "$INSTDIR\SioPDF.exe"
    ClearErrors
    FileOpen $0 "$INSTDIR\SioPDF.exe" a
    ${If} ${Errors}
      MessageBox MB_OK|MB_ICONEXCLAMATION "Close SioPDF, then run Setup again."
      Abort
    ${EndIf}
    FileClose $0
  ${EndIf}
  ReadRegStr $0 HKCU "Software\Folio PDF" "InstallLocation"
  ${If} $0 == $INSTDIR
  ${AndIf} ${FileExists} "$INSTDIR\Uninstall Folio PDF.exe"
  ${AndIf} ${FileExists} "$INSTDIR\Folio PDF.exe"
    ClearErrors
    FileOpen $0 "$INSTDIR\Folio PDF.exe" a
    ${If} ${Errors}
      MessageBox MB_OK|MB_ICONEXCLAMATION "Close Folio PDF, then run Setup again."
      Abort
    ${EndIf}
    FileClose $0
  ${EndIf}
  ClearErrors
  SetOutPath "$INSTDIR"
  File /r "${PAYLOAD}/*"
  ${If} ${Errors}
    MessageBox MB_OK|MB_ICONEXCLAMATION "Setup could not write all files. Close SioPDF and choose an installation folder you can write to."
    Abort
  ${EndIf}
  ClearErrors
  WriteUninstaller "$INSTDIR\Uninstall SioPDF.exe"
  ${If} ${Errors}
    MessageBox MB_OK|MB_ICONEXCLAMATION "Setup could not create the uninstaller in the destination folder."
    Abort
  ${EndIf}
  ReadRegStr $0 HKCU "Software\Folio PDF" "InstallLocation"
  ${If} $0 == $INSTDIR
  ${AndIf} ${FileExists} "$INSTDIR\Uninstall Folio PDF.exe"
    Delete "$INSTDIR\Folio PDF.exe"
    Delete "$INSTDIR\Uninstall Folio PDF.exe"
    Delete "$SMPROGRAMS\Folio PDF.lnk"
    Delete "$DESKTOP\Folio PDF.lnk"
  ${EndIf}
  CreateShortcut "$SMPROGRAMS\SioPDF.lnk" "$INSTDIR\SioPDF.exe"
  ${If} $DesktopState == ${BST_CHECKED}
    CreateShortcut "$DESKTOP\SioPDF.lnk" "$INSTDIR\SioPDF.exe"
  ${Else}
    Delete "$DESKTOP\SioPDF.lnk"
  ${EndIf}
  WriteRegStr HKCU "Software\Folio PDF" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "SioPDF"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "SioPDF"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\SioPDF.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\Uninstall SioPDF.exe"'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  SetShellVarContext current
  ${If} ${FileExists} "$INSTDIR\SioPDF.exe"
    ClearErrors
    FileOpen $0 "$INSTDIR\SioPDF.exe" a
    ${If} ${Errors}
      MessageBox MB_OK|MB_ICONEXCLAMATION "Close SioPDF, then run the uninstaller again."
      Abort
    ${EndIf}
    FileClose $0
  ${EndIf}
  SetOutPath "$TEMP"
  !include "${REMOVE_FILES}"
  Delete "$INSTDIR\Uninstall SioPDF.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\SioPDF.lnk"
  Delete "$DESKTOP\SioPDF.lnk"
  DeleteRegKey HKCU "${UNINSTALL_KEY}"
  DeleteRegKey HKCU "Software\Folio PDF"
SectionEnd
