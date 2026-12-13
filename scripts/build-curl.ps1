$ErrorActionPreference = 'Stop'
$version = '8.23.0'
$digest = '8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5'
$cache = Join-Path $PSScriptRoot '../.zig-cache/curl'
New-Item -ItemType Directory -Force $cache | Out-Null
$cache = (Resolve-Path -LiteralPath $cache).Path

function Get-Sha256($file) {
    $stream = [System.IO.File]::OpenRead($file)
    try {
        $hasher = [System.Security.Cryptography.SHA256]::Create()
        try {
            [System.BitConverter]::ToString($hasher.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
        } finally {
            $hasher.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
}

function Expand-PinnedRelease($name, $url, $sha256) {
    $archive = Join-Path $cache $name
    if (-not (Test-Path -LiteralPath $archive)) {
        $partial = "$archive.download"
        Invoke-Checked curl.exe @('--fail', '--location', '--silent', '--show-error',
            '--output', $partial, $url)
        if ((Get-Sha256 $partial) -ne $sha256) {
            throw "ARCHIVE_HASH_MISMATCH: $name"
        }
        Move-Item -LiteralPath $partial -Destination $archive
    }
    if ((Get-Sha256 $archive) -ne $sha256) {
        throw "ARCHIVE_HASH_MISMATCH: $name"
    }
    Invoke-Checked tar.exe @('-xf', $archive, '-C', $cache)
}

function Invoke-Checked($program, $argv) {
    & $program @argv
    if ($LASTEXITCODE -ne 0) { throw "CURL_BUILD_FAILED: $program ($LASTEXITCODE)" }
}

# Prefer llvm-mingw clang; fall back to mingw-w64 GCC (e.g. Scoop `mingw`).
$compilerCommand = 'x86_64-w64-mingw32-clang.exe', 'x86_64-w64-mingw32-gcc.exe' |
    ForEach-Object { Get-Command $_ -ErrorAction SilentlyContinue } | Select-Object -First 1
if (-not $compilerCommand) {
    throw 'CURL_BUILD_FAILED: install llvm-mingw (x86_64-w64-mingw32-clang.exe) or mingw-w64 GCC (x86_64-w64-mingw32-gcc.exe) and add it to PATH'
}
$compiler = $compilerCommand.Source
$toolchain = @('-G', 'Ninja', "-DCMAKE_C_COMPILER=$compiler", '-DCMAKE_BUILD_TYPE=Release')

# Official c-ares release, MIT (LICENSE.md). Keep the generated ABI header with its archive.
$aresVersion = '1.34.9'
$aresArchive = "c-ares-$aresVersion.tar.gz"
$aresUrl = "https://github.com/c-ares/c-ares/releases/download/v$aresVersion/$aresArchive"
$aresDigest = '9364b70a12eb59a06830fb488d9357f90100dff0d98b23ea3593a183d43e6f2f'
Expand-PinnedRelease $aresArchive $aresUrl $aresDigest
$aresSource = Join-Path $cache "c-ares-$aresVersion"
$aresBuild = Join-Path $cache "c-ares-$aresVersion-build"
$aresInstall = Join-Path $cache "c-ares-$aresVersion-install"
Invoke-Checked cmake ($toolchain + @(
    '-S', $aresSource, '-B', $aresBuild, "-DCMAKE_INSTALL_PREFIX=$aresInstall",
    '-DCMAKE_INSTALL_LIBDIR=lib', '-DCMAKE_INSTALL_INCLUDEDIR=include',
    '-DCARES_STATIC=ON', '-DCARES_SHARED=OFF', '-DCARES_INSTALL=ON',
    '-DCARES_BUILD_TESTS=OFF', '-DCARES_BUILD_CONTAINER_TESTS=OFF', '-DCARES_BUILD_TOOLS=OFF'
))
Invoke-Checked cmake @('--build', $aresBuild)
Invoke-Checked cmake @('--install', $aresBuild)
$aresInclude = Join-Path $aresInstall 'include'
$aresLibrary = Join-Path $aresInstall 'lib/libcares.a'

# Official curl release, curl license (COPYING). Use a fresh build path, not the threaded cache.
Expand-PinnedRelease "curl-$version.tar.xz" "https://curl.se/download/curl-$version.tar.xz" $digest
$source = Join-Path $cache "curl-$version"
$build = Join-Path $cache "build-cares-$aresVersion"
$options = $toolchain + @(
    '-S', $source, '-B', $build, '-DBUILD_CURL_EXE=OFF', '-DBUILD_SHARED_LIBS=OFF',
    '-DBUILD_STATIC_LIBS=ON', '-DBUILD_TESTING=OFF', '-DBUILD_EXAMPLES=OFF',
    '-DBUILD_LIBCURL_DOCS=OFF', '-DBUILD_MISC_DOCS=OFF',
    '-DCURL_USE_SCHANNEL=ON', '-DCURL_USE_OPENSSL=OFF', '-DCURL_USE_LIBPSL=OFF',
    '-DCURL_USE_LIBSSH2=OFF', '-DUSE_LIBIDN2=OFF', '-DCURL_USE_PKGCONFIG=OFF',
    '-DCURL_ZLIB=OFF', '-DCURL_BROTLI=OFF', '-DCURL_ZSTD=OFF', '-DUSE_NGHTTP2=OFF',
    '-DENABLE_THREADED_RESOLVER=OFF', '-DENABLE_ARES=ON', '-DENABLE_DEBUG=OFF',
    '-DUSE_HTTPSRR=OFF', '-DCARES_USE_STATIC_LIBS=ON',
    "-DCARES_INCLUDE_DIR=$aresInclude", "-DCARES_LIBRARY=$aresLibrary"
)
$disabled = @(
    'ALTSVC', 'COOKIES', 'DICT', 'DOH', 'FILE', 'FTP', 'GOPHER', 'HSTS', 'IMAP', 'IPFS',
    'LDAP', 'LDAPS', 'MQTT', 'NETRC', 'POP3', 'PROXY', 'RTSP', 'SMTP', 'TELNET', 'TFTP',
    'WEBSOCKETS'
)
foreach ($name in $disabled) { $options += "-DCURL_DISABLE_${name}=ON" }
Invoke-Checked cmake $options
Invoke-Checked cmake @('--build', $build)
Write-Output (Join-Path $build 'lib/libcurl.a')
Write-Output $aresLibrary
Write-Output (Join-Path $source 'COPYING')
Write-Output (Join-Path $aresSource 'LICENSE.md')
