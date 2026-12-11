# Whitespace style check (PSScriptAnalyzer PSUseConsistentWhitespace defaults), without
# the PSScriptAnalyzer dependency. Engine scripts were unified to this style on
# 2026-12-10; `test_harness.ps1 -SyntaxOnly` uses this to keep new code in it.
# Read-only: it reports where a space is missing and never rewrites files.
# Exceptions kept on purpose: attribute arguments ([Parameter(Mandatory=$true)]),
# here-string bodies and comments (each is a single token).
function Get-HarnessWhitespaceIssues {
    param([Parameter(Mandatory = $true)][string]$Path)
    $kinds = [System.Management.Automation.Language.TokenKind]
    $flags = [System.Management.Automation.Language.TokenFlags]
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) { return @() }
    $t = @($tokens)

    $attributeRanges = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.AttributeAst] }, $true) | ForEach-Object { , @($_.Extent.StartOffset, $_.Extent.EndOffset) })
    $inAttribute = {
        param([int]$Offset)
        foreach ($range in $attributeRanges) {
            if ($Offset -ge $range[0] -and $Offset -lt $range[1]) { return $true }
        }
        return $false
    }

    # Matching braces, to pad one-line blocks: { body }
    $match = @{}
    $stack = New-Object System.Collections.Generic.Stack[int]
    for ($i = 0; $i -lt $t.Count; $i++) {
        $kind = $t[$i].Kind
        if ($kind -eq $kinds::LCurly -or $kind -eq $kinds::AtCurly) { $stack.Push($i) }
        elseif ($kind -eq $kinds::RCurly -and $stack.Count -gt 0) {
            $open = $stack.Pop()
            $match[$open] = $i
            $match[$i] = $open
        }
    }

    $parenKeywords = @($kinds::If, $kinds::ElseIf, $kinds::Foreach, $kinds::For, $kinds::While, $kinds::Switch, $kinds::Until)
    $afterCloseKeywords = @($kinds::Else, $kinds::ElseIf, $kinds::Catch, $kinds::Finally, $kinds::While, $kinds::Until)
    $noSpaceBeforeCurly = @($kinds::LParen, $kinds::LCurly, $kinds::AtCurly, $kinds::LBracket, $kinds::AtParen, $kinds::DollarParen, $kinds::Parameter, $kinds::Comma, $kinds::Dot, $kinds::ColonColon)
    $operandKinds = @($kinds::Variable, $kinds::SplattedVariable, $kinds::Number, $kinds::StringLiteral, $kinds::StringExpandable, $kinds::HereStringLiteral, $kinds::HereStringExpandable,
        $kinds::RParen, $kinds::RBracket, $kinds::RCurly, $kinds::Identifier, $kinds::Generic)
    $arithmetic = @($kinds::Plus, $kinds::Minus, $kinds::Multiply, $kinds::Divide, $kinds::Rem)

    $missing = New-Object System.Collections.Generic.SortedSet[int]
    $lines = @{}
    for ($i = 0; $i -lt $t.Count - 1; $i++) {
        $a = $t[$i]
        $b = $t[$i + 1]
        if ($a.Extent.EndOffset -ne $b.Extent.StartOffset) { continue }
        if ($b.Kind -eq $kinds::NewLine -or $b.Kind -eq $kinds::EndOfInput -or $a.Kind -eq $kinds::NewLine) { continue }
        $need = $false
        if ($parenKeywords -contains $a.Kind -and $b.Kind -eq $kinds::LParen) { $need = $true }
        elseif ($b.Kind -eq $kinds::LCurly -and $noSpaceBeforeCurly -notcontains $a.Kind) { $need = $true }
        elseif ($a.Kind -eq $kinds::RCurly -and $afterCloseKeywords -contains $b.Kind) { $need = $true }
        elseif (($a.Kind -eq $kinds::LCurly -or $a.Kind -eq $kinds::AtCurly) -and $b.Kind -ne $kinds::RCurly -and $match.ContainsKey($i) -and
            $t[$match[$i]].Extent.StartLineNumber -eq $a.Extent.StartLineNumber) { $need = $true }
        elseif ($b.Kind -eq $kinds::RCurly -and $a.Kind -ne $kinds::LCurly -and $a.Kind -ne $kinds::AtCurly -and $match.ContainsKey($i + 1) -and
            $t[$match[$i + 1]].Extent.StartLineNumber -eq $b.Extent.StartLineNumber) { $need = $true }
        elseif (($a.TokenFlags -band $flags::AssignmentOperator) -and -not (& $inAttribute $a.Extent.StartOffset)) { $need = $true }
        elseif (($b.TokenFlags -band $flags::AssignmentOperator) -and -not (& $inAttribute $b.Extent.StartOffset)) { $need = $true }
        elseif ($a.Kind -eq $kinds::Pipe -or $b.Kind -eq $kinds::Pipe) { $need = $true }
        elseif ($a.Kind -eq $kinds::Comma -and $i -gt 0 -and $t[$i - 1].Extent.EndOffset -eq $a.Extent.StartOffset -and
            $operandKinds -contains $t[$i - 1].Kind -and $b.Kind -ne $kinds::RParen) { $need = $true }
        elseif ($a.Kind -eq $kinds::Semi) { $need = $true }
        elseif ($arithmetic -contains $b.Kind -and ($b.TokenFlags -band $flags::BinaryOperator) -and $operandKinds -contains $a.Kind) { $need = $true }
        elseif ($arithmetic -contains $a.Kind -and ($a.TokenFlags -band $flags::BinaryOperator) -and $i -gt 0 -and $operandKinds -contains $t[$i - 1].Kind -and
            ($t[$i - 1].Extent.EndOffset -lt $a.Extent.StartOffset -or $missing.Contains($a.Extent.StartOffset))) { $need = $true }
        if ($need) {
            [void]$missing.Add($a.Extent.EndOffset)
            $lines[$a.Extent.EndOffset] = $a.Extent.EndLineNumber
        }
    }
    return @($missing | ForEach-Object { [pscustomobject]@{ offset = $_; line = $lines[$_] } })
}
