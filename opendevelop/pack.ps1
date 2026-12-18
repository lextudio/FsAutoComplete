#!/usr/bin/env pwsh
#
# Packs fsautocomplete as OpenDevelop consumes it: the F# Binding add-in ships the server next to itself and starts it
# with `dotnet fsautocomplete.dll`, instead of restoring the nuget.org dotnet tool on each machine. This fork adds what
# OpenDevelop needs and upstream does not have yet (see opendevelop/README.md).
#
# The package is deliberately not a dotnet tool: the framework-dependent publish output goes in whole under
# lib/net10.0, and the add-in copies it with ExcludeAssets="all" + GeneratePathProperty. Its runtimeconfig rolls forward
# to the latest major runtime, so it runs on the .NET SDK OpenDevelop is set to use.
#
# Usage:
#   ./opendevelop/pack.ps1 -Version 0.88.2-lextudio.local
#
[CmdletBinding()]
param(
    # Defaults to the version of the newest CHANGELOG.md entry with "-lextudio.local".
    [string]$Version = '',
    # Defaults to artifacts/packages, the folder the publishing workflow uploads.
    [string]$OutputDirectory = ''
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
if (-not $Version) {
    $heading = Select-String -LiteralPath (Join-Path $root 'CHANGELOG.md') -Pattern '^## \[(\d+\.\d+\.\d+)\]' | Select-Object -First 1
    if (-not $heading) { throw 'CHANGELOG.md has no version heading.' }
    $Version = $heading.Matches[0].Groups[1].Value + '-lextudio.local'
}
if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path $root 'artifacts/packages'
}
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$OutputDirectory = (Resolve-Path -LiteralPath $OutputDirectory).Path

$stage = Join-Path ([IO.Path]::GetTempPath()) ('fsautocomplete-pack-' + [guid]::NewGuid().ToString('N'))
try {
    Push-Location $root
    try {
        & dotnet tool restore
        if ($LASTEXITCODE -ne 0) { throw 'Restoring the repository tools (Paket) failed.' }
        $serverOutput = Join-Path $stage 'server'
        Write-Host '==> Publishing FsAutoComplete'
        & dotnet publish src/FsAutoComplete/FsAutoComplete.fsproj -c Release -f net10.0 -o $serverOutput -tl:off
        if ($LASTEXITCODE -ne 0) { throw 'Publishing FsAutoComplete failed.' }
    }
    finally {
        Pop-Location
    }
    if (-not (Test-Path -LiteralPath (Join-Path $serverOutput 'fsautocomplete.dll') -PathType Leaf)) {
        throw "The publish output has no fsautocomplete.dll: $serverOutput"
    }

    # OpenDevelop's SPDX collector reads a consumed program's restore graph; ship it with the package, and with it the
    # nuspec and license file of every package it resolved: a host that restores only this package has none of them in
    # its NuGet cache. NuGet's pack task drops .nuspec files, so they travel as <id>.nuspec.xml, the name the
    # collector's fallback looks for (the same layout as SharpDbg's Android agent package).
    $assets = Join-Path $root 'src/FsAutoComplete/obj/project.assets.json'
    if (-not (Test-Path -LiteralPath $assets -PathType Leaf)) { throw 'The FsAutoComplete restore did not produce a project.assets.json.' }
    $assetsJson = Get-Content -LiteralPath $assets -Raw | ConvertFrom-Json
    $packageRoot = @($assetsJson.packageFolders.PSObject.Properties.Name)[0]
    if (-not $packageRoot) { throw 'The FsAutoComplete restore graph names no package folder.' }
    $metadataStage = Join-Path $stage 'spdx-packages'
    foreach ($library in $assetsJson.libraries.PSObject.Properties) {
        if ($library.Value.type -ne 'package') { continue }
        $parts = $library.Name -split '/', 2
        $packageDirectory = Join-Path $packageRoot $library.Value.path
        $nuspec = Get-ChildItem -LiteralPath $packageDirectory -Filter '*.nuspec' -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $nuspec) { throw "Missing NuGet metadata for $($library.Name) in $packageDirectory." }
        $destination = Join-Path (Join-Path $metadataStage $parts[0].ToLowerInvariant()) $parts[1].ToLowerInvariant()
        New-Item -ItemType Directory -Path $destination -Force | Out-Null
        Copy-Item -LiteralPath $nuspec.FullName -Destination (Join-Path $destination "$($parts[0]).nuspec.xml")
        [xml]$package = Get-Content -LiteralPath $nuspec.FullName -Raw
        $license = $package.SelectSingleNode("//*[local-name()='license']")
        if ($license -and $license.type -eq 'file') {
            $licenseSource = Join-Path $packageDirectory $license.InnerText.Trim()
            if (-not (Test-Path -LiteralPath $licenseSource -PathType Leaf)) { throw "Missing license file for $($library.Name)." }
            $licenseTarget = Join-Path $destination $license.InnerText.Trim()
            New-Item -ItemType Directory -Path (Split-Path -Parent $licenseTarget) -Force | Out-Null
            Copy-Item -LiteralPath $licenseSource -Destination $licenseTarget
        }
    }

    # A project that only packs: nothing is compiled, the staged publish output is the payload.
    $packProject = Join-Path $stage 'pack.csproj'
    @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <IncludeBuildOutput>false</IncludeBuildOutput>
    <SuppressDependenciesWhenPacking>true</SuppressDependenciesWhenPacking>
    <NoWarn>`$(NoWarn);NU5128;NU5100</NoWarn>
    <PackageId>LeXtudio.FsAutoComplete</PackageId>
    <Version>$Version</Version>
    <Authors>lextudio</Authors>
    <Description>fsautocomplete, the F# language server, built from lextudio's fork as OpenDevelop ships it.</Description>
    <PackageLicenseFile>LICENSE.md</PackageLicenseFile>
    <PackageReadmeFile>README.md</PackageReadmeFile>
    <RepositoryUrl>https://github.com/lextudio/FsAutoComplete</RepositoryUrl>
    <PackageProjectUrl>https://github.com/lextudio/FsAutoComplete</PackageProjectUrl>
  </PropertyGroup>
  <ItemGroup>
    <None Include="$(Join-Path $serverOutput '**')" Pack="true" PackagePath="lib/net10.0" />
    <None Include="$assets" Pack="true" PackagePath="spdx" />
    <None Include="$(Join-Path $metadataStage '**')" Pack="true" PackagePath="spdx/packages" />
    <None Include="$(Join-Path $root 'LICENSE.md')" Pack="true" PackagePath="" />
    <None Include="$(Join-Path $PSScriptRoot 'README.md')" Pack="true" PackagePath="" />
  </ItemGroup>
</Project>
"@ | Set-Content -LiteralPath $packProject -Encoding utf8

    Write-Host "==> Packing LeXtudio.FsAutoComplete $Version"
    & dotnet pack $packProject -c Release -o $OutputDirectory -tl:off
    if ($LASTEXITCODE -ne 0) { throw 'Packing LeXtudio.FsAutoComplete failed.' }
    Get-ChildItem -LiteralPath $OutputDirectory -Filter "LeXtudio.FsAutoComplete.$Version.nupkg" |
        ForEach-Object { Write-Host "    $($_.FullName)" }
}
finally {
    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}
