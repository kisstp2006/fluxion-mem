# SPDX-License-Identifier: MIT OR Apache-2.0
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def toolchain(dotnet, requested):
    environment = os.environ.copy()
    executable = requested or shutil.which('emcc')
    if executable:
        return [executable], environment
    # Ask the selected SDK: several installed .NET workloads may use different Emscripten versions.
    with tempfile.TemporaryDirectory(prefix='fluxion-browser-') as temporary:
        project = Path(temporary) / 'Toolchain.proj'
        project.write_text('<Project Sdk="Microsoft.NET.Sdk.WebAssembly"><PropertyGroup>'
                           '<TargetFramework>net10.0</TargetFramework><RuntimeIdentifier>browser-wasm</RuntimeIdentifier>'
                           '</PropertyGroup></Project>')
        result = subprocess.run([dotnet, 'msbuild', str(project), '-nologo',
                                 '-getProperty:EmscriptenSdkToolsPath,EmscriptenNodeToolsPath'],
                                capture_output=True, text=True)
        if result.returncode:
            raise SystemExit('Browser native build needs emcc or the .NET wasm-tools workload (-Ddotnet=<dotnet>).\n' + result.stdout + result.stderr)
        properties = json.loads(result.stdout)['Properties']
    tools = Path(properties['EmscriptenSdkToolsPath']).resolve()
    compiler = tools / 'emscripten' / 'emcc.py'
    node_pack = Path(properties['EmscriptenNodeToolsPath']).resolve() / 'bin'
    pack = tools.parent.parent
    cache_pack = pack.parent / pack.name.replace('.Sdk.', '.Cache.') / tools.parent.name / 'tools' / 'emscripten' / 'cache'
    environment.update(DOTNET_EMSCRIPTEN_LLVM_ROOT=str(tools / 'bin'),
                       DOTNET_EMSCRIPTEN_BINARYEN_ROOT=str(tools),
                       DOTNET_EMSCRIPTEN_NODE_JS=str(node_pack / ('node.exe' if os.name == 'nt' else 'node')),
                       EM_CACHE=str(cache_pack))
    import sys
    return [sys.executable, str(compiler)], environment


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--dotnet', default='dotnet')
    parser.add_argument('--emcc')
    parser.add_argument('--source', required=True)
    parser.add_argument('--include', action='append', required=True)
    parser.add_argument('--output', required=True)
    parser.add_argument('--cpp-test')
    parser.add_argument('--fixture')
    options = parser.parse_args()
    compiler, environment = toolchain(options.dotnet, options.emcc)
    args = ['-O2', '-ffp-contract=off'] + [f'-I{path}' for path in options.include]
    if options.cpp_test:
        obj = str(Path(options.output).with_suffix('.native.o'))
        subprocess.run(compiler + args + ['-std=c11', '-c', options.source, '-o', obj], env=environment, check=True)
        if options.fixture:
            args += ['--embed-file', options.fixture + '@/tests/fixtures/legacy_mem.bin']
        args += ['-std=c++20', '-fexceptions', '-sDISABLE_EXCEPTION_CATCHING=0', '-sENVIRONMENT=web,node', options.cpp_test, obj]
    else:
        args += ['-std=c11', '-Wall', '-Wextra', '-Werror', '-c', options.source]
    subprocess.run(compiler + args + ['-o', options.output], env=environment, check=True)


if __name__ == '__main__':
    main()
