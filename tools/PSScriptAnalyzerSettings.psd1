# Rules of tools/script-analysis.ps1 (PSScriptAnalyzer). Every rule is on except the ones listed here, each with its reason.
# To switch one more rule off, add it here with a reason (spec 2026-12-15, "PowerShell"). One finding that is wrong for
# one place gets a SuppressMessageAttribute with a Justification there, not an entry here.
@{
    ExcludeRules = @(
        # The scripts are command-line tools: their output is for the person at the console, and on GitHub the commands
        # (::error, ::notice) go to the host. Write-Output would put it into the pipeline of the caller.
        'PSAvoidUsingWriteHost'
        # Internal helpers and scripts documented by their own comment and by docs/; a help block on each is noise.
        'PSProvideCommentHelp'
        # Names such as Get-DeployedEnvs and Get-CleanupPlan are the domain's vocabulary, not a mistake.
        'PSUseSingularNouns'
        # The scripts have their own -DryRun; -WhatIf on every Set-/New-/Remove- helper would be a second, unused switch.
        'PSUseShouldProcessForStateChangingFunctions'
        # PowerShell 7 only (#Requires -Version 7.2): UTF-8 without a BOM is the default there.
        'PSUseBOMForUnicodeEncodedFile'
        # Does not see a parameter used inside a script block, which is how the deploy scripts use theirs
        # (Use-DockerEnv -Server:$Server { Invoke-EnvDestroy -Force:$Force }): 14 false positives, no true one.
        'PSReviewUnusedParameter'
    )
}
