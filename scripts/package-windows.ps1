param([string]$Destination = "build/release")

$ErrorActionPreference = "Stop"
$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$version = (Get-Content (Join-Path $root "VERSION") -Raw).Trim()
$release = (New-Item -Path $Destination -ItemType Directory -Force).FullName
$stage = Join-Path $root "build/windows-x64"
$project = Join-Path $root "Platforms/Windows/ApplePointer.csproj"

dotnet publish $project -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true `
    -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=None -p:DebugSymbols=false -o $stage
if ($LASTEXITCODE -ne 0) { throw "Windows publish failed" }
Copy-Item (Join-Path $root "LICENSE") $stage

$env:APPLEPOINTER_VERSION = $version
$env:APPLEPOINTER_WINDOWS_PACKAGE = $stage
$env:APPLEPOINTER_RELEASE_DIR = $release
$iscc = Get-Command ISCC.exe -ErrorAction SilentlyContinue
if ($iscc) {
    $compiler = $iscc.Source
} else {
    $compiler = Join-Path ${env:ProgramFiles(x86)} "Inno Setup 6/ISCC.exe"
}
& $compiler (Join-Path $root "Platforms/Windows/installer.iss")
if ($LASTEXITCODE -ne 0) { throw "Windows installer build failed" }

$portable = Join-Path $release "ApplePointer-$version-windows-x64.zip"
Compress-Archive -Path "$stage/*" -DestinationPath $portable -Force
foreach ($path in @($portable, (Join-Path $release "ApplePointer-$version-windows-x64-setup.exe"))) {
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
    "$hash  $([System.IO.Path]::GetFileName($path))" | Set-Content -LiteralPath "$path.sha256" -Encoding ascii
}
