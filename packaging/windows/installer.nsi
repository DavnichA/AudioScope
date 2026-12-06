Unicode True
!ifndef APP_BINARY
!define APP_BINARY "..\..\target\release\audioscope.exe"
!endif
!include "MUI2.nsh"
Name "AudioScope"
OutFile "..\..\dist\AudioScope-0.3.2-Windows-x64-Setup.exe"
InstallDir "$LOCALAPPDATA\Programs\AudioScope"
RequestExecutionLevel user
VIProductVersion "0.3.2.0"
VIAddVersionKey "ProductName" "AudioScope"
VIAddVersionKey "FileDescription" "AudioScope installer"
VIAddVersionKey "FileVersion" "0.3.2"
VIAddVersionKey "LegalCopyright" "AudioScope"
Icon "..\..\assets\AudioScope.ico"
UninstallIcon "..\..\assets\AudioScope.ico"
!define MUI_ABORTWARNING
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_LANGUAGE "Russian"
!insertmacro MUI_LANGUAGE "Ukrainian"
Function .onInit
!insertmacro MUI_LANGDLL_DISPLAY
FunctionEnd
Section "AudioScope"
SetOutPath "$INSTDIR"
File "${APP_BINARY}"
File "..\..\assets\AudioScope.ico"
WriteUninstaller "$INSTDIR\Uninstall.exe"
CreateShortcut "$SMPROGRAMS\AudioScope.lnk" "$INSTDIR\audioscope.exe" "" "$INSTDIR\AudioScope.ico"
CreateShortcut "$DESKTOP\AudioScope.lnk" "$INSTDIR\audioscope.exe" "" "$INSTDIR\AudioScope.ico"
WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AudioScope" "DisplayName" "AudioScope"
WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AudioScope" "DisplayVersion" "0.3.2"
WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AudioScope" "UninstallString" '"$INSTDIR\Uninstall.exe"'
SectionEnd
Section "Uninstall"
Delete "$DESKTOP\AudioScope.lnk"
Delete "$SMPROGRAMS\AudioScope.lnk"
Delete "$INSTDIR\audioscope.exe"
Delete "$INSTDIR\AudioScope.ico"
Delete "$INSTDIR\Uninstall.exe"
RMDir "$INSTDIR"
DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\AudioScope"
SectionEnd
