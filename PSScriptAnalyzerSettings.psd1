@{
    ExcludeRules = @(
        # State-changing private wrappers are only invoked through public commands that implement ShouldProcess.
        'PSUseShouldProcessForStateChangingFunctions'
    )
}
