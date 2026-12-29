@{
    ExcludeRules = @(
        # Intentional domain verb names used throughout the public API
        # (Clean-, Check-, Normalize-, Validate-, Enrich-, Backfill-, Supports-, Colorize-, Ensure-)
        'PSUseApprovedVerbs',

        # Intentional domain plural nouns in the public API
        # (MediaDuplicates, LivePhotos, FileDates, FileRecords, GeoCaches, etc.)
        'PSUseSingularNouns',

        # Project convention: UTF-8 without BOM; non-ASCII chars are only in comments
        'PSUseBOMForUnicodeEncodedFile',

        # Module-level exported variables ($DefaultFallbackDate, $ProgressBatchSize) are
        # consumed by callers via Import-Module; PSA cannot track cross-module variable usage.
        'PSUseDeclaredVarsMoreThanAssignments',

        # [Console]::Write() is used intentionally for ANSI VT100 escape sequences in the
        # progress bar renderer (Logging.ps1). That code is guarded by Test-ProgressRenderEnabled
        # which only returns $true in ConsoleHost, so host compatibility is already handled.
        'PSAvoidUsingWriteHost',

        # Start-ThreadJob -ArgumentList binds values to param() inside the ScriptBlock without
        # $using: — PSA cannot distinguish this pattern from a missing $using: and fires false
        # positives on every Start-ThreadJob that passes arguments via -ArgumentList / param().
        'PSUseUsingScopeModifierInNewRunspaces'
    )
}
