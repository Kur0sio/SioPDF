Unicode true
Name "SioPDF Updater Repair"
OutFile "${OUTPUT}"
RequestExecutionLevel user
SetCompressor /SOLID lzma
SilentInstall normal
Icon "${ICON}"

VIProductVersion "1.3.2.0"
VIAddVersionKey "ProductName" "SioPDF Updater Repair"
VIAddVersionKey "FileDescription" "SioPDF Updater Repair"
VIAddVersionKey "FileVersion" "1.3.2"
VIAddVersionKey "LegalCopyright" "SioPDF"

!include "LogicLib.nsh"
!include "x64.nsh"

Section
    ${IfNot} ${IsNativeAMD64}
    ${AndIfNot} ${IsNativeARM64}
        MessageBox MB_OK|MB_ICONSTOP "SioPDF x64 requires 64-bit Windows." /SD IDOK
        SetErrorLevel 1
        Abort
    ${EndIf}
    ReadEnvStr $INSTDIR "SIOPDF_REPAIR_INSTALL_DIR"
    ${If} $INSTDIR == ""
        ReadRegStr $INSTDIR HKCU "Software\Folio PDF" "InstallLocation"
    ${EndIf}
    ${If} $INSTDIR == ""
        StrCpy $INSTDIR "$LOCALAPPDATA\Programs\SioPDF"
    ${EndIf}
    StrCpy $1 "$INSTDIR\SioPDF.exe"
    ${IfNot} ${FileExists} "$1"
        StrCpy $1 "$INSTDIR\Folio PDF.exe"
    ${EndIf}
    ${IfNot} ${FileExists} "$1"
    ${OrIfNot} ${FileExists} "$INSTDIR\resources\app.asar"
        MessageBox MB_OK|MB_ICONSTOP "Could not find an existing SioPDF installation in $INSTDIR." /SD IDOK
        SetErrorLevel 1
        Abort
    ${EndIf}

    InitPluginsDir
    SetOutPath "$PLUGINSDIR"
    File /oname=SioPDF-Windows-x64.asar "${ARCHIVE}"
    File /oname=repair.ps1 "windows-updater-repair.ps1"
    System::Call 'Kernel32::SetEnvironmentVariableW(w "SIOPDF_REPAIR_PAYLOAD", w "$PLUGINSDIR\SioPDF-Windows-x64.asar") i .r0'
    ${If} $0 == 0
        SetErrorLevel 1
        Abort
    ${EndIf}
    System::Call 'Kernel32::SetEnvironmentVariableW(w "SIOPDF_REPAIR_TARGET", w "$INSTDIR\resources\app.asar") i .r0'
    ${If} $0 == 0
        SetErrorLevel 1
        Abort
    ${EndIf}

    System::Call 'Kernel32::SetEnvironmentVariableW(w "SIOPDF_REPAIR_SHA256", w "${ARCHIVE_SHA256}") i .r0'
    ${If} $0 == 0
        SetErrorLevel 1
        Abort
    ${EndIf}

    # Keep the launcher below NSIS's string limit by embedding the script as a file.
    nsExec::ExecToStack `"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -Command "& ([ScriptBlock]::Create([IO.File]::ReadAllText([IO.Path]::Combine([IO.Path]::GetDirectoryName($$env:SIOPDF_REPAIR_PAYLOAD), 'repair.ps1'))))"`
    Pop $0
    Pop $2
    ${If} $0 == 2
        MessageBox MB_OK|MB_ICONSTOP "Save your work, close SioPDF, and run this repair again." /SD IDOK
    ${ElseIf} $0 == 3
        MessageBox MB_OK|MB_ICONSTOP "This copy of SioPDF does not match the supported public versions 1.2.0 through 1.3.2." /SD IDOK
    ${ElseIf} $0 == 4
        MessageBox MB_OK|MB_ICONSTOP "The repair archive failed checksum verification." /SD IDOK
    ${ElseIf} $0 != 0
        MessageBox MB_OK|MB_ICONSTOP "Could not repair SioPDF. $2" /SD IDOK
    ${EndIf}
    ${If} $0 != 0
        SetErrorLevel 1
        Abort
    ${EndIf}
    IfSilent done
    MessageBox MB_YESNO|MB_ICONINFORMATION "The SioPDF 1.3.2 updater is ready. Open SioPDF now?" IDNO done
    SetOutPath "$INSTDIR"
    ExecShell "open" "$1"
done:
SectionEnd
