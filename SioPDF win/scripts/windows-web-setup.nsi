Unicode true
Name "SioPDF Web Setup"
OutFile "${SETUP}"
RequestExecutionLevel user
SetCompressor /SOLID lzma
ShowInstDetails show

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "x64.nsh"

!define MUI_ICON "${ICON}"
!define MUI_WELCOMEPAGE_TITLE "SioPDF Web Setup"
!define MUI_WELCOMEPAGE_TEXT "Setup will download the verified SioPDF ${VERSION} installer from GitHub, then open the installation wizard. Internet access is required."

VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "SioPDF"
VIAddVersionKey "FileDescription" "SioPDF Windows Web Setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "SioPDF"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
    ${IfNot} ${IsNativeAMD64}
    ${AndIfNot} ${IsNativeARM64}
        MessageBox MB_OK|MB_ICONSTOP "SioPDF x64 requires 64-bit Windows."
        SetErrorLevel 1
        Abort
    ${EndIf}
FunctionEnd

Section "Download and run SioPDF Setup"
    InitPluginsDir
    SetOutPath "$PLUGINSDIR"
    System::Call 'Kernel32::SetEnvironmentVariableW(w "SIOPDF_WEB_SETUP_DIRECTORY", w "$PLUGINSDIR") i .r0'
    ${If} $0 == 0
        MessageBox MB_OK|MB_ICONSTOP "Could not prepare the temporary download folder."
        SetErrorLevel 1
        Abort
    ${EndIf}
    DetailPrint "Downloading SioPDF ${VERSION} from GitHub (${DOWNLOAD_MB} MB)..."
    nsExec::ExecToLog `"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -Command "$$ErrorActionPreference = 'Stop'; [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; $$file = Join-Path $$env:SIOPDF_WEB_SETUP_DIRECTORY 'SioPDF-Windows-x64-Setup.exe'; try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 600 -Uri 'https://github.com/Kur0sio/FolioPDF/releases/download/v${VERSION}/SioPDF-Windows-x64-Setup.exe' -OutFile $$file; if ((Get-FileHash -LiteralPath $$file -Algorithm SHA256).Hash -ne '${SHA256}') { exit 2 }; exit 0 } catch { exit 1 }"`
    Pop $0
    ${If} $0 == 2
        MessageBox MB_OK|MB_ICONSTOP "The downloaded setup did not match this release. Download a fresh copy of the web installer from the SioPDF release page."
        SetErrorLevel 2
        Abort
    ${ElseIf} $0 != 0
        MessageBox MB_OK|MB_ICONSTOP "Could not download SioPDF Setup. Check your internet connection and that the full Setup EXE is available on GitHub."
        SetErrorLevel 1
        Abort
    ${EndIf}

    DetailPrint "Download verified. Opening the installation wizard..."
    ClearErrors
    ExecWait '"$PLUGINSDIR\SioPDF-Windows-x64-Setup.exe"' $0
    ${If} ${Errors}
        MessageBox MB_OK|MB_ICONSTOP "Could not open the verified SioPDF installer. Download the full Setup EXE from GitHub."
        SetErrorLevel 1
        Abort
    ${EndIf}
    SetErrorLevel $0
    ${If} $0 != 0
        Abort
    ${EndIf}
SectionEnd
