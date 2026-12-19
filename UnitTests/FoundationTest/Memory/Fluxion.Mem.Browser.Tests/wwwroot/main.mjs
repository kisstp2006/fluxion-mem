// SPDX-License-Identifier: MIT OR Apache-2.0
import { dotnet } from './_framework/dotnet.js';
await dotnet.withDiagnosticTracing(false).create();
await dotnet.run();
if (typeof document !== 'undefined') document.body.textContent = 'C# Mem tests passed';
