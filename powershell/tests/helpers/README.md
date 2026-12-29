# MockInvokeFFmpeg helper

Usage

- Dot-source the helper in your test:

    . "$PSScriptRoot/helpers/MockInvokeFFmpeg.ps1"

- To install the mocks in your test scope (preferred):

    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available:$true)

  This returns a scriptblock that registers Pester `Mock` implementations for `Test-FFmpegAvailable` and `Invoke-FFmpeg` in the caller's scope. It records the last ffmpeg args in `$script:LastFFmpegArgs` and `$global:LastFFmpegArgs` and simulates creating the MP4 output file.

  **Why run the returned scriptblock?** Executing the scriptblock installs the Pester mocks in the calling (test) scope and injects a module-scoped `Test-FFmpegAvailable` where appropriate. This avoids scope-related issues where the module under test might not see a Pester Mock unless the mock and module-scoped helper are registered in the same scope as the test.

- To remove mocks:

    Remove-MockInvokeFFmpeg -ModuleName 'MediaProcessing'

Notes

- When running manual debug scripts outside Pester, call `Create-MockInvokeFFmpegScript` only if `Mock` is available; otherwise the helper provides guidance and you should create a module-level `Invoke-FFmpeg` function fallback to simulate conversion.
- Prefer reusing this helper rather than duplicating inline mocks in tests to reduce duplication and keep behavior consistent.
