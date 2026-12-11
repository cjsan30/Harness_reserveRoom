function Get-HarnessPlatformKey {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    return $Value.Trim().ToLowerInvariant()
}

function Get-HarnessStackProfile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $profile = Get-ProjectProfile -RootDir $RootDir
    $project = Get-ProjectObjectProperty -Object $profile -Name "project"
    $language = [string](Get-ProjectObjectProperty -Object $project -Name "language")
    $framework = [string](Get-ProjectObjectProperty -Object $project -Name "framework")
    $languageKey = Get-HarnessPlatformKey -Value $language
    $frameworkKey = Get-HarnessPlatformKey -Value $framework

    $cachePaths = New-Object System.Collections.Generic.List[string]
    $matrix = New-Object System.Collections.Generic.List[object]

    $runtime = "generic"
    $runtimeVersion = "default"
    $setupKind = "none"

    switch -Regex ($languageKey) {
        "^(c|c11|cpp|c\+\+)$" {
            $runtime = "c-cpp"
            $setupKind = "system"
            $cachePaths.Add("~/.cache/ccache") | Out-Null
            $cachePaths.Add("build") | Out-Null
            break
        }
        "^(node|javascript|typescript|ts|js)$" {
            $runtime = "node"
            $runtimeVersion = "22"
            $setupKind = "node"
            $cachePaths.Add("~/.npm") | Out-Null
            break
        }
        "^python" {
            $runtime = "python"
            $runtimeVersion = "3.12"
            $setupKind = "python"
            $cachePaths.Add("~/.cache/pip") | Out-Null
            break
        }
        "^(java|kotlin)$" {
            $runtime = "java"
            $runtimeVersion = "21"
            $setupKind = $(if ($frameworkKey -eq "maven") { "java-maven" } else { "java-gradle" })
            $cachePaths.Add("~/.m2/repository") | Out-Null
            $cachePaths.Add("~/.gradle/caches") | Out-Null
            $cachePaths.Add("~/.gradle/wrapper") | Out-Null
            break
        }
        "^(dotnet|c#|csharp)$" {
            $runtime = "dotnet"
            $runtimeVersion = "8.0.x"
            $setupKind = "dotnet"
            $cachePaths.Add("~/.nuget/packages") | Out-Null
            break
        }
        "^(go|golang)$" {
            $runtime = "go"
            $runtimeVersion = "stable"
            $setupKind = "go"
            $cachePaths.Add("~/go/pkg/mod") | Out-Null
            $cachePaths.Add("~/.cache/go-build") | Out-Null
            break
        }
        "^rust" {
            $runtime = "rust"
            $runtimeVersion = "stable"
            $setupKind = "rust"
            $cachePaths.Add("~/.cargo/registry") | Out-Null
            $cachePaths.Add("~/.cargo/git") | Out-Null
            $cachePaths.Add("target") | Out-Null
            break
        }
        default {
            $cachePaths.Add("~/.cache") | Out-Null
        }
    }

    $matrix.Add([ordered]@{
            os = "ubuntu-latest"
            runtime = $runtime
            runtime_version = $runtimeVersion
            setup = $setupKind
        }) | Out-Null

    return [pscustomobject]@{
        Language = $language
        Framework = $framework
        LanguageKey = $languageKey
        FrameworkKey = $frameworkKey
        Runtime = $runtime
        RuntimeVersion = $runtimeVersion
        SetupKind = $setupKind
        CachePaths = $cachePaths.ToArray()
        Matrix = $matrix.ToArray()
    }
}

function Format-HarnessYamlList {
    param(
        [string[]]$Items,
        [int]$Indent = 0
    )

    $prefix = " " * $Indent
    if ($Items.Count -eq 0) {
        return ($prefix + "[]")
    }

    return (($Items | ForEach-Object { $prefix + "- " + $_ }) -join [Environment]::NewLine)
}

function Get-HarnessCiMatrixYaml {
    param(
        [Parameter(Mandatory = $true)]
        $Stack
    )

    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($entry in @($Stack.Matrix)) {
        $lines.Add("          - os: $($entry.os)") | Out-Null
        $lines.Add("            runtime: $($entry.runtime)") | Out-Null
        $lines.Add("            runtime_version: `"$($entry.runtime_version)`"") | Out-Null
        $lines.Add("            setup: $($entry.setup)") | Out-Null
    }

    return ($lines.ToArray() -join [Environment]::NewLine)
}

function Get-HarnessCachePathsYaml {
    param(
        [Parameter(Mandatory = $true)]
        $Stack
    )

    if ($Stack.CachePaths.Count -eq 0) {
        return "            ~/.cache"
    }

    return (($Stack.CachePaths | ForEach-Object { "            " + [string]$_ }) -join [Environment]::NewLine)
}

function Get-HarnessCiSetupStepsYaml {
    param(
        [Parameter(Mandatory = $true)]
        $Stack
    )

    switch ([string]$Stack.SetupKind) {
        "node" {
            return @'
      - name: Setup Node
        uses: actions/setup-node@v4
        with:
          node-version: ${{ matrix.runtime_version }}
'@
        }
        "python" {
            return @'
      - name: Setup Python
        uses: actions/setup-python@v5
        with:
          python-version: ${{ matrix.runtime_version }}
'@
        }
        "java-gradle" {
            return @'
      - name: Setup Java
        uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: ${{ matrix.runtime_version }}
          cache: gradle
'@
        }
        "java-maven" {
            return @'
      - name: Setup Java
        uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: ${{ matrix.runtime_version }}
          cache: maven
'@
        }
        "dotnet" {
            return @'
      - name: Setup .NET
        uses: actions/setup-dotnet@v4
        with:
          dotnet-version: ${{ matrix.runtime_version }}
'@
        }
        "go" {
            return @'
      - name: Setup Go
        uses: actions/setup-go@v5
        with:
          go-version: ${{ matrix.runtime_version }}
'@
        }
        "rust" {
            return @'
      - name: Setup Rust
        shell: bash
        run: rustup toolchain install stable --profile minimal
'@
        }
        default {
            return @'
      - name: Setup system runtime
        shell: bash
        run: |
          echo "Using runner-provided system runtime for ${{ matrix.runtime }}"
'@
        }
    }
}

function Write-HarnessReportFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$FileName,
        [Parameter(Mandatory = $true)]
        [string]$Content
    )

    $reportsDir = Resolve-HarnessEnginePath -RootDir $RootDir -ProjectPath "harness/reports" -Label "harness.reports"
    Ensure-HarnessDirectory -Path $reportsDir
    $path = Join-Path $reportsDir $FileName
    Write-Utf8File -Path $path -Content $Content
    return $path
}
