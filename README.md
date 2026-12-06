# Nizam and Mantiq

Nizam and Mantiq are two programming languages supported by a self-hosted compiler written in Nizam. This repository contains the compiler, standard library, Tree-sitter grammar, Python tooling, examples, and the language and design documentation.

The compiler parses `.nz` (Nizam) and `.mq` (Mantiq) source files, performs semantic and type analysis, checks ownership and borrowing, and emits LLVM IR for native and WebAssembly builds. The project also includes a Python-to-Nizam transpiler and Python interoperability tools.

## Languages

- **Nizam** is the statically typed systems language. It makes mutability explicit and provides ownership, borrowing, and low-level control over memory.
- **Mantiq** supports a more dynamic programming style, including classes, dynamic values, and higher-level application patterns, while sharing the compiler and all of Nizam's type and memory model.

Both languages support functions, structs, enums, modules, generics, and compile-time checks. See the [Nizam specification](docs/specification/nizam_spec.md) and [Mantiq specification](docs/specification/mantiq_spec.md) for details.

## Installation

### Ubuntu and Debian (Linux x86-64)

The project publishes an APT repository and a `nizam` package. Add the repository, refresh package metadata, and install:

```bash
echo 'deb [trusted=yes arch=amd64] https://nizam-mantiq-lang.github.io/mantiq stable main' \
  | sudo tee /etc/apt/sources.list.d/nizam.list
sudo apt update
sudo apt install nizam
```

The repository is currently unsigned, so APT uses `trusted=yes` for this source. The package installs the `nizam` command, compiler support files, and standard library under `/usr/lib/mantiq`.

### Other Linux distributions

Prebuilt Linux x86-64 tarballs are published on the [GitHub Releases page](https://github.com/nizam-mantiq-lang/mantiq/releases). The tarball contains an FHS-style `usr/` tree; extract it at the filesystem root to install its files:

```bash
sudo tar -xzf nizam-<version>-linux-x86_64.tar.gz -C /
```

Native compilation invokes a host linker. The release bootstrap uses Zig 0.14.1 (`zig cc`); WebAssembly builds also require Zig. See the [WebAssembly guide](docs/wasm.md) for target-specific setup.

## Compiler commands

The repository includes a Linux x86-64 seed compiler at `bootstrap/nizam-linux-x86_64`. A compiler binary can also be built from `src/main.nz` using an existing Nizam compiler. The exact linker and library setup depends on the host; see the [compiler architecture guide](docs/compiler-architecture.md) and [release workflow](.github/workflows/release.yml) for the project's bootstrap process.

The compiler CLI provides these main commands:

```text
nizam build <file.nz|file.mq> [-o <output>] [--target <triple>] [--release|--debug]
nizam run <file.nz|file.mq> [--target <triple>] [--release|--debug]
nizam check <file.nz|file.mq>
nizam repl [nizam|mantiq]
nizam fmt <file.nz|file.mq|directory>... [-w|--write] [-c|--check] [-d|--diff]
nizam version
```

For example, once a compiler binary is available:

```bash
./nizam check path/to/program.nz
./nizam run path/to/program.nz
./nizam build path/to/program.nz -o program
```

Target availability and host dependencies vary by platform. The [WebAssembly guide](docs/wasm.md) documents the `wasm32-wasi` target and runner. For Python project transpilation, see [docs/python-transpiler.md](docs/python-transpiler.md) and the [Python package](python/).

## Repository map

| Path | Contents |
| --- | --- |
| [`src/`](src/) | Self-hosted compiler implementation, CLI, and compiler tests |
| [`std/`](std/) | Nizam standard library modules |
| [`tree-sitter-mantiq/`](tree-sitter-mantiq/) | Tree-sitter grammar and generated parser assets |
| [`python/`](python/) | Python transpiler, build backend, interop, and Python tests |
| [`examples/`](examples/) | Example programs and the multi-module demo application |
| [`docs/`](docs/) | Language specifications, architecture guides, standards, and design decisions |
| [`research/`](research/) | Exploratory notes, proposals, experiments, and compiler probes |
| [`tools/`](tools/) | Development and self-hosting utilities |
| [`bootstrap/`](bootstrap/) | Seed compiler used by the release bootstrap chain |

## Documentation

- [Compiler architecture](docs/compiler-architecture.md) — compilation pipeline and major subsystems.
- [Language specifications](docs/specification/) — Nizam and Mantiq syntax, semantics, and feature specifications.
- [Design decisions](docs/decisions/) — accepted architectural decisions and their rationale.
- [WebAssembly](docs/wasm.md) — WASI target, execution, and self-hosting notes.
- [Python FFI](docs/python-ffi.md) and [Python transpiler](docs/python-transpiler.md) — Python integration and AOT translation.
- [Formatting guide](docs/code-formatting-guide.md) — source formatting conventions.
- [Development TODO](docs/TODO.md) — known gaps and planned improvements.
- [Research index](research/) — ongoing investigations and implementation experiments; research notes may describe proposals or historical states rather than current behavior.

## Contributing

Start with the architecture guide and relevant specifications before changing compiler behavior. Compiler subsystem tests are under `src/tests/`; Python tooling tests are under `python/tests/`. Development scripts and self-hosting workflows are documented in [`tools/README.md`](tools/README.md).

## License

See [LICENSE](LICENSE).
