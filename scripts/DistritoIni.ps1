function Set-DistritoIniValues([string] $Path, [System.Collections.IDictionary] $Values, [string] $Section) {
    if (!$Values.Count) { return }
    $lines = [Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $lines.AddRange([string[]] [IO.File]::ReadAllLines($Path))
    }
    $pending = [Collections.Generic.List[string]]::new()
    foreach ($key in ($Values.Keys | Sort-Object)) {
        $position = -1
        $pattern = '^\s*' + [regex]::Escape($key) + '\s*=.*?(?<comment>[;#].*)?$'
        $comment = ''
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match $pattern) {
                $position = $i
                $comment = $Matches.comment
            }
        }
        $line = "$key = $($Values[$key])"
        if ($position -ge 0) {
            $lines[$position] = if ($comment) { "$line $comment" } else { $line }
        } else { $pending.Add($line) }
    }
    if ($pending.Count) {
        if ($Section) {
            $end = $lines.Count
            $header = $lines.IndexOf("[$Section]")
            if ($header -lt 0) {
                $lines.Add('')
                $lines.Add("[$Section]")
                $end = $lines.Count
            } else {
                for ($i = $header + 1; $i -lt $lines.Count; $i++) {
                    if ($lines[$i] -match '^\s*\[') { $end = $i; break }
                }
            }
            $lines.InsertRange($end, $pending)
        } else { $lines.AddRange($pending) }
    }
    $null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path)
    [IO.File]::WriteAllLines("$Path.tmp", $lines, [Text.UTF8Encoding]::new($false))
    [IO.File]::Move("$Path.tmp", $Path, $true)
}
