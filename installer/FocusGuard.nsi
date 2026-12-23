; FocusGuard installer (NSIS). Builds a Windows setup .exe on Linux:
;   makensis -DVERSION=1.0.0 -DOUTDIR=<folder> installer/FocusGuard.nsi
; The installer only copies the app files and makes a Start Menu shortcut.
; It does NOT turn on any blocking. Blocking starts only when the user presses "Start lock".

!ifndef VERSION
  !define VERSION "1.0.0"
!endif
!ifndef OUTDIR
  !define OUTDIR "."
!endif
; SRC: folder with the files to install. build.sh makes a copy for the test build.
!ifndef SRC
  !define SRC ".."
!endif
; TESTBUILD: defined only for the test build (adds the test-only switch and a TEST name).
!ifdef TESTBUILD
  !define TAG "-TEST"
  !define TAGTEXT " (TEST BUILD)"
!else
  !define TAG ""
  !define TAGTEXT ""
!endif

!define APPNAME "FocusGuard"
!define PUBLISHER "Priyamx"
!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\FocusGuard"

Unicode true
Name "${APPNAME} ${VERSION}${TAGTEXT}"
OutFile "${OUTDIR}\FocusGuard-Setup-${VERSION}${TAG}.exe"
; Per-user install: no admin rights needed for the installer itself.
; The control panel asks for admin rights when it is opened (FocusGuard.bat does that).
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\${APPNAME}"
InstallDirRegKey HKCU "${UNINST_KEY}" "InstallLocation"
BrandingText "${APPNAME} ${VERSION}"
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "${APPNAME}"
VIAddVersionKey "FileDescription" "${APPNAME} setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "CompanyName" "${PUBLISHER}"
VIAddVersionKey "LegalCopyright" "Personal use"

!include "MUI2.nsh"
!include "WinVer.nsh"

!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "Install ${APPNAME} ${VERSION}"
!define MUI_WELCOMEPAGE_TEXT "This installs the ${APPNAME} files and a Start Menu shortcut.$\r$\n$\r$\nInstalling does NOT block anything yet. Blocking starts only when you open ${APPNAME} and press Start lock.$\r$\n$\r$\nRead the README first. Choose a lock type carefully: a date lock or a time delay cannot be removed early."
!define MUI_FINISHPAGE_RUN "$INSTDIR\FocusGuard.bat"
!define MUI_FINISHPAGE_RUN_TEXT "Open FocusGuard now (it asks for admin rights)"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${IfNot} ${AtLeastWin10}
    MessageBox MB_OK|MB_ICONSTOP "FocusGuard needs Windows 10 or Windows 11."
    Abort
  ${EndIf}
FunctionEnd

Section "FocusGuard" SecMain
  SetOutPath "$INSTDIR"
  File "${SRC}\FocusGuard.ps1"
  File "${SRC}\FocusGuard.bat"
  File "${SRC}\blocklist.txt"
  File "${SRC}\README.txt"

  WriteUninstaller "$INSTDIR\Uninstall-FocusGuard-Setup.exe"

  ; A signed release: the update package goes to ProgramData\FocusGuard\update. The guard checks the
  ; signature and applies it in place (no reinstall, lock settings kept).
  !if /FileExists "${SRC}\FocusGuard.sig"
    CreateDirectory "$COMMONAPPDATA\FocusGuard\update"
    SetOutPath "$COMMONAPPDATA\FocusGuard\update"
    File "${SRC}\FocusGuard.ps1"
    File "${SRC}\FocusGuard.sig"
    SetOutPath "$INSTDIR"
  !endif

  CreateDirectory "$SMPROGRAMS\${APPNAME}"
  CreateShortCut "$SMPROGRAMS\${APPNAME}\${APPNAME}.lnk" "$INSTDIR\FocusGuard.bat" "" "" 0 SW_SHOWNORMAL "" "Open FocusGuard"
  CreateShortCut "$SMPROGRAMS\${APPNAME}\README.lnk" "$INSTDIR\README.txt"
  CreateShortCut "$SMPROGRAMS\${APPNAME}\Uninstall setup files.lnk" "$INSTDIR\Uninstall-FocusGuard-Setup.exe"

  WriteRegStr HKCU "${UNINST_KEY}" "DisplayName" "${APPNAME} ${VERSION}${TAGTEXT}"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINST_KEY}" "Publisher" "${PUBLISHER}"
  WriteRegStr HKCU "${UNINST_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "UninstallString" "$\"$INSTDIR\Uninstall-FocusGuard-Setup.exe$\""
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  ; Removes only these setup files. A running lock is NOT removed by this:
  ; a lock can only be ended from inside FocusGuard, when its date or wait allows it.
  Delete "$SMPROGRAMS\${APPNAME}\${APPNAME}.lnk"
  Delete "$SMPROGRAMS\${APPNAME}\README.lnk"
  Delete "$SMPROGRAMS\${APPNAME}\Uninstall setup files.lnk"
  RMDir "$SMPROGRAMS\${APPNAME}"

  Delete "$INSTDIR\FocusGuard.ps1"
  Delete "$INSTDIR\FocusGuard.bat"
  Delete "$INSTDIR\blocklist.txt"
  Delete "$INSTDIR\README.txt"
  Delete "$INSTDIR\Uninstall-FocusGuard-Setup.exe"
  RMDir "$INSTDIR"

  DeleteRegKey HKCU "${UNINST_KEY}"
SectionEnd
