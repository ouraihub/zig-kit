@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "clean_mode=%~1"
if not defined clean_mode set "clean_mode=full"
if not "%~2"=="" goto usage
if /i "%clean_mode%"=="none" exit /b 0
if /i not "%clean_mode%"=="light" if /i not "%clean_mode%"=="full" goto usage
pushd "%~dp0.." || goto fail

rem The sibling Desk release uses .zig-cache\curl as a dependency, not a compiler cache.
call :check_directory ".zig-cache" || goto fail_root
for %%D in (c h o tmp z) do (
    call :remove_cache ".zig-cache\%%D" || goto fail_root
)
if /i "%clean_mode%"=="full" (
    call :check_directory "zig-out" || goto fail_root
    call :check_directory "zig-out\acceptance-release" || goto fail_root
    call :remove_outputs "zig-out\bin" || goto fail_root
    call :remove_outputs "zig-out\acceptance-release\bin" || goto fail_root
)
echo Cleanup complete. dist, screenshots, and transport dependencies were kept.
popd
if /i not "%CI%"=="true" pause
exit /b 0

:check_directory
set "attributes="
for %%I in ("%~1") do set "attributes=%%~aI"
if not defined attributes exit /b 0
if /i "%attributes:l=%"=="%attributes%" exit /b 0
echo ERROR: Cleanup will not traverse the reparse point "%~1". 1>&2
exit /b 1

:remove_cache
call :check_directory "%~1" || exit /b 1
if not exist "%~1\" exit /b 0
echo Removing "%~1"...
rd /s /q "%~1" || exit /b 1
if exist "%~1\" exit /b 1
exit /b 0

:remove_outputs
call :check_directory "%~1" || exit /b 1
if not exist "%~1\" exit /b 0
for %%F in (zig-kit-desktop-example.exe zig-kit-desktop-example.pdb) do (
    call :remove_file "%~1\%%F" || exit /b 1
)
exit /b 0

:remove_file
if exist "%~1\" exit /b 1
if not exist "%~1" exit /b 0
echo Removing "%~1"...
del /q "%~1" || exit /b 1
if exist "%~1" exit /b 1
exit /b 0

:usage
echo Usage: %~nx0 [none^|light^|full] 1>&2
exit /b 2

:fail_root
popd
:fail
echo ERROR: Cleanup stopped. Check the path, permissions, and any running builds or executables. 1>&2
if /i not "%CI%"=="true" pause
exit /b 1
