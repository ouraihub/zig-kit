@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "clean_mode=%~1"
if not defined clean_mode set "clean_mode=light"
if not "%~2"=="" goto usage
if /i not "%clean_mode%"=="none" if /i not "%clean_mode%"=="light" if /i not "%clean_mode%"=="full" goto usage
pushd "%~dp0.." || goto fail

set "required_version=0.17.1"
set "zig_path="
if defined ZIG_EXE (
    for %%I in ("%ZIG_EXE%") do set "zig_path=%%~fI"
) else (
    for /f "delims=" %%I in ('where.exe zig.exe 2^>nul') do if not defined zig_path set "zig_path=%%I"
)
if not defined zig_path goto no_zig
if not exist "%zig_path%" goto no_zig
set "zig_version="
for /f "delims=" %%V in ('call "%zig_path%" version ^|^| echo ZIG_VERSION_FAILED') do (
    if defined zig_version goto wrong_zig
    set "zig_version=%%V"
)
if not "%zig_version%"=="%required_version%" goto wrong_zig

set "stage=zig-out\acceptance-release"
set "example=zig-kit-desktop-example"
set "snapshot=%CD%\%stage%\%example%-smoke.png"
set "phase=build and test"
echo [1/3] Checking, testing, and building the Windows x64 ReleaseSafe desktop example...
"%zig_path%" fmt --check build.zig src tests examples || goto fail_root
"%zig_path%" build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSafe --prefix "%stage%" test test-chat-ui examples --summary all || goto fail_root

set "phase=offscreen smoke"
echo [2/3] Running the offscreen smoke test...
if not exist "%stage%\bin\%example%.exe" goto fail_root
if exist "%snapshot%\" goto fail_root
if exist "%snapshot%" del /q "%snapshot%" || goto fail_root
if exist "%snapshot%" goto fail_root
start "" /wait "%stage%\bin\%example%.exe" "--nanoui-snapshot=%snapshot%" || goto fail_root
if not exist "%snapshot%" goto fail_root
for %%I in ("%snapshot%") do if "%%~zI"=="0" goto fail_root

set "phase=installation and verification"
echo [3/3] Installing and verifying release files in dist...
if not exist "dist\licenses\" (
    mkdir "dist\licenses" || goto fail_root
)
call :install "%stage%\licenses\LICENSE-NanoUI" "dist\licenses\LICENSE-NanoUI" || goto fail_root
call :install "%stage%\bin\%example%.exe" "dist\%example%.exe" || goto fail_root
echo Desktop example: "%CD%\dist\%example%.exe"
if /i not "%clean_mode%"=="none" (
    call :post_clean || goto cleanup_failed
)
popd
if /i not "%CI%"=="true" pause
exit /b 0

:install
if not exist "%~1" goto install_failed
if exist "%~1\" goto install_failed
if exist "%~2\" goto install_failed
copy /b /y "%~1" "%~2" >nul || goto install_failed
fc.exe /b "%~1" "%~2" >nul || goto install_failed
exit /b 0

:install_failed
echo ERROR: Could not install or verify "%~2" from "%~1". 1>&2
exit /b 1

:post_clean
setlocal
set "CI=true"
echo [post-clean] %clean_mode%
call "%~dp0clean.bat" %clean_mode%
endlocal & exit /b %errorlevel%

:cleanup_failed
popd
echo ERROR: Release installed to dist, but post-package cleanup failed. 1>&2
if /i not "%CI%"=="true" pause
exit /b 1

:usage
echo Usage: %~nx0 [none^|light^|full] 1>&2
exit /b 2

:no_zig
echo ERROR: Install Zig %required_version% on PATH or set ZIG_EXE to its absolute path. 1>&2
goto fail_root
:wrong_zig
echo ERROR: Expected Zig %required_version% from "%zig_path%". 1>&2
:fail_root
popd
:fail
if not defined phase set "phase=prerequisite checks"
echo ERROR: Packaging failed during %phase%. Intermediate files were kept. 1>&2
if /i not "%CI%"=="true" pause
exit /b 1
