@echo off
setlocal EnableExtensions DisableDelayedExpansion
pushd "%~dp0.." || goto fail

set "version=8.23.0"
set "curl_sha256=8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5"
set "ares_version=1.34.9"
set "ares_sha256=9364b70a12eb59a06830fb488d9357f90100dff0d98b23ea3593a183d43e6f2f"
set "cache=%~1"
if not defined cache set "cache=.zig-cache\curl"
if not "%~2"=="" goto fail
if not exist "%cache%\" mkdir "%cache%" || goto fail

where.exe curl.exe >nul 2>nul || goto missing_tools
where.exe certutil.exe >nul 2>nul || goto missing_tools
where.exe tar.exe >nul 2>nul || goto missing_tools
where.exe cmake.exe >nul 2>nul || goto missing_tools
where.exe ninja.exe >nul 2>nul || goto missing_tools
set "compiler="
for %%C in (x86_64-w64-mingw32-clang.exe x86_64-w64-mingw32-gcc.exe) do if not defined compiler for /f "delims=" %%P in ('where.exe %%C 2^>nul') do set "compiler=%%P"
if not defined compiler goto missing_compiler

call :archive "c-ares-%ares_version%.tar.gz" "https://github.com/c-ares/c-ares/releases/download/v%ares_version%/c-ares-%ares_version%.tar.gz" "%ares_sha256%" || goto fail
call :archive "curl-%version%.tar.xz" "https://curl.se/download/curl-%version%.tar.xz" "%curl_sha256%" || goto fail
set "ares_source=%cache%\c-ares-%ares_version%"
set "ares_build=%cache%\c-ares-%ares_version%-build"
set "ares_install=%cache%\c-ares-%ares_version%-install"
cmake -G Ninja -DCMAKE_C_COMPILER="%compiler%" -DCMAKE_BUILD_TYPE=Release -S "%ares_source%" -B "%ares_build%" -DCMAKE_INSTALL_PREFIX="%ares_install%" -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_INCLUDEDIR=include -DCARES_STATIC=ON -DCARES_SHARED=OFF -DCARES_INSTALL=ON -DCARES_BUILD_TESTS=OFF -DCARES_BUILD_CONTAINER_TESTS=OFF -DCARES_BUILD_TOOLS=OFF || goto fail
cmake --build "%ares_build%" || goto fail
cmake --install "%ares_build%" || goto fail
set "ares_include=%ares_install%\include"
set "ares_library=%ares_install%\lib\libcares.a"
set "curl_source=%cache%\curl-%version%"
set "curl_build=%cache%\build-cares-%ares_version%"
cmake -G Ninja -DCMAKE_C_COMPILER="%compiler%" -DCMAKE_BUILD_TYPE=Release -S "%curl_source%" -B "%curl_build%" -DBUILD_CURL_EXE=OFF -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_TESTING=OFF -DBUILD_EXAMPLES=OFF -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF -DCURL_USE_SCHANNEL=ON -DCURL_USE_OPENSSL=OFF -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF -DUSE_LIBIDN2=OFF -DCURL_USE_PKGCONFIG=OFF -DCURL_ZLIB=OFF -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DUSE_NGHTTP2=OFF -DENABLE_THREADED_RESOLVER=OFF -DENABLE_ARES=ON -DENABLE_DEBUG=OFF -DUSE_HTTPSRR=OFF -DCARES_USE_STATIC_LIBS=ON -DCARES_INCLUDE_DIR="%ares_include%" -DCARES_LIBRARY="%ares_library%" -DCURL_DISABLE_ALTSVC=ON -DCURL_DISABLE_COOKIES=ON -DCURL_DISABLE_DICT=ON -DCURL_DISABLE_DOH=ON -DCURL_DISABLE_FILE=ON -DCURL_DISABLE_FTP=ON -DCURL_DISABLE_GOPHER=ON -DCURL_DISABLE_HSTS=ON -DCURL_DISABLE_IMAP=ON -DCURL_DISABLE_IPFS=ON -DCURL_DISABLE_LDAP=ON -DCURL_DISABLE_LDAPS=ON -DCURL_DISABLE_MQTT=ON -DCURL_DISABLE_NETRC=ON -DCURL_DISABLE_POP3=ON -DCURL_DISABLE_PROXY=ON -DCURL_DISABLE_RTSP=ON -DCURL_DISABLE_SMTP=ON -DCURL_DISABLE_TELNET=ON -DCURL_DISABLE_TFTP=ON -DCURL_DISABLE_WEBSOCKETS=ON || goto fail
cmake --build "%curl_build%" || goto fail
echo curl dependencies ready: "%curl_build%\lib\libcurl.a"
echo c-ares dependency ready: "%ares_library%"
popd
exit /b 0

:archive
set "archive=%cache%\%~1"
if not exist "%archive%" (
    echo Downloading %~1...
    curl.exe --fail --location --silent --show-error --output "%archive%.download" "%~2" || exit /b 1
    certutil.exe -hashfile "%archive%.download" SHA256 | findstr /i /b /c:"%~3" >nul || (del /q "%archive%.download" >nul 2>nul & exit /b 1)
    move /y "%archive%.download" "%archive%" >nul || exit /b 1
) else (
    certutil.exe -hashfile "%archive%" SHA256 | findstr /i /b /c:"%~3" >nul || exit /b 1
)
tar.exe -xf "%archive%" -C "%cache%" || exit /b 1
exit /b 0

:missing_tools
echo ERROR: build-curl.bat requires curl.exe, certutil.exe, tar.exe, cmake.exe, and ninja.exe. 1>&2
goto fail
:missing_compiler
echo ERROR: install x86_64-w64-mingw32-clang.exe or x86_64-w64-mingw32-gcc.exe and add it to PATH. 1>&2
goto fail
:fail
popd
exit /b 1
