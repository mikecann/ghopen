# ghopen.bat runs this when the GitHub CLI isn't installed. It opens origin's page on GitHub.
#
# Start-Process would just as happily run a program or open a local file as a web page, so the
# remote is never passed through. Only remotes that point exactly at github.com are accepted,
# and the page is rebuilt as https://github.com/owner/repo, like the macOS ghopen does.
#
# The remote comes from the REMOTE environment variable so cmd never expands it.
param(
    [string]$Remote = $env:REMOTE,
    # Print the URL instead of opening it. Used by run-install-tests.ps1.
    [switch]$PrintOnly
)

# Some credential setups write https://user@github.com/... or https://user:token@github.com/...
# The page never needs that part, so drop it (and keep it out of the error message too).
# Any scheme, up to the last @ before the path; ? and # end the authority.
# ssh://git@... is the SSH user, not a credential: keep that one.
if ($Remote -match '^([a-z][a-z0-9+.-]*://)([^/?#]*)@(.*)$' -and -not ($Matches[1] -eq 'ssh://' -and $Matches[2] -eq 'git')) {
    $Remote = $Matches[1] + $Matches[3]
}

$prefixes = @('git@github.com:', 'ssh://git@github.com/', 'https://github.com/', 'http://github.com/', 'git://github.com/')
$repoPath = $null
foreach ($prefix in $prefixes) {
    if ($Remote.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $repoPath = ($Remote.Substring($prefix.Length) -replace '/$', '') -replace '\.git$', ''
        break
    }
}

# `.` and `..` would pass the character check, then the browser would resolve them to another page.
if ($null -eq $repoPath -or $repoPath -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' -or $repoPath -match '(^|/)\.{1,2}(/|$)') {
    # An scp-style remote can carry user:password@ too; never print it.
    [Console]::Error.WriteLine("Not a GitHub remote: $($Remote -replace '^[^/]*@', '***@')")
    exit 1
}

$url = "https://github.com/$repoPath"
if ($PrintOnly) {
    Write-Output $url
} else {
    Start-Process $url
}
exit 0
