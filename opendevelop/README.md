# fsautocomplete for OpenDevelop

This is lextudio's fork of [fsautocomplete](https://github.com/ionide/FsAutoComplete), the F# language server. OpenDevelop's
F# Binding ships it inside the add-in as the `LeXtudio.FsAutoComplete` package and starts it with `dotnet fsautocomplete.dll`.

What the fork adds to upstream:

- Inactive code ([ionide/FsAutoComplete#1576](https://github.com/ionide/FsAutoComplete/pull/1576)): the code that conditional compilation (`#if`, `#elif`, `#else`) switches off is reported as a hint
  diagnostic `FSAC0005` tagged `Unnecessary`, the way rust-analyzer reports inactive `#[cfg]` code, so editors draw it
  faded. The defines are those the file is checked with (the project's, `COMPILED` or `INTERACTIVE` for a script, and
  `EDITING`). The `FSharp.InactiveCodeAnalyzer` setting turns it off.
- Go To Definition on a nested type of a C# or VB assembly, on its members and on members that take one; and on a constructor
  the source does not write, which goes to its type. Not offered upstream yet.

## What the package carries

Only the binaries the server runs with, as `dotnet fsautocomplete.dll`: the files its `fsautocomplete.deps.json`
lists. `opendevelop/pack.ps1` leaves out symbols, the native apphost and the Microsoft.Testing.Platform client
(`FsAutoComplete.TestingPlatform.Client` and `.Protocol`, which only the Test Explorer endpoints load, and which
OpenDevelop does not call), taking the client out of the deps.json too. Besides the binaries, the package holds
`LICENSE.md` and, under `spdx/`, the restore graph and the dependencies' license metadata for OpenDevelop's notices.
The license of FsAutoComplete itself is being clarified upstream
([ionide/FsAutoComplete#1577](https://github.com/ionide/FsAutoComplete/issues/1577)): `LICENSE.md` and the package
metadata say Apache-2.0, the README says MIT.

## Branches

- `main` mirrors upstream's `main`; nothing of ours is committed there.
- Each change is a branch from upstream's `main` and a pull request upstream (for example `inactive-code-analyzer`).
- `opendevelop` is what OpenDevelop ships: upstream's `main`, then those branches, then the packaging in this folder.
  To follow upstream, rebase it onto upstream's `main`; drop a change once upstream has merged it.

## Publishing

`.github/workflows/publish-opendevelop-package.yml` runs on each push to `opendevelop` that touches
`src/`, `opendevelop/` or `paket.lock`. It builds the package and publishes it to lextudio's GitHub Packages as
`<upstream version>-lextudio.<run id>.<attempt>`. Move OpenDevelop's `FsAutoCompleteVersion` pin in
`Directory.Packages.props` to the version a run printed. `./opendevelop/pack.ps1` builds the same package locally.
