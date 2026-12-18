#!/usr/bin/env pwsh
#
# Packs fsautocomplete as OpenDevelop consumes it: the F# Binding add-in ships the server next to itself and starts it
# with `dotnet fsautocomplete.dll`, instead of restoring the nuget.org dotnet tool on each machine. This fork adds what
# OpenDevelop needs and upstream does not have yet (see opendevelop/README.md).
#
# The package is deliberately not a dotnet tool: the framework-dependent publish output, trimmed to the binaries the
# server runs with, goes under lib/net10.0, and the add-in copies it with ExcludeAssets="all" + GeneratePathProperty. Its runtimeconfig rolls forward
# to the latest major runtime, so it runs on the .NET SDK OpenDevelop is set to use.
#
# Usage:
#   ./opendevelop/pack.ps1 -Version 0.88.3-lextudio.local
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

    # Ship the smallest set of binaries the server runs with. OpenDevelop starts it as `dotnet fsautocomplete.dll` and
    # never asks for the Test Explorer, so these go:
    # - the Microsoft.Testing.Platform client (FsAutoComplete.TestingPlatform.Client and its .Protocol), which only the
    #   Test Explorer endpoints load; it is taken out of fsautocomplete.deps.json as well, so the host does not look for it;
    # - every file the deps.json does not list: symbols, the native apphost, the Windows manifest.
    $droppedProjects = @('FsAutoComplete.TestingPlatform.Client', 'FsAutoComplete.TestingPlatform.Client.Protocol')
    $depsPath = Join-Path $serverOutput 'fsautocomplete.deps.json'
    $deps = Get-Content -LiteralPath $depsPath -Raw | ConvertFrom-Json -AsHashtable
    foreach ($target in $deps.targets.Values) {
        foreach ($library in @($target.Keys)) {
            if ($droppedProjects -contains ($library -split '/', 2)[0]) { $target.Remove($library); continue }
            $dependencies = $target[$library].dependencies
            if ($dependencies) { foreach ($name in $droppedProjects) { $dependencies.Remove($name) } }
        }
    }
    foreach ($library in @($deps.libraries.Keys)) {
        if ($droppedProjects -contains ($library -split '/', 2)[0]) { $deps.libraries.Remove($library) }
    }
    $deps | ConvertTo-Json -Depth 64 | Set-Content -LiteralPath $depsPath -Encoding utf8
    # Package assets are listed by their path in the package but published flat; resources keep their culture folder and
    # runtimeTargets keep their runtimes/<rid>/... path.
    $keep = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in 'fsautocomplete.dll', 'fsautocomplete.deps.json', 'fsautocomplete.runtimeconfig.json') { [void]$keep.Add($name) }
    foreach ($target in $deps.targets.Values) {
        foreach ($library in $target.Values) {
            foreach ($section in 'runtime', 'native') {
                if ($library[$section]) { foreach ($asset in $library[$section].Keys) { [void]$keep.Add([IO.Path]::GetFileName($asset)) } }
            }
            if ($library.resources) {
                foreach ($asset in $library.resources.Keys) { [void]$keep.Add("$($library.resources[$asset].locale)/$([IO.Path]::GetFileName($asset))") }
            }
            if ($library.runtimeTargets) { foreach ($asset in $library.runtimeTargets.Keys) { [void]$keep.Add($asset) } }
        }
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $serverOutput -Recurse -File)) {
        $relative = [IO.Path]::GetRelativePath($serverOutput, $file.FullName).Replace('\', '/')
        if (-not $keep.Contains($relative)) { Remove-Item -LiteralPath $file.FullName -Force }
    }
    Get-ChildItem -LiteralPath $serverOutput -Recurse -Directory | Sort-Object { $_.FullName.Length } -Descending |
        Where-Object { -not (Get-ChildItem -LiteralPath $_.FullName -Force) } | Remove-Item -Force
    $missing = @($keep | Where-Object { -not (Test-Path -LiteralPath (Join-Path $serverOutput $_) -PathType Leaf) })
    if ($missing.Count -gt 0) { throw "The publish output lacks files its deps.json lists: $($missing -join ', ')" }
    & dotnet (Join-Path $serverOutput 'fsautocomplete.dll') --version
    if ($LASTEXITCODE -ne 0) { throw 'The trimmed server does not start.' }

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
