@echo off
rem Tries an update on this PC: installs a GelScribe 0.9.9, which finds the latest release on GitHub. With /local it is offered
rem dist\GelScribe-Setup.exe instead, before anything is published. See build\try_update.py. It replaces the installed GelScribe.
setlocal
set "PYTHONNOUSERSITE=1"
set "PYTHONUTF8=1"
pushd "%~dp0" || exit /b 1
if not exist "build\python\tools\python.exe" goto nobuild
"build\python\tools\python.exe" "build\try_update.py" %*
popd
pause
exit /b 0

:nobuild
echo Run build-exe.bat first. It gets the Python this needs.
popd
pause
exit /b 1
