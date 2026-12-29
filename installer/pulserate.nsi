; PulseRate NSIS installer (per-user install, no admin required).
; Build from the repo root:  makensis /DAPP_VERSION=0.1.0 installer\pulserate.nsi
; Or use installer\build-installer.ps1 which reads the version from package.blood.

Unicode true

!include "MUI2.nsh"
!include "FileFunc.nsh"
!include "LogicLib.nsh"

!define APP_NAME "PulseRate"
!define APP_EXE "pulserate-ui.exe"
!define APP_PUBLISHER "Mike Coville"
!define APP_URL "https://github.com/mcoville/pulserate"
!define APP_REGKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\PulseRate"
!define APP_UNINST_KEY "Software\PulseRate"

!ifndef APP_VERSION
    !define APP_VERSION "0.1.0"
!endif

Name "${APP_NAME} ${APP_VERSION}"
Caption "${APP_NAME} ${APP_VERSION} Setup"
OutFile "..\dist\PulseRate-Setup-${APP_VERSION}.exe"
InstallDir "$LOCALAPPDATA\Programs\PulseRate"
InstallDirRegKey HKCU "${APP_UNINST_KEY}" "InstallDir"
RequestExecutionLevel user
SetCompressor /SOLID lzma
SetCompressorDictSize 32
ShowInstDetails show
ShowUninstDetails show
BrandingText "${APP_NAME} ${APP_VERSION} - LLM token-speed monitor"

VIProductVersion "${APP_VERSION}.0"
VIAddVersionKey /LANG=1033 "ProductName" "${APP_NAME}"
VIAddVersionKey /LANG=1033 "ProductVersion" "${APP_VERSION}"
VIAddVersionKey /LANG=1033 "FileVersion" "${APP_VERSION}"
VIAddVersionKey /LANG=1033 "FileDescription" "${APP_NAME} Setup"
VIAddVersionKey /LANG=1033 "CompanyName" "${APP_PUBLISHER}"
VIAddVersionKey /LANG=1033 "LegalCopyright" "MIT License - Copyright (c) 2026 ${APP_PUBLISHER}"
VIAddVersionKey /LANG=1033 "OriginalFilename" "PulseRate-Setup-${APP_VERSION}.exe"

; ---------- Modern UI 2 branding ----------
!define MUI_ABORTWARNING
!define MUI_ICON "assets\pulserate.ico"
!define MUI_UNICON "assets\pulserate.ico"
!define MUI_HEADERIMAGE
!define MUI_HEADERIMAGE_BITMAP "assets\header.bmp"
!define MUI_HEADERIMAGE_RIGHT
!define MUI_WELCOMEFINISHPAGE_BITMAP "assets\welcome.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP "assets\welcome.bmp"

!define MUI_WELCOMEPAGE_TITLE "Welcome to the ${APP_NAME} Setup Wizard"
!define MUI_WELCOMEPAGE_TEXT "This wizard will install ${APP_NAME} ${APP_VERSION} on your computer.$\r$\n$\r$\n${APP_NAME} is a local LLM token-speed monitor styled as a medical monitor. It installs for the current user only (no administrator rights needed) and can be removed at any time from Add or Remove Programs.$\r$\n$\r$\nClick Next to continue."

!define MUI_FINISHPAGE_TITLE "${APP_NAME} is installed"
!define MUI_FINISHPAGE_TEXT "${APP_NAME} ${APP_VERSION} has been installed.$\r$\n$\r$\nRun history and exports are stored in %LOCALAPPDATA%\PulseRate.$\r$\n$\r$\nClick Finish to close this wizard."
!define MUI_FINISHPAGE_RUN "$INSTDIR\${APP_EXE}"
!define MUI_FINISHPAGE_RUN_TEXT "Launch ${APP_NAME} now"
!define MUI_FINISHPAGE_NOREBOOTSUPPORT

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_LICENSE "..\LICENSE"
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_UNPAGE_FINISH

!insertmacro MUI_LANGUAGE "English"

; ---------- Installer sections ----------
Section "PulseRate (required)" SecCore
    SectionIn RO
    SetOutPath "$INSTDIR"
    SetOverwrite on

    File "..\pulserate-ui.exe"
    File "..\LICENSE"
    File "..\README.md"
    File "assets\pulserate.ico"
    WriteUninstaller "$INSTDIR\uninstall.exe"

    ; Install location marker for upgrades / directory page
    WriteRegStr HKCU "${APP_UNINST_KEY}" "InstallDir" "$INSTDIR"

    ; Start Menu shortcuts
    CreateDirectory "$SMPROGRAMS\${APP_NAME}"
    CreateShortcut "$SMPROGRAMS\${APP_NAME}\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\pulserate.ico" 0
    CreateShortcut "$SMPROGRAMS\${APP_NAME}\Uninstall ${APP_NAME}.lnk" "$INSTDIR\uninstall.exe" "" "$INSTDIR\pulserate.ico" 0

    ; App Paths (lets "pulserate-ui" resolve from Run / shell)
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\App Paths\${APP_EXE}" "" "$INSTDIR\${APP_EXE}"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\App Paths\${APP_EXE}" "Path" "$INSTDIR"

    ; Add/Remove Programs entry (per-user)
    ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
    WriteRegStr HKCU "${APP_REGKEY}" "DisplayName" "${APP_NAME}"
    WriteRegStr HKCU "${APP_REGKEY}" "DisplayVersion" "${APP_VERSION}"
    WriteRegStr HKCU "${APP_REGKEY}" "Publisher" "${APP_PUBLISHER}"
    WriteRegStr HKCU "${APP_REGKEY}" "URLInfoAbout" "${APP_URL}"
    WriteRegStr HKCU "${APP_REGKEY}" "DisplayIcon" "$INSTDIR\pulserate.ico"
    WriteRegStr HKCU "${APP_REGKEY}" "InstallLocation" "$INSTDIR"
    WriteRegStr HKCU "${APP_REGKEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
    WriteRegStr HKCU "${APP_REGKEY}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
    WriteRegDWORD HKCU "${APP_REGKEY}" "EstimatedSize" $0
    WriteRegDWORD HKCU "${APP_REGKEY}" "NoModify" 1
    WriteRegDWORD HKCU "${APP_REGKEY}" "NoRepair" 1
SectionEnd

Section "Desktop shortcut" SecDesktop
    CreateShortcut "$DESKTOP\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\pulserate.ico" 0
SectionEnd

LangString DESC_SecCore ${LANG_ENGLISH} "PulseRate application, license, Start Menu shortcuts, and uninstaller."
LangString DESC_SecDesktop ${LANG_ENGLISH} "Create a PulseRate shortcut on the desktop."

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
    !insertmacro MUI_DESCRIPTION_TEXT ${SecCore} $(DESC_SecCore)
    !insertmacro MUI_DESCRIPTION_TEXT ${SecDesktop} $(DESC_SecDesktop)
!insertmacro MUI_FUNCTION_DESCRIPTION_END

; ---------- Uninstaller ----------
Section "Uninstall"
    Delete "$DESKTOP\${APP_NAME}.lnk"
    Delete "$SMPROGRAMS\${APP_NAME}\${APP_NAME}.lnk"
    Delete "$SMPROGRAMS\${APP_NAME}\Uninstall ${APP_NAME}.lnk"
    RMDir "$SMPROGRAMS\${APP_NAME}"

    DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\App Paths\${APP_EXE}"
    DeleteRegKey HKCU "${APP_REGKEY}"
    DeleteRegKey HKCU "${APP_UNINST_KEY}"

    Delete "$INSTDIR\${APP_EXE}"
    Delete "$INSTDIR\LICENSE"
    Delete "$INSTDIR\README.md"
    Delete "$INSTDIR\pulserate.ico"
    Delete "$INSTDIR\uninstall.exe"
    RMDir "$INSTDIR"

    IfSilent skip_note
    MessageBox MB_OK|MB_ICONINFORMATION "${APP_NAME} has been removed.$\r$\n$\r$\nYour run history and exports in %LOCALAPPDATA%\PulseRate were left untouched." IDOK skip_note
    skip_note:
SectionEnd
